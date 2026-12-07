// Package echoshop: 에코 실러(Echo Sealer) 해커톤 데모용 realm.
//
//   - G 코인은 이 realm 안에만 기록되는 게임 포인트다. 출금·현금 교환 함수가 없다.
//     플레이어끼리는 장터(List/BuyListing)에서 게임 아이템 값으로만 G가 오간다.
//     현금 가치 없음 · 테스트넷 전용 · 메인넷 미지원.
//   - 잔액·가격·구매 수량·저장 데이터·예측 결과는 모두 이 realm이 정한다. 클라이언트가 보낸 금액·날짜는 쓰지 않는다.
//   - 게임은 BoughtOf(주소, 상품)을 읽어 "아직 안 받은 만큼"만 가방에 넣는다 (받은 수는 게임 저장에 기록).
package echoshop

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"
)

const (
	QuestReward  = 50        // 지갑 연결 퀘스트 보상 (계정당 한 번)
	AttendReward = 10        // 하루 출석
	GPerGnot     = 100       // 테스트 GNOT 1개 = 100 G
	UgnotPerGnot = 1_000_000 // 1 GNOT = 1,000,000 ugnot
	MaxSave      = 48_000    // 저장 데이터 최대 길이 (글자)
	MaxBet       = 50        // 예측 한 번에 걸 수 있는 G
	PayoutPct    = 190       // 맞히면 건 G의 1.9배
	LinkTTL      = 600       // 휴대폰 연결 코드가 살아 있는 시간 (초)
	MaxOpen      = 10        // 한 계정이 장터에 동시에 올려 둘 수 있는 수
	MaxPrice     = 100_000   // 장터 한 건의 최고 값 (G)
	MarketPage   = 60        // Market() 이 돌려주는 최신 매물 수
)

var (
	ErrQuestDone    = errors.New("quest reward already claimed")
	ErrAttended     = errors.New("already attended today (UTC)")
	ErrUnknownItem  = errors.New("unknown item")
	ErrInsufficient = errors.New("insufficient G coins")
	ErrAmount       = errors.New("invalid amount")
	ErrLimit        = errors.New("purchase limit reached")
	ErrSaveSize     = errors.New("save data too large or empty")
	ErrCode         = errors.New("link code must be 6 digits")
	ErrNotAdmin     = errors.New("caller is not the admin")
	ErrNoPrice      = errors.New("no price posted yet")
	ErrWindow       = errors.New("unknown prediction window")
	ErrBetOpen      = errors.New("an open prediction already exists")
	ErrNoBet        = errors.New("no open prediction")
	ErrTooEarly     = errors.New("prediction window has not ended, or no newer price posted")
	ErrListing      = errors.New("invalid listing (item name, count or price)")
	ErrTooMany      = errors.New("too many open listings")
	ErrNoListing    = errors.New("listing not found or already closed")
	ErrOwnListing   = errors.New("cannot buy your own listing")
	ErrNotSeller    = errors.New("only the seller can cancel a listing")
)

// 상품: 가격(G)과 계정당 최대 구매 수 (0 = 제한 없음)
type item struct {
	price int
	limit int
}

var catalog = map[string]item{
	"egg_aurora":    {120, 3}, // 오로라 알: 필드에 없는 특수 에코
	"egg_gnome":     {120, 3}, // 놈 정령의 알
	"ticket":        {30, 0},  // 그노트피아 입장권
	"return_set":    {40, 0},  // 귀환 정령석 50개 묶음
	"seal_prism":    {30, 0},  // 프리즘 실 10장 (봉인 확률↑)
	"bait_star":     {20, 0},  // 별가루 미끼 10개
	"dye_hair":      {25, 0},  // 머리 염료
	"dye_cloth":     {25, 0},  // 의상 염료
	"reset_class":   {60, 0},  // 클래스 초기화 두루마리
	"reset_stat":    {60, 0},  // 스탯 초기화 두루마리
	"rename":        {50, 0},  // 닉네임 변경권
	"bag_slot":      {15, 10}, // 배낭 확장권 (한 장에 2칸, 30칸 → 50칸까지 열 장)
	"arena_pass":    {20, 0},  // 투기장 참가권
	"cos_gnome_hat": {50, 1},  // 꾸미기: 놈 고깔모자
	"cos_star_cape": {50, 1},  // 꾸미기: 별빛 망토
	"cos_halo":      {80, 1},  // 꾸미기: 잔향 고리
}

// 예측 시간 창(초)
var windows = map[int]bool{30: true, 60: true, 180: true, 300: true, 900: true, 1800: true, 3600: true, 86400: true}

type bet struct {
	window int
	up     bool
	amount int
	price  int64 // 걸 때의 가격 (마이크로 달러)
	at     int64 // 건 시각 (unix)
}

// 장터 매물. 아이템 자체는 게임 저장에 있고, 여기에는 "누가 무엇을 얼마에 내놓았고 누가 샀나"만 남는다.
// 게임은 Mine(주소)를 읽어 산 것은 가방에 넣고, 거둔 것은 돌려준다 (처리한 번호는 게임 저장에 기록).
type listing struct {
	seller string
	item   string
	n      int
	price  int
	buyer  string
	state  int // 0 판매 중 · 1 팔림 · 2 거둠
}

var (
	listings  = []listing{}         // 번호 = 순서 + 1
	openCount = map[string]int{}    // 주소 → 판매 중인 매물 수
	admin     = ""                  // 가격을 올리는 계정 (배포한 계정)
	balance   = map[string]int{}    // 주소 → G
	questDone = map[string]bool{}   // 주소 → 지갑 연결 퀘스트 보상 받음
	lastDay   = map[string]string{} // 주소 → 마지막 출석 UTC 날짜
	bought    = map[string]int{}    // 주소|상품 → 산 수
	saves     = map[string]string{} // 주소 → 저장 데이터
	savedAt   = map[string]int64{}  // 주소 → 저장 시각 (unix)
	bets      = map[string]bet{}    // 주소 → 열린 예측 (한 번에 하나)
	wins      = map[string]int{}    // 주소 → 맞힌 횟수
	links     = map[string]string{} // 연결 코드 → 주소 (휴대폰 잇기: 읽기만 됨)
	linkAt    = map[string]int64{}  // 연결 코드 → 등록 시각 (unix)
	price     int64                 // 마지막으로 올라온 GNOT 가격 (마이크로 달러)
	priceAt   int64                 // 그 시각 (unix)
)

func init() {
	admin = unsafe.OriginCaller().String()
}

func today() string { return time.Now().UTC().Format("2006-01-02") }

// ---- 내부 규칙 (테스트가 직접 검사) ----

func claimQuest(addr string) error {
	if questDone[addr] {
		return ErrQuestDone
	}
	questDone[addr] = true
	balance[addr] += QuestReward
	return nil
}

func attend(addr, day string) error {
	if lastDay[addr] == day {
		return ErrAttended
	}
	lastDay[addr] = day
	balance[addr] += AttendReward
	return nil
}

func buyG(addr string, ugnot int64) (int, error) {
	if ugnot < UgnotPerGnot/GPerGnot {
		return 0, ErrAmount
	}
	g := int(ugnot * GPerGnot / UgnotPerGnot)
	balance[addr] += g
	return g, nil
}

func buy(addr, name string, n int) error {
	it, ok := catalog[name]
	if !ok {
		return ErrUnknownItem
	}
	if n <= 0 || n > 99 {
		return ErrAmount
	}
	k := addr + "|" + name
	if it.limit > 0 && bought[k]+n > it.limit {
		return ErrLimit
	}
	if balance[addr] < it.price*n {
		return ErrInsufficient
	}
	balance[addr] -= it.price * n // 차감과 구매 기록을 한 번에
	bought[k] += n
	return nil
}

func save(addr, data string, now int64) error {
	if data == "" || len(data) > MaxSave {
		return ErrSaveSize
	}
	saves[addr] = data
	savedAt[addr] = now
	return nil
}

// 휴대폰에 뜬 6자리 코드를 PC 지갑이 서명해 등록. 휴대폰은 코드로 주소만 알아냄 (서명 권한은 넘어가지 않음)
func link(addr, code string, now int64) error {
	if len(code) != 6 {
		return ErrCode
	}
	for _, c := range code {
		if c < '0' || c > '9' {
			return ErrCode
		}
	}
	links[code] = addr
	linkAt[code] = now
	return nil
}

func linked(code string, now int64) string {
	if now-linkAt[code] > LinkTTL {
		return ""
	}
	return links[code]
}

func list(addr, item string, n, price int) (int, error) {
	if item == "" || len(item) > 60 || strings.ContainsAny(item, "|;\n") || n <= 0 || n > 99 || price <= 0 || price > MaxPrice {
		return 0, ErrListing
	}
	if openCount[addr] >= MaxOpen {
		return 0, ErrTooMany
	}
	listings = append(listings, listing{seller: addr, item: item, n: n, price: price})
	openCount[addr]++
	return len(listings), nil
}

func buyListing(addr string, id int) error {
	if id <= 0 || id > len(listings) || listings[id-1].state != 0 {
		return ErrNoListing
	}
	l := listings[id-1]
	if l.seller == addr {
		return ErrOwnListing
	}
	if balance[addr] < l.price {
		return ErrInsufficient
	}
	balance[addr] -= l.price // 값 치르기와 매물 닫기를 한 번에
	balance[l.seller] += l.price
	l.buyer = addr
	l.state = 1
	listings[id-1] = l
	openCount[l.seller]--
	return nil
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
	return strconv.Itoa(id) + "|" + l.item + "|" + strconv.Itoa(l.n) + "|" + strconv.Itoa(l.price) + "|" + l.seller + "|" + strconv.Itoa(l.state) + "|" + l.buyer
}

func postPrice(who string, micro int64, now int64) error {
	if admin == "" || who != admin {
		return ErrNotAdmin
	}
	if micro <= 0 {
		return ErrAmount
	}
	price, priceAt = micro, now
	return nil
}

func placeBet(addr string, window int, up bool, amount int, now int64) error {
	if !windows[window] {
		return ErrWindow
	}
	if price <= 0 {
		return ErrNoPrice
	}
	if amount <= 0 || amount > MaxBet {
		return ErrAmount
	}
	if _, open := bets[addr]; open {
		return ErrBetOpen
	}
	if balance[addr] < amount {
		return ErrInsufficient
	}
	balance[addr] -= amount
	bets[addr] = bet{window, up, amount, price, now}
	return nil
}

// settle: 창이 끝났고 그 뒤에 새 가격이 올라왔으면 정산. 결과: 1 맞힘 · 0 틀림 · 2 같은 값(돌려줌)
func settle(addr string, now int64) (int, error) {
	b, open := bets[addr]
	if !open {
		return 0, ErrNoBet
	}
	end := b.at + int64(b.window)
	if now < end || priceAt < end {
		return 0, ErrTooEarly
	}
	delete(bets, addr)
	if price == b.price {
		balance[addr] += b.amount
		return 2, nil
	}
	if (price > b.price) == b.up {
		balance[addr] += b.amount * PayoutPct / 100
		wins[addr]++
		return 1, nil
	}
	return 0, nil
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func caller(cur realm) string { return cur.Previous().Address().String() }

// ---- 서명이 필요한 호출 ----

// ClaimQuest: 지갑 연결 퀘스트 보상 (계정당 한 번, +50 G).
func ClaimQuest(cur realm) {
	runtime.AssertOriginCall()
	must(claimQuest(caller(cur)))
}

// Attend: 하루 한 번 출석 (+10 G).
func Attend(cur realm) {
	runtime.AssertOriginCall()
	must(attend(caller(cur), today()))
}

// BuyG: 함께 보낸 테스트 GNOT만큼 G 적립 (1 GNOT = 100 G).
func BuyG(cur realm) int {
	runtime.AssertOriginCall()
	g, err := buyG(caller(cur), unsafe.OriginSend().AmountOf("ugnot"))
	must(err)
	return g
}

// Buy: G로 상품 구매. 게임은 BoughtOf 를 읽어 가방에 넣는다.
func Buy(cur realm, name string, n int) {
	runtime.AssertOriginCall()
	must(buy(caller(cur), name, n))
}

// SaveGame: 게임 저장을 이 계정 앞으로 올림 (덮어씀).
func SaveGame(cur realm, data string) {
	runtime.AssertOriginCall()
	must(save(caller(cur), data, time.Now().Unix()))
}

// Link: 휴대폰에 뜬 연결 코드를 이 계정 앞으로 등록 (10분 동안 유효).
func Link(cur realm, code string) {
	runtime.AssertOriginCall()
	must(link(caller(cur), code, time.Now().Unix()))
}

// List: 게임 아이템 n개를 price G에 장터에 내놓음. 매물 번호를 돌려줌.
func List(cur realm, item string, n int, price int) int {
	runtime.AssertOriginCall()
	id, err := list(caller(cur), item, n, price)
	must(err)
	return id
}

// BuyListing: 다른 사람이 내놓은 매물을 G로 삼. G는 판 사람에게 넘어감.
func BuyListing(cur realm, id int) {
	runtime.AssertOriginCall()
	must(buyListing(caller(cur), id))
}

// Unlist: 내가 내놓은 매물을 거둠.
func Unlist(cur realm, id int) {
	runtime.AssertOriginCall()
	must(unlist(caller(cur), id))
}

// PostPrice: 관리 계정이 GNOT 가격(마이크로 달러)을 올림.
func PostPrice(cur realm, micro int64) {
	runtime.AssertOriginCall()
	must(postPrice(caller(cur), micro, time.Now().Unix()))
}

// Predict: GNOT 가격이 window 초 뒤 오를지(up) 내릴지에 G를 검.
func Predict(cur realm, window int, up bool, amount int) {
	runtime.AssertOriginCall()
	must(placeBet(caller(cur), window, up, amount, time.Now().Unix()))
}

// Settle: 내 예측을 정산. 1 맞힘 · 0 틀림 · 2 같은 값.
func Settle(cur realm) int {
	runtime.AssertOriginCall()
	r, err := settle(caller(cur), time.Now().Unix())
	must(err)
	return r
}

// ---- 읽기 전용 (vm/qeval) ----

func BalanceOf(addr string) int      { return balance[addr] }
func QuestDone(addr string) bool     { return questDone[addr] }
func AttendedToday(addr string) bool { return lastDay[addr] == today() }
func BoughtOf(addr, name string) int { return bought[addr+"|"+name] }
func LoadGame(addr string) string    { return saves[addr] }
func SavedAt(addr string) int64      { return savedAt[addr] }
func LinkedAddr(code string) string  { return linked(code, time.Now().Unix()) }
func Price() int64                   { return price }
func PriceAt() int64                 { return priceAt }
func WinsOf(addr string) int         { return wins[addr] }

// PriceOf: 상품 가격 (없는 상품이면 -1).
func PriceOf(name string) int {
	if it, ok := catalog[name]; ok {
		return it.price
	}
	return -1
}

// Account: 게임이 한 번에 읽는 요약 "잔액 퀘스트 출석 저장시각 맞힌수".
func Account(addr string) string {
	return strconv.Itoa(balance[addr]) + " " + strconv.FormatBool(questDone[addr]) + " " + strconv.FormatBool(lastDay[addr] == today()) + " " + strconv.FormatInt(savedAt[addr], 10) + " " + strconv.Itoa(wins[addr])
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

// Market: 판매 중인 매물 (최신 MarketPage 개) "번호|아이템|수|값|판 사람|상태|산 사람;…".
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

// OpenBet: 열린 예측 "창 방향 금액 가격 시각" (없으면 "").
func OpenBet(addr string) string {
	b, ok := bets[addr]
	if !ok {
		return ""
	}
	return strconv.Itoa(b.window) + " " + strconv.FormatBool(b.up) + " " + strconv.Itoa(b.amount) + " " + strconv.FormatInt(b.price, 10) + " " + strconv.FormatInt(b.at, 10)
}

func Render(path string) string {
	return "# Echo Sealer — echoshop\n\n해커톤 데모 전용 · G 코인은 게임 포인트(현금 가치 없음, 출금 없음 · 장터에서 아이템 값으로만 오감) · 테스트넷 전용\n\n" +
		"- 지갑 연결 퀘스트 +" + strconv.Itoa(QuestReward) + " G, 출석 +" + strconv.Itoa(AttendReward) + " G\n" +
		"- 장터 매물 수(누적): " + strconv.Itoa(len(listings)) + "\n" +
		"- GNOT 가격(마이크로 달러): " + strconv.FormatInt(price, 10) + "\n"
}
