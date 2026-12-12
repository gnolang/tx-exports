// Package echoshop: 에코 실러(Echo Sealer) 해커톤 데모용 realm. 테스트넷 전용 · 메인넷 미지원.
//
//   - 값은 모두 GNOT(ugnot)으로 치른다. 따로 적립하는 포인트는 없다.
//   - 상점 값은 달러 기준(마이크로 달러)으로 정해 두고, 올라온 GNOT 시세로 그때그때 GNOT 값을 셈한다.
//   - 장터(List/BuyListing): 산 사람이 보낸 GNOT은 이 realm이 곧바로 판 사람에게 넘긴다.
//   - 휴대폰(Delegate): PC 지갑이 휴대폰 열쇠를 대리로 등록하면, 휴대폰이 서명한 호출을 본 계정의 것으로 친다.
//   - 가격·구매 수량·저장 데이터·예측 결과는 모두 이 realm이 정한다. 클라이언트가 보낸 값·날짜는 쓰지 않는다.
//   - 게임은 BoughtOf(주소, 상품)을 읽어 "아직 안 받은 만큼"만 가방에 넣는다 (받은 수는 게임 저장에 기록).
package echoshop2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"
)

const (
	MaxSave    = 48_000          // 저장 데이터 최대 길이 (글자)
	MaxOpen    = 10              // 한 계정이 장터에 동시에 올려 둘 수 있는 수
	MaxPrice   = 100_000_000_000 // 장터 한 건의 최고 값 (ugnot = 100,000 GNOT)
	MarketPage = 60              // Market() 이 돌려주는 최신 매물 수
	Step       = 10_000          // 상점 값은 0.01 GNOT 단위로 올림
	InitPrice  = 37_754          // 배포할 때의 GNOT 시세 (마이크로 달러, 2026-12-07 $0.037754)
	InitPoster = "g1pufqr0xyvtct3p7y8qe9mpd3dt9jxpv4yd250y" // 시세를 올리는 계정 (관리자가 SetPoster 로 바꿈)
	FeeBP      = 500        // 예측에 걸 때 떼는 수수료 (만분율, 5%) → 리워드 풀에 쌓임
	MinStake   = 100_000    // 예측 한 번에 걸 수 있는 최소 (0.1 GNOT)
	MaxStake   = 10_000_000 // 최대 (10 GNOT)
	MaxBets    = 3          // 한 계정이 동시에 걸어 둘 수 있는 예측 수
	Grace      = 600        // 창이 끝나고 이만큼(초) 지나도 새 시세가 없으면 건 돈을 모두 돌려줌
)

var (
	ErrAttended     = errors.New("already attended today (UTC)")
	ErrUnknownItem  = errors.New("unknown item")
	ErrInsufficient = errors.New("insufficient GNOT sent")
	ErrAmount       = errors.New("invalid amount")
	ErrLimit        = errors.New("purchase limit reached")
	ErrSaveSize     = errors.New("save data too large or empty")
	ErrNotAdmin     = errors.New("caller is not the admin")
	ErrWindow       = errors.New("unknown prediction window")
	ErrBetOpen      = errors.New("too many open predictions")
	ErrStake        = errors.New("invalid stake")
	ErrPoolEmpty    = errors.New("reward pool is empty")
	ErrNoBet        = errors.New("no open prediction")
	ErrTooEarly     = errors.New("prediction window has not ended, or no newer price posted")
	ErrListing      = errors.New("invalid listing (item name, count or price)")
	ErrTooMany      = errors.New("too many open listings")
	ErrNoListing    = errors.New("listing not found or already closed")
	ErrOwnListing   = errors.New("cannot buy your own listing")
	ErrNotSeller    = errors.New("only the seller can cancel a listing")
	ErrExact        = errors.New("send exactly the listing price")
	ErrPhone        = errors.New("invalid phone address")
)

type item struct {
	usd   int64 // 값 (마이크로 달러)
	limit int   // 계정당 살 수 있는 수 (0 = 제한 없음)
}

var catalog = map[string]item{
	"egg_aurora":    {48_000, 3},  // 오로라 알: 필드에 없는 특수 에코
	"egg_gnome":     {48_000, 3},  // 놈 정령의 알
	"ticket":        {12_000, 0},  // 그노트피아 입장권
	"return_set":    {16_000, 0},  // 귀환 정령석 50개 묶음
	"seal_prism":    {12_000, 0},  // 프리즘 실 10장 (봉인 확률↑)
	"bait_star":     {8_000, 0},   // 별가루 미끼 10개
	"dye_hair":      {10_000, 0},  // 머리 염료
	"dye_cloth":     {10_000, 0},  // 의상 염료
	"reset_class":   {24_000, 0},  // 클래스 초기화 두루마리
	"reset_stat":    {24_000, 0},  // 스탯 초기화 두루마리
	"rename":        {20_000, 0},  // 닉네임 변경권
	"bag_slot":      {6_000, 10},  // 배낭 확장권
	"arena_pass":    {8_000, 0},   // 투기장 참가권
	"char_slot":     {40_000, 2},  // 캐릭터 칸 확장 (계정당 둘까지)
	"cos_gnome_hat": {20_000, 1},  // 꾸미기: 놈 고깔모자
	"cos_star_cape": {20_000, 1},  // 꾸미기: 별빛 망토
	"cos_halo":      {32_000, 1},  // 꾸미기: 잔향 고리
}

// 예측 시간 창(초)
var windows = map[int]bool{30: true, 60: true, 180: true, 300: true, 900: true, 1800: true, 3600: true, 86400: true}

// 예측: GNOT을 걸고 방향을 맞힘. 걸 때 수수료(FeeBP)를 떼어 리워드 풀에 넣고,
// 맞히면 건 몫(net)의 두 배를 돌려받는다 (늘어난 몫은 리워드 풀에서). 풀이 모자라면 걸 수 없다.
type bet struct {
	id     int
	window int
	up     bool
	price  int64 // 걸 때의 시세 (마이크로 달러)
	at     int64 // 건 시각 (unix)
	net    int64 // 수수료를 뗀 건 몫 (ugnot)
	fee    int64 // 뗀 수수료 (ugnot)
}

// 장터 매물. 아이템 자체는 게임 저장에 있고, 여기에는 "누가 무엇을 얼마에 내놓았고 누가 샀나"만 남는다.
// 게임은 Mine(주소)를 읽어 산 것은 가방에 넣고, 거둔 것은 돌려준다 (처리한 번호는 게임 저장에 기록).
type listing struct {
	seller string
	item   string
	n      int
	price  int64 // ugnot
	buyer  string
	state  int // 0 판매 중 · 1 팔림 · 2 거둠
}

var (
	listings  = []listing{}         // 번호 = 순서 + 1
	openCount = map[string]int{}    // 주소 → 판매 중인 매물 수
	admin     = ""                  // 배포한 계정
	poster    = InitPoster          // 시세를 올리는 계정
	agent     = map[string]string{} // 휴대폰 열쇠 주소 → 본 계정 주소
	lastDay   = map[string]string{} // 주소 → 마지막 출석 UTC 날짜
	bought    = map[string]int{}    // 주소|상품 → 산 수
	saves     = map[string]string{} // 주소 → 저장 데이터
	savedAt   = map[string]int64{}  // 주소 → 저장 시각 (unix)
	bets      = map[string][]bet{}  // 주소 → 열린 예측 (MaxBets 까지)
	betSeq    = 0                   // 예측 번호
	pool      int64                 // 리워드 풀: 관리자가 맡긴 GNOT + 수수료 + 빗나간 몫 (ugnot)
	reserved  int64                 // 열린 예측이 맞힐 때 줄 몫으로 풀에서 떼어 둔 것
	held      int64                 // 열린 예측의 건 몫 (주인 돈)
	income    int64                 // 상점 수입 (관리자가 꺼낼 수 있는 몫)
	wins      = map[string]int{}    // 주소 → 맞힌 횟수
	price     = int64(InitPrice)    // 마지막으로 올라온 GNOT 시세 (마이크로 달러)
	priceAt   int64                 // 그 시각 (unix, 0 = 배포 때 값 그대로)
)

func init() {
	admin = unsafe.OriginCaller().String()
}

func today() string { return time.Now().UTC().Format("2006-01-02") }

// ---- 내부 규칙 (테스트가 직접 검사) ----

// cost: 상품 한 개의 GNOT 값 (ugnot). 달러 값 ÷ 시세, 0.01 GNOT 단위로 올림
func cost(name string) int64 {
	it, ok := catalog[name]
	if !ok {
		return -1
	}
	u := it.usd * 1_000_000 / price
	return (u + Step - 1) / Step * Step
}

func attend(addr, day string) error {
	if lastDay[addr] == day {
		return ErrAttended
	}
	lastDay[addr] = day
	return nil
}

// buy: paid 는 함께 보낸 ugnot. 남는 돈(돌려줄 것)을 돌려줌
func buy(addr, name string, n int, paid int64) (int64, error) {
	it, ok := catalog[name]
	if !ok {
		return 0, ErrUnknownItem
	}
	if n <= 0 || n > 99 {
		return 0, ErrAmount
	}
	k := addr + "|" + name
	if it.limit > 0 && bought[k]+n > it.limit {
		return 0, ErrLimit
	}
	total := cost(name) * int64(n)
	if paid < total {
		return 0, ErrInsufficient
	}
	bought[k] += n
	income += total
	return paid - total, nil
}

func save(addr, data string, now int64) error {
	if data == "" || len(data) > MaxSave {
		return ErrSaveSize
	}
	saves[addr] = data
	savedAt[addr] = now
	return nil
}

// delegate: 본 계정(main)이 휴대폰 열쇠(phone)를 대리로 등록. 대리의 대리는 안 됨
func delegate(main, phone string) error {
	if len(phone) != 40 || !strings.HasPrefix(phone, "g1") || phone == main {
		return ErrPhone
	}
	if _, isAgent := agent[main]; isAgent {
		return ErrPhone
	}
	agent[phone] = main
	return nil
}

func undelegate(main, phone string) error {
	if agent[phone] != main {
		return ErrPhone
	}
	delete(agent, phone)
	return nil
}

// who: 서명한 주소가 대리로 등록된 휴대폰이면 본 계정을 돌려줌
func who(signer string) string {
	if m, ok := agent[signer]; ok {
		return m
	}
	return signer
}

func list(addr, item string, n int, p int64) (int, error) {
	if item == "" || len(item) > 60 || strings.ContainsAny(item, "|;\n") || n <= 0 || n > 99 || p <= 0 || p > MaxPrice {
		return 0, ErrListing
	}
	if openCount[addr] >= MaxOpen {
		return 0, ErrTooMany
	}
	listings = append(listings, listing{seller: addr, item: item, n: n, price: p})
	openCount[addr]++
	return len(listings), nil
}

// buyListing: paid 는 함께 보낸 ugnot (값과 꼭 같아야 함). 돈을 받을 판 사람 주소를 돌려줌
func buyListing(addr string, id int, paid int64) (string, error) {
	if id <= 0 || id > len(listings) || listings[id-1].state != 0 {
		return "", ErrNoListing
	}
	l := listings[id-1]
	if l.seller == addr {
		return "", ErrOwnListing
	}
	if paid != l.price {
		return "", ErrExact
	}
	l.buyer = addr
	l.state = 1
	listings[id-1] = l
	openCount[l.seller]--
	return l.seller, nil
}

func unlist(addr string, id int) error {
	if id <= 0 || id > len(listings) || listings[id-1].state != 0 {
		return ErrNoListing
	}
	if listings[id-1].seller != addr {
		return ErrNotSeller
	}
	l := listings[id-1]
	l.state = 2
	listings[id-1] = l
	openCount[addr]--
	return nil
}

func row(id int, l listing) string {
	return strconv.Itoa(id) + "|" + l.item + "|" + strconv.Itoa(l.n) + "|" + strconv.FormatInt(l.price, 10) + "|" + l.seller + "|" + strconv.Itoa(l.state) + "|" + l.buyer
}

func postPrice(signer string, micro int64, now int64) error {
	if signer == "" || (signer != admin && signer != poster) {
		return ErrNotAdmin
	}
	if micro <= 0 {
		return ErrAmount
	}
	price, priceAt = micro, now
	return nil
}

func placeBet(addr string, window int, up bool, stake int64, now int64) (int, error) {
	if !windows[window] {
		return 0, ErrWindow
	}
	if stake < MinStake || stake > MaxStake {
		return 0, ErrStake
	}
	if len(bets[addr]) >= MaxBets {
		return 0, ErrBetOpen
	}
	fee := stake * FeeBP / 10_000
	net := stake - fee
	if pool+fee < net {
		return 0, ErrPoolEmpty
	}
	pool += fee - net
	reserved += net
	held += net
	betSeq++
	bets[addr] = append(bets[addr], bet{betSeq, window, up, price, now, net, fee})
	return betSeq, nil
}

// settle: 창이 끝났고 그 뒤에 새 시세가 올라왔으면 판정. 결과: 1 맞힘 · 0 틀림 · 2 같은 값(건 몫 돌려줌) · 3 시세가 안 와서 모두 돌려줌.
// 돌려줄 ugnot 도 함께 돌려줌
func settle(addr string, id int, now int64) (int, int64, error) {
	bl := bets[addr]
	i := -1
	for k, b := range bl {
		if b.id == id {
			i = k
		}
	}
	if i < 0 {
		return 0, 0, ErrNoBet
	}
	b := bl[i]
	end := b.at + int64(b.window)
	if now < end || (priceAt < end && now < end+Grace) {
		return 0, 0, ErrTooEarly
	}
	bets[addr] = append(bl[:i:i], bl[i+1:]...)
	if len(bets[addr]) == 0 {
		delete(bets, addr)
	}
	reserved -= b.net
	held -= b.net
	switch {
	case priceAt < end: // 시세가 끝내 안 옴: 수수료까지 돌려줌
		pool += b.net - b.fee
		return 3, b.net + b.fee, nil
	case price == b.price:
		pool += b.net
		return 2, b.net, nil
	case (price > b.price) == b.up:
		wins[addr]++
		return 1, 2 * b.net, nil
	}
	pool += 2 * b.net
	return 0, 0, nil
}

// needPrice: 창이 끝났는데 그 뒤 시세가 아직 없는 예측이 있으면 그 끝난 시각(가장 이른 것), 없으면 0
func needPrice(now int64) int64 {
	var first int64
	for _, bl := range bets {
		for _, b := range bl {
			end := b.at + int64(b.window)
			if end <= now && priceAt < end && (first == 0 || end < first) {
				first = end
			}
		}
	}
	return first
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func signer(cur realm) string { return cur.Previous().Address().String() }
func caller(cur realm) string { return who(signer(cur)) }
func sent() int64             { return unsafe.OriginSend().AmountOf("ugnot") }

func pay(cur realm, to string, ugnot int64) {
	if ugnot > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), address(to), chain.NewCoins(chain.NewCoin("ugnot", ugnot)))
	}
}

// ---- 서명이 필요한 호출 ----

// Attend: 하루 한 번 출석 (선물은 게임이 줌).
func Attend(cur realm) {
	runtime.AssertOriginCall()
	must(attend(caller(cur), today()))
}

// Buy: 함께 보낸 GNOT으로 상품 구매. 남는 돈은 보낸 지갑으로 돌려줌. 게임은 BoughtOf 를 읽어 가방에 넣는다.
func Buy(cur realm, name string, n int) {
	runtime.AssertOriginCall()
	back, err := buy(caller(cur), name, n, sent())
	must(err)
	pay(cur, signer(cur), back)
}

// SaveGame: 게임 저장을 이 계정에 올림 (덮어씀).
func SaveGame(cur realm, data string) {
	runtime.AssertOriginCall()
	must(save(caller(cur), data, time.Now().Unix()))
}

// Delegate: 휴대폰 열쇠를 내 대리로 등록. 함께 보낸 GNOT은 휴대폰 지갑으로 넘겨 수수료로 쓰게 함.
func Delegate(cur realm, phone string) {
	runtime.AssertOriginCall()
	must(delegate(signer(cur), phone))
	pay(cur, phone, sent())
}

// Undelegate: 대리 등록을 지움.
func Undelegate(cur realm, phone string) {
	runtime.AssertOriginCall()
	must(undelegate(signer(cur), phone))
}

// List: 게임 아이템 n개를 price ugnot 에 장터에 내놓음. 매물 번호를 돌려줌.
func List(cur realm, item string, n int, price int64) int {
	runtime.AssertOriginCall()
	id, err := list(caller(cur), item, n, price)
	must(err)
	return id
}

// BuyListing: 매물 값을 꼭 맞게 보내면 그 GNOT이 판 사람에게 가고 매물이 닫힘.
func BuyListing(cur realm, id int) {
	runtime.AssertOriginCall()
	paid := sent()
	seller, err := buyListing(caller(cur), id, paid)
	must(err)
	pay(cur, seller, paid)
}

// Unlist: 내 매물을 거둠.
func Unlist(cur realm, id int) {
	runtime.AssertOriginCall()
	must(unlist(caller(cur), id))
}

// PostPrice: 관리자·시세 계정이 GNOT 시세(마이크로 달러)를 올림. 상점 값과 예측 판정의 기준.
func PostPrice(cur realm, micro int64) {
	runtime.AssertOriginCall()
	must(postPrice(signer(cur), micro, time.Now().Unix()))
}

// SetPoster: 관리자가 시세 계정을 바꿈.
func SetPoster(cur realm, addr string) {
	runtime.AssertOriginCall()
	if signer(cur) != admin {
		panic(ErrNotAdmin.Error())
	}
	poster = addr
}

// Withdraw: 관리자가 상점 수입을 꺼냄 (리워드 풀·걸린 돈은 못 꺼냄).
func Withdraw(cur realm, ugnot int64) {
	runtime.AssertOriginCall()
	if signer(cur) != admin {
		panic(ErrNotAdmin.Error())
	}
	if ugnot <= 0 || ugnot > income {
		panic(ErrAmount.Error())
	}
	income -= ugnot
	pay(cur, admin, ugnot)
}

// Deposit: 함께 보낸 GNOT을 예측 리워드 풀에 맡김 (누구나, 보통 개발자).
func Deposit(cur realm) {
	runtime.AssertOriginCall()
	s := sent()
	if s <= 0 {
		panic(ErrAmount.Error())
	}
	pool += s
}

// Predict: 함께 보낸 GNOT을 걸고 GNOT 시세가 window 초 뒤 오를지(up) 내릴지 맞히기. 예측 번호를 돌려줌.
func Predict(cur realm, window int, up bool) int {
	runtime.AssertOriginCall()
	id, err := placeBet(caller(cur), window, up, sent(), time.Now().Unix())
	must(err)
	return id
}

// Settle: 내 예측(id)을 판정하고 돌려줄 GNOT을 보냄. 1 맞힘 · 0 틀림 · 2 같은 값 · 3 시세가 안 와서 환불.
func Settle(cur realm, id int) int {
	runtime.AssertOriginCall()
	r, back, err := settle(caller(cur), id, time.Now().Unix())
	must(err)
	pay(cur, signer(cur), back)
	return r
}

// ---- 읽기 전용 (vm/qeval) ----

func AttendedToday(addr string) bool { return lastDay[addr] == today() }
func BoughtOf(addr, name string) int { return bought[addr+"|"+name] }
func LoadGame(addr string) string    { return saves[addr] }
func SavedAt(addr string) int64      { return savedAt[addr] }
func MainOf(phone string) string     { return agent[phone] }
func Price() int64                   { return price }
func PriceAt() int64                 { return priceAt }
func WinsOf(addr string) int         { return wins[addr] }

// PriceOf: 상품 한 개의 지금 GNOT 값 (ugnot, 없는 상품이면 -1).
func PriceOf(name string) int64 { return cost(name) }

// Prices: 모든 상품의 지금 값 "상품:ugnot,상품:ugnot".
func Prices() string {
	var parts []string
	for name := range catalog {
		parts = append(parts, name+":"+strconv.FormatInt(cost(name), 10))
	}
	return strings.Join(parts, ",")
}

// Account: 게임이 한 번에 읽는 요약 "출석 저장시각 맞힌수".
func Account(addr string) string {
	return strconv.FormatBool(lastDay[addr] == today()) + " " + strconv.FormatInt(savedAt[addr], 10) + " " + strconv.Itoa(wins[addr])
}

// Purchases: 이 계정이 산 것 전부 "상품:수,상품:수".
func Purchases(addr string) string {
	var parts []string
	for name := range catalog {
		if n := bought[addr+"|"+name]; n > 0 {
			parts = append(parts, name+":"+strconv.Itoa(n))
		}
	}
	return strings.Join(parts, ",")
}

// Market: 판매 중인 매물 (최신 MarketPage 개) "번호|아이템|수|값(ugnot)|판 사람|상태|산 사람;…".
func Market() string {
	var parts []string
	for i := len(listings) - 1; i >= 0 && len(parts) < MarketPage; i-- {
		if listings[i].state == 0 {
			parts = append(parts, row(i+1, listings[i]))
		}
	}
	return strings.Join(parts, ";")
}

// Mine: 이 계정이 내놓았거나 산 매물 전부 (같은 꼴).
func Mine(addr string) string {
	var parts []string
	for i, l := range listings {
		if l.seller == addr || l.buyer == addr {
			parts = append(parts, row(i+1, l))
		}
	}
	return strings.Join(parts, ";")
}

// Bets: 열린 예측 "번호 창 방향 시세 시각 건몫;…" (없으면 "").
func Bets(addr string) string {
	var parts []string
	for _, b := range bets[addr] {
		parts = append(parts, strconv.Itoa(b.id)+" "+strconv.Itoa(b.window)+" "+strconv.FormatBool(b.up)+" "+strconv.FormatInt(b.price, 10)+" "+strconv.FormatInt(b.at, 10)+" "+strconv.FormatInt(b.net, 10))
	}
	return strings.Join(parts, ";")
}

// Pool: 예측 리워드 풀 "남은 풀 떼어 둔 몫 수수료(만분율)" (ugnot).
func Pool() string {
	return strconv.FormatInt(pool, 10) + " " + strconv.FormatInt(reserved, 10) + " " + strconv.Itoa(FeeBP)
}

// NeedPrice: 시세 올리는 프로그램이 읽음. 새 시세를 기다리는 예측이 있으면 1 이상.
func NeedPrice() int64 { return needPrice(time.Now().Unix()) }

// Now: 체인 시각 (unix). 게임이 남은 시간을 셈할 때 씀.
func Now() int64 { return time.Now().Unix() }

func Render(path string) string {
	return "# Echo Sealer — echoshop\n\n해커톤 데모 전용 · 테스트넷 전용 · 값은 GNOT으로 치르고, 상점 값은 달러 기준을 GNOT 시세로 바꿔 셈함\n\n" +
		"- 장터 매물 수(누적): " + strconv.Itoa(len(listings)) + "\n" +
		"- GNOT 시세(마이크로 달러): " + strconv.FormatInt(price, 10) + "\n" +
		"- 예측 리워드 풀(ugnot): " + strconv.FormatInt(pool, 10) + "\n" +
		"- 그노트피아 입장권 값(ugnot): " + strconv.FormatInt(cost("ticket"), 10) + "\n"
}
