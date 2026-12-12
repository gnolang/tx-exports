// Package echoshop is the on-chain layer of "Echo Sealer: The First Seal",
// a 2D monster-sealing RPG for the browser (Godot 4). Play: https://echosealer.itch.io/echo-sealer
//
// What lives here: daily check-ins (with streaks), the G-Shop (USD-pegged prices paid in GNOT),
// a player-to-player market (GNOT goes straight to the seller), cloud saves, phone-key delegation,
// and an UP/DOWN prediction stall on the GNOT price with a shared reward pool.
// The game reads with vm/qeval and every write is signed by the player in Adena.
// Render(path) shows live stats: "" (home), "market", "shop", "players", "prediction".
//
// 한국어 메모:
//   - 값은 모두 GNOT(ugnot)으로 치른다. 따로 적립하는 포인트는 없다.
//   - 상점 값은 달러 기준(마이크로 달러)으로 정해 두고, 올라온 GNOT 시세로 그때그때 GNOT 값을 셈한다.
//   - 장터(List/BuyListing): 산 사람이 보낸 GNOT은 이 realm이 곧바로 판 사람에게 넘긴다.
//   - 휴대폰(Delegate): PC 지갑이 휴대폰 열쇠를 대리로 등록하면, 휴대폰이 서명한 호출을 본 계정의 것으로 친다.
//   - 가격·구매 수량·저장 데이터·예측 결과는 모두 이 realm이 정한다. 클라이언트가 보낸 값·날짜는 쓰지 않는다.
//   - 게임은 BoughtOf(주소, 상품)을 읽어 "아직 안 받은 만큼"만 가방에 넣는다 (받은 수는 게임 저장에 기록).
package echoshop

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
	MaxSave    = 48_000                                     // 저장 데이터 최대 길이 (글자)
	MaxOpen    = 10                                         // 한 계정이 장터에 동시에 올려 둘 수 있는 수
	MaxPrice   = 100_000_000_000                            // 장터 한 건의 최고 값 (ugnot = 100,000 GNOT)
	MarketPage = 60                                         // Market() 이 돌려주는 최신 매물 수
	Step       = 10_000                                     // 상점 값은 0.01 GNOT 단위로 올림
	InitPrice  = 37_754                                     // 배포할 때의 GNOT 시세 (마이크로 달러, 2026-12-07 $0.037754)
	InitPoster = "g1pufqr0xyvtct3p7y8qe9mpd3dt9jxpv4yd250y" // 시세를 올리는 계정 (관리자가 SetPoster 로 바꿈)
	FeeBP      = 500                                        // 예측에 걸 때 떼는 수수료 (만분율, 5%) → 리워드 풀에 쌓임
	MinStake   = 100_000                                    // 예측 한 번에 걸 수 있는 최소 (0.1 GNOT)
	MaxStake   = 10_000_000                                 // 최대 (10 GNOT)
	MaxBets    = 3                                          // 한 계정이 동시에 걸어 둘 수 있는 예측 수
	Grace      = 600                                        // 창이 끝나고 이만큼(초) 지나도 새 시세가 없으면 건 돈을 모두 돌려줌
	TopN       = 10                                         // 출석 연속 순위표 길이
	ScanCap    = 1000                                       // Render 가 장터를 거꾸로 훑는 최대 건수 (가스 상한)

	PlayURL = "https://echosealer.itch.io/echo-sealer"
	RepoURL = "https://github.com/Basco7321/echo-sealer-gno"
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
	usd   int64  // 값 (마이크로 달러)
	limit int    // 계정당 살 수 있는 수 (0 = 제한 없음)
	label string // Render 에 보이는 영어 이름
}

// shopOrder: Render 의 상점 표 순서 (catalog 와 같은 이름들)
var shopOrder = []string{"egg_aurora", "egg_gnome", "ticket", "return_set", "seal_prism", "bait_star", "dye_hair", "dye_cloth", "reset_class", "reset_stat", "rename", "socket_awl", "bag_slot", "arena_pass", "char_slot", "cos_gnome_hat", "cos_star_cape", "cos_halo"}

var catalog = map[string]item{
	"egg_aurora":    {48_000, 3, "Aurora Egg (rare Echo not found in the wild)"}, // 오로라 알: 필드에 없는 특수 에코
	"egg_gnome":     {48_000, 3, "Gnome Spirit Egg"},                             // 놈 정령의 알
	"ticket":        {12_000, 0, "Gnotopia Entry Ticket"},                        // 그노트피아 입장권
	"return_set":    {16_000, 0, "Return Spirit Stones x50"},                     // 귀환 정령석 50개 묶음
	"seal_prism":    {12_000, 0, "Prism Seals x10 (higher seal chance)"},         // 프리즘 실 10장 (봉인 확률↑)
	"bait_star":     {8_000, 0, "Stardust Bait x10"},                             // 별가루 미끼 10개
	"dye_hair":      {10_000, 0, "Hair Dye"},                                     // 머리 염료
	"dye_cloth":     {10_000, 0, "Outfit Dye"},                                   // 의상 염료
	"reset_class":   {24_000, 0, "Class Reset Scroll"},                           // 클래스 초기화 두루마리
	"reset_stat":    {24_000, 0, "Stat Reset Scroll"},                            // 스탯 초기화 두루마리
	"rename":        {20_000, 0, "Rename Ticket"},                                // 닉네임 변경권
	"socket_awl":    {6_000, 0, "Socket Awl (adds a socket)"},                    // 소켓 송곳 (소켓 0칸 장비에 한 칸)
	"bag_slot":      {6_000, 10, "Bag Expansion"},                                // 배낭 확장권
	"arena_pass":    {8_000, 0, "Arena Pass"},                                    // 투기장 참가권
	"char_slot":     {40_000, 2, "Character Slot"},                               // 캐릭터 칸 확장 (계정당 둘까지)
	"cos_gnome_hat": {20_000, 1, "Cosmetic: Gnome Hat"},                          // 꾸미기: 놈 고깔모자
	"cos_star_cape": {20_000, 1, "Cosmetic: Starlight Cape"},                     // 꾸미기: 별빛 망토
	"cos_halo":      {32_000, 1, "Cosmetic: Echo Halo"},                          // 꾸미기: 잔향 고리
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

	// 아래는 Render(공개 통계)용. 게임은 읽지 않는다.
	players   = map[string]bool{} // 한 번이라도 출석·구매·저장·장터·예측을 한 주소
	streak    = map[string]int{}  // 주소 → 지금 연속 출석 일수
	best      = map[string]int{}  // 주소 → 가장 긴 연속 출석
	top       = []string{}        // best 순 상위 TopN 주소
	checkins  int                 // 누적 출석
	dayKey    string              // dayCount 가 세는 UTC 날짜
	dayCount  int                 // 그날 출석 수
	sales     int                 // 상점에서 팔린 개수
	revenue   int64               // 상점 누적 매출 (ugnot, Withdraw 해도 줄지 않음)
	openTotal int                 // 판매 중인 매물 수
	trades    int                 // 장터 거래 수
	volume    int64               // 장터 거래 금액 합 (ugnot)
	openBets  int                 // 열린 예측 수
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
	prev := lastDay[addr]
	if prev == day {
		return ErrAttended
	}
	if prev != "" && prev == dayBefore(day) {
		streak[addr]++
	} else {
		streak[addr] = 1
	}
	if streak[addr] > best[addr] {
		best[addr] = streak[addr]
		rank(addr)
	}
	lastDay[addr] = day
	if dayKey != day {
		dayKey, dayCount = day, 0
	}
	dayCount++
	checkins++
	players[addr] = true
	return nil
}

func dayBefore(day string) string {
	t, err := time.Parse("2006-01-02", day)
	if err != nil {
		return ""
	}
	return t.AddDate(0, 0, -1).Format("2006-01-02")
}

// rank: best 가 늘어난 주소를 상위 TopN 표에 올림 (같으면 먼저 온 쪽이 위)
func rank(addr string) {
	i := len(top)
	for k, a := range top {
		if a == addr {
			i = k
		}
	}
	if i == len(top) {
		top = append(top, addr)
	}
	for i > 0 && best[top[i-1]] < best[top[i]] {
		top[i-1], top[i] = top[i], top[i-1]
		i--
	}
	if len(top) > TopN {
		top = top[:TopN]
	}
}

// liveStreak: 어제나 오늘 출석했으면 지금 연속 일수, 아니면 끊김(0)
func liveStreak(addr, day string) int {
	if d := lastDay[addr]; d == day || d == dayBefore(day) {
		return streak[addr]
	}
	return 0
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
	sales += n
	revenue += total
	players[addr] = true
	return paid - total, nil
}

func save(addr, data string, now int64) error {
	if data == "" || len(data) > MaxSave {
		return ErrSaveSize
	}
	players[addr] = true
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
	openTotal++
	players[addr] = true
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
	openTotal--
	trades++
	volume += l.price
	players[addr] = true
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
	openTotal--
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
	openBets++
	players[addr] = true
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
	openBets--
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

// ---- 서명이 필요한 호출 (signed calls) ----

// Attend records today's check-in (once per UTC day) and extends the caller's streak.
// The game hands out the daily gift. 하루 한 번 출석.
func Attend(cur realm) {
	runtime.AssertOriginCall()
	must(attend(caller(cur), today()))
}

// Buy purchases n of a shop item with the GNOT sent along; change is refunded to the signer.
// The game reads BoughtOf/Purchases and adds what is not delivered yet. 상품 구매.
func Buy(cur realm, name string, n int) {
	runtime.AssertOriginCall()
	back, err := buy(caller(cur), name, n, sent())
	must(err)
	pay(cur, signer(cur), back)
}

// SaveGame stores the caller's game save (overwrites, max 48,000 chars). 게임 저장.
func SaveGame(cur realm, data string) {
	runtime.AssertOriginCall()
	must(save(caller(cur), data, time.Now().Unix()))
}

// Delegate registers a phone key that may act for the caller's account.
// GNOT sent along is forwarded to the phone key to pay its gas. 휴대폰 열쇠를 대리로 등록.
func Delegate(cur realm, phone string) {
	runtime.AssertOriginCall()
	must(delegate(signer(cur), phone))
	pay(cur, phone, sent())
}

// Undelegate removes a phone key registered by the caller. 대리 등록을 지움.
func Undelegate(cur realm, phone string) {
	runtime.AssertOriginCall()
	must(undelegate(signer(cur), phone))
}

// List puts n of an in-game item on the market for price ugnot and returns the listing id.
// The item itself stays in the game save until someone buys it. 장터에 내놓음.
func List(cur realm, item string, n int, price int64) int {
	runtime.AssertOriginCall()
	id, err := list(caller(cur), item, n, price)
	must(err)
	return id
}

// BuyListing buys listing id. Send exactly its price; the GNOT goes straight to the seller. 매물 사기.
func BuyListing(cur realm, id int) {
	runtime.AssertOriginCall()
	paid := sent()
	seller, err := buyListing(caller(cur), id, paid)
	must(err)
	pay(cur, seller, paid)
}

// Unlist cancels one of the caller's open listings. 내 매물을 거둠.
func Unlist(cur realm, id int) {
	runtime.AssertOriginCall()
	must(unlist(caller(cur), id))
}

// PostPrice (admin or poster only) posts the GNOT price in micro-USD.
// It sets shop prices and decides predictions. 시세 올리기.
func PostPrice(cur realm, micro int64) {
	runtime.AssertOriginCall()
	must(postPrice(signer(cur), micro, time.Now().Unix()))
}

// SetPoster (admin only) changes the price-feed account. 시세 계정 바꾸기.
func SetPoster(cur realm, addr string) {
	runtime.AssertOriginCall()
	if signer(cur) != admin {
		panic(ErrNotAdmin.Error())
	}
	poster = addr
}

// Withdraw (admin only) takes out shop income. The reward pool and open stakes cannot be withdrawn. 상점 수입 꺼내기.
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

// Deposit adds the GNOT sent along to the prediction reward pool (anyone may fund it). 리워드 풀에 맡김.
func Deposit(cur realm) {
	runtime.AssertOriginCall()
	s := sent()
	if s <= 0 {
		panic(ErrAmount.Error())
	}
	pool += s
}

// Predict stakes the GNOT sent along (0.1–10 GNOT, 5% fee to the pool) on whether the GNOT price
// is higher (up=true) or lower after window seconds. Returns the prediction id. 예측 걸기.
func Predict(cur realm, window int, up bool) int {
	runtime.AssertOriginCall()
	id, err := placeBet(caller(cur), window, up, sent(), time.Now().Unix())
	must(err)
	return id
}

// Settle resolves prediction id and pays out: 1 won (2x net stake) · 0 lost · 2 same price (stake back)
// · 3 no new price in time (full refund). 예측 판정.
func Settle(cur realm, id int) int {
	runtime.AssertOriginCall()
	r, back, err := settle(caller(cur), id, time.Now().Unix())
	must(err)
	pay(cur, signer(cur), back)
	return r
}

// ---- 읽기 전용 (read-only, vm/qeval) ----

func AttendedToday(addr string) bool { return lastDay[addr] == today() }
func BoughtOf(addr, name string) int { return bought[addr+"|"+name] }
func LoadGame(addr string) string    { return saves[addr] }
func SavedAt(addr string) int64      { return savedAt[addr] }
func MainOf(phone string) string     { return agent[phone] }
func Price() int64                   { return price }
func PriceAt() int64                 { return priceAt }
func WinsOf(addr string) int         { return wins[addr] }

// StreakOf returns "current best" check-in streak days for addr.
func StreakOf(addr string) string {
	return strconv.Itoa(liveStreak(addr, today())) + " " + strconv.Itoa(best[addr])
}

// PriceOf returns the current GNOT price of one shop item in ugnot (-1 if unknown).
func PriceOf(name string) int64 { return cost(name) }

// Prices returns all shop prices as "item:ugnot,item:ugnot".
func Prices() string {
	var parts []string
	for name := range catalog {
		parts = append(parts, name+":"+strconv.FormatInt(cost(name), 10))
	}
	return strings.Join(parts, ",")
}

// Account returns the summary the game reads at once: "attendedToday savedAt wins".
func Account(addr string) string {
	return strconv.FormatBool(lastDay[addr] == today()) + " " + strconv.FormatInt(savedAt[addr], 10) + " " + strconv.Itoa(wins[addr])
}

// Purchases returns everything addr bought: "item:n,item:n".
func Purchases(addr string) string {
	var parts []string
	for name := range catalog {
		if n := bought[addr+"|"+name]; n > 0 {
			parts = append(parts, name+":"+strconv.Itoa(n))
		}
	}
	return strings.Join(parts, ",")
}

// Market returns the newest MarketPage open listings: "id|item|n|ugnot|seller|state|buyer;…".
func Market() string {
	var parts []string
	for i := len(listings) - 1; i >= 0 && len(parts) < MarketPage; i-- {
		if listings[i].state == 0 {
			parts = append(parts, row(i+1, listings[i]))
		}
	}
	return strings.Join(parts, ";")
}

// Mine returns every listing addr sold or bought (same format as Market).
func Mine(addr string) string {
	var parts []string
	for i, l := range listings {
		if l.seller == addr || l.buyer == addr {
			parts = append(parts, row(i+1, l))
		}
	}
	return strings.Join(parts, ";")
}

// Bets returns addr's open predictions: "id window up price at net;…".
func Bets(addr string) string {
	var parts []string
	for _, b := range bets[addr] {
		parts = append(parts, strconv.Itoa(b.id)+" "+strconv.Itoa(b.window)+" "+strconv.FormatBool(b.up)+" "+strconv.FormatInt(b.price, 10)+" "+strconv.FormatInt(b.at, 10)+" "+strconv.FormatInt(b.net, 10))
	}
	return strings.Join(parts, ";")
}

// Pool returns "pool reserved feeBP" (ugnot) for the prediction reward pool.
func Pool() string {
	return strconv.FormatInt(pool, 10) + " " + strconv.FormatInt(reserved, 10) + " " + strconv.Itoa(FeeBP)
}

// NeedPrice is read by the price poster: >0 means a prediction is waiting for a newer price.
func NeedPrice() int64 { return needPrice(time.Now().Unix()) }

// Now returns chain time (unix). The game uses it for countdowns.
func Now() int64 { return time.Now().Unix() }

// ---- gnoweb 화면 (Render) ----

// Render shows the public page. Paths: "" home · "market" · "shop" · "players" · "prediction".
func Render(path string) string {
	base := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
	day := today()
	var body string
	switch path {
	case "":
		body = renderHome(base, day)
	case "market":
		body = renderMarket(base, 30, 20)
	case "shop":
		body = renderShop(base)
	case "players":
		body = renderPlayers(day)
	case "prediction":
		body = renderPrediction(base)
	default:
		body = "## Page not found\n\nTry one of the pages above.\n"
	}
	nav := "[Home](" + base + ") · [Market](" + base + ":market) · [Shop](" + base + ":shop) · [Players](" + base + ":players) · [Prediction](" + base + ":prediction) · [Source](" + base + "$source)\n\n"
	return "# Echo Sealer: The First Seal\n\n" + nav + body +
		"\n---\n\n[Play the game](" + PlayURL + ") · [GitHub](" + RepoURL + ") · Times are chain time, UTC.\n"
}

func renderHome(base, day string) string {
	checkToday := 0
	if dayKey == day {
		checkToday = dayCount
	}
	s := "*A 2D monster-sealing RPG you play in the browser (Godot 4). This realm is the game's on-chain layer: " +
		"daily check-ins, the G-Shop, a player market, cloud saves, phone keys and a GNOT price prediction stall.*\n\n" +
		"*브라우저에서 하는 몬스터 봉인 RPG 「에코 실러」의 체인 부분입니다.*\n\n" +
		"**[▶ Play Echo Sealer](" + PlayURL + ")** · [Source code on GitHub](" + RepoURL + ")\n\n" +
		"## Live stats\n\n| | |\n|---|---|\n" +
		"| Players | " + strconv.Itoa(len(players)) + " |\n" +
		"| Check-ins today (UTC " + day + ") | " + strconv.Itoa(checkToday) + " |\n" +
		"| Check-ins total | " + strconv.Itoa(checkins) + " |\n" +
		"| Cloud saves | " + strconv.Itoa(len(saves)) + " |\n" +
		"| Shop items sold | " + strconv.Itoa(sales) + " (" + gnot(revenue) + ") |\n" +
		"| Market: open listings | " + strconv.Itoa(openTotal) + " |\n" +
		"| Market: trades | " + strconv.Itoa(trades) + " (" + gnot(volume) + " volume) |\n" +
		"| GNOT price feed | " + usd(price) + " · " + when(priceAt) + " |\n" +
		"| Prediction reward pool | " + gnot(pool) + " (open predictions: " + strconv.Itoa(openBets) + ") |\n\n" +
		"## Top check-in streaks\n\n" + streakTable(5, day) +
		renderMarket(base, 5, 5) +
		"## Try it on chain\n\nThese links open the gnoweb call page; sign with your wallet (Adena) or copy the gnokey command.\n\n" +
		"- [Attend](" + base + "$help&func=Attend): daily check-in, builds your streak\n" +
		"- [Buy a Gnotopia ticket](" + base + "$help&func=Buy&name=ticket&n=1): send " + gnot(cost("ticket")) + " (change is refunded) — see [all items](" + base + ":shop)\n" +
		"- [Predict UP in 60s](" + base + "$help&func=Predict&window=60&up=true): send 0.1–10 GNOT — see [prediction](" + base + ":prediction)\n" +
		"- [Fund the reward pool](" + base + "$help&func=Deposit): send any amount of GNOT\n\n" +
		"## How it works\n\n" +
		"- The game reads this realm with `vm/qeval` (no wallet needed) and every write is signed by the player in Adena.\n" +
		"- Prices, purchase counts, saves and prediction results are decided here. Values and dates sent by the client are never trusted.\n" +
		"- Shop prices are set in USD and converted with the posted GNOT price. Market payments go straight from buyer to seller.\n" +
		"- Items and Echoes themselves live in the game save; the chain keeps who listed, bought and paid what.\n"
	return s
}

func renderMarket(base string, nOpen, nTrades int) string {
	s := "## Market: newest open listings\n\n"
	rows := ""
	got := 0
	for i := len(listings) - 1; i >= 0 && i >= len(listings)-ScanCap && got < nOpen; i-- {
		l := listings[i]
		if l.state == 0 {
			id := strconv.Itoa(i + 1)
			rows += "| " + id + " | " + safe(l.item) + " | " + strconv.Itoa(l.n) + " | " + gnot(l.price) + " | " + short(l.seller) + " | [Buy](" + base + "$help&func=BuyListing&id=" + id + ") |\n"
			got++
		}
	}
	if rows == "" {
		s += "No open listings right now.\n\n"
	} else {
		s += "| # | Item | Qty | Price | Seller | |\n|---|---|---|---|---|---|\n" + rows + "\nTo buy, send exactly the listed price.\n\n"
	}
	s += "## Market: recent trades\n\n"
	rows = ""
	got = 0
	for i := len(listings) - 1; i >= 0 && i >= len(listings)-ScanCap && got < nTrades; i-- {
		l := listings[i]
		if l.state == 1 {
			rows += "| " + strconv.Itoa(i+1) + " | " + safe(l.item) + " | " + strconv.Itoa(l.n) + " | " + gnot(l.price) + " | " + short(l.seller) + " | " + short(l.buyer) + " |\n"
			got++
		}
	}
	if rows == "" {
		return s + "No trades yet.\n\n"
	}
	return s + "| # | Item | Qty | Price | Seller | Buyer |\n|---|---|---|---|---|---|\n" + rows + "\n"
}

func renderShop(base string) string {
	s := "## G-Shop\n\nPrices are set in USD and paid in GNOT at the posted price (" + usd(price) + " per GNOT), rounded up to 0.01 GNOT. " +
		"Send at least the price with Buy; the change comes back.\n\n| Item | Code | USD | GNOT now | Limit per account | |\n|---|---|---|---|---|---|\n"
	for _, name := range shopOrder {
		it := catalog[name]
		lim := "—"
		if it.limit > 0 {
			lim = strconv.Itoa(it.limit)
		}
		s += "| " + it.label + " | `" + name + "` | " + usd(it.usd) + " | " + gnot(cost(name)) + " | " + lim + " | [Buy](" + base + "$help&func=Buy&name=" + name + "&n=1) |\n"
	}
	return s + "\nSold so far: " + strconv.Itoa(sales) + " items for " + gnot(revenue) + ".\n"
}

func renderPlayers(day string) string {
	return "## Players\n\n" + strconv.Itoa(len(players)) + " players · " + strconv.Itoa(checkins) + " check-ins in total.\n\n" +
		"## Check-in streak leaderboard\n\nBest streak of daily check-ins (UTC days in a row). A streak breaks if you skip a day.\n\n" +
		streakTable(TopN, day)
}

func streakTable(n int, day string) string {
	if len(top) == 0 {
		return "No check-ins yet. Be the first: call `Attend`.\n\n"
	}
	s := "| Rank | Player | Best streak | Current streak | Last check-in | Prediction wins |\n|---|---|---|---|---|---|\n"
	for i, a := range top {
		if i >= n {
			break
		}
		s += "| " + strconv.Itoa(i+1) + " | " + short(a) + " | " + strconv.Itoa(best[a]) + " | " + strconv.Itoa(liveStreak(a, day)) + " | " + lastDay[a] + " | " + strconv.Itoa(wins[a]) + " |\n"
	}
	return s + "\n"
}

func renderPrediction(base string) string {
	s := "## GNOT price prediction\n\nStake 0.1–10 GNOT on whether the GNOT price will be higher (UP) or lower (DOWN) after a time window. " +
		"5% of the stake goes to the reward pool; a correct call pays back twice the rest. Same price returns the stake, " +
		"and if no new price is posted within " + strconv.Itoa(Grace/60) + " minutes after the window, everything is refunded.\n\n" +
		"| | |\n|---|---|\n" +
		"| Current price | " + usd(price) + " per GNOT |\n" +
		"| Posted | " + when(priceAt) + " |\n" +
		"| Reward pool (free) | " + gnot(pool) + " |\n" +
		"| Reserved for open predictions | " + gnot(reserved) + " |\n" +
		"| Stakes held | " + gnot(held) + " |\n" +
		"| Open predictions | " + strconv.Itoa(openBets) + " |\n" +
		"| Predictions placed (all time) | " + strconv.Itoa(betSeq) + " |\n"
	if w := needPrice(time.Now().Unix()); w > 0 {
		s += "| Waiting for a new price since | " + when(w) + " |\n"
	}
	return s + "\nWindows: 30s, 1m, 3m, 5m, 15m, 30m, 1h, 24h (`window` in seconds).\n\n" +
		"- [Predict UP in 60s](" + base + "$help&func=Predict&window=60&up=true) · [Predict DOWN in 60s](" + base + "$help&func=Predict&window=60&up=false)\n" +
		"- [Settle a prediction](" + base + "$help&func=Settle) (needs its id)\n" +
		"- [Fund the reward pool](" + base + "$help&func=Deposit)\n"
}

// dec: 백만 분의 1 단위 정수를 소수로 ("1.25", "0.037754")
func dec(v int64) string {
	neg := ""
	if v < 0 {
		neg, v = "-", -v
	}
	s := neg + strconv.FormatInt(v/1_000_000, 10)
	if f := v % 1_000_000; f > 0 {
		s += "." + strings.TrimRight(strconv.FormatInt(f+1_000_000, 10)[1:], "0")
	}
	return s
}

func gnot(u int64) string { return dec(u) + " GNOT" }
func usd(m int64) string  { return "$" + dec(m) }

func when(t int64) string {
	if t == 0 {
		return "initial value set at deploy"
	}
	return time.Unix(t, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func short(a string) string {
	if len(a) < 14 {
		return "`" + a + "`"
	}
	return "`" + a[:8] + "…" + a[len(a)-4:] + "`"
}

// safe: 플레이어가 지은 아이템 이름을 코드 칸에 넣어 마크다운으로 안 풀리게 ("|" 는 list 가 이미 막음)
func safe(s string) string { return "`" + strings.ReplaceAll(s, "`", "'") + "`" }
