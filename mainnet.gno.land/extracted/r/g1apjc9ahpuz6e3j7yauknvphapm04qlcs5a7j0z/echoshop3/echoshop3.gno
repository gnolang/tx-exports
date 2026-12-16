// Package echoshop3 is the on-chain layer of "Echo Sealer: The First Seal", a 2D monster-sealing RPG
// for the browser (Godot 4). Play: https://echosealer.itch.io/echo-sealer
//
// v3 (replaces echoshop): no price feed and no prediction stall. Shop prices are fixed in GNOT.
// Market payments are held in escrow until the buyer confirms delivery in the game
// (or HoldDays pass without a dispute); a dispute is settled by the admin with a public result.
// Team wallets are marked and left out of the public player stats.
//
// 한국어 메모:
//   - 상점 값은 GNOT(ugnot)으로 정해 둔다. 시세를 올리는 사람이 없다.
//   - 장터: 산 사람이 낸 GNOT은 realm이 맡아 두고, 산 사람이 Confirm 하거나 HoldDays 동안 이의가 없으면 판 사람에게 간다.
//   - 이의(Dispute)는 산 사람이 HoldDays 안에, 판정(Resolve)은 관리자가, 결과는 화면에 남는다.
//   - 관리자는 상점 수입만 꺼낼 수 있고, 맡아 둔 장터 돈은 꺼낼 수 없다.
package echoshop3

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
	HoldDays   = 3                                          // 장터 돈을 맡아 두는 날 수 (이 안에 산 사람이 이의 가능)
	MaxReason  = 140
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
	ErrListing      = errors.New("invalid listing (item name, count or price)")
	ErrTooMany      = errors.New("too many open listings")
	ErrNoListing    = errors.New("listing not found or already closed")
	ErrOwnListing   = errors.New("cannot buy your own listing")
	ErrNotSeller    = errors.New("only the seller can cancel a listing")
	ErrExact        = errors.New("send exactly the listing price")
	ErrPhone        = errors.New("invalid phone address")
	ErrNotBuyer     = errors.New("only the buyer can do this")
	ErrHeld         = errors.New("payment is not held for this listing")
	ErrHoldOpen     = errors.New("the buyer can still confirm or dispute; claim after the hold")
	ErrHoldOver     = errors.New("the hold is over; the seller can claim")
	ErrNotDisputed  = errors.New("listing is not disputed")
	ErrReason       = errors.New("reason must be 1-140 characters")
)

type item struct {
	ugnot int64  // 값 (ugnot)
	limit int    // 계정당 살 수 있는 수 (0 = 제한 없음)
	label string // Render 에 보이는 영어 이름
}

// shopOrder: Render 의 상점 표 순서 (catalog 와 같은 이름들)
var shopOrder = []string{"egg_aurora", "egg_gnome", "ticket", "return_set", "seal_prism", "bait_star", "dye_hair", "dye_cloth", "reset_class", "reset_stat", "rename", "socket_awl", "bag_slot", "arena_pass", "char_slot", "cos_gnome_hat", "cos_star_cape", "cos_halo"}

var catalog = map[string]item{
	"egg_aurora": {1_280_000, 3, "Aurora Egg (rare Echo not found in the wild)"}, // 오로라 알: 필드에 없는 특수 에코
	"egg_gnome": {1_280_000, 3, "Gnome Spirit Egg"},                             // 놈 정령의 알
	"ticket": {320_000, 0, "Gnotopia Entry Ticket"},                        // 그노트피아 입장권
	"return_set": {430_000, 0, "Return Spirit Stones x50"},                     // 귀환 정령석 50개 묶음
	"seal_prism": {320_000, 0, "Prism Seals x10 (higher seal chance)"},         // 프리즘 실 10장 (봉인 확률↑)
	"bait_star": {220_000, 0, "Stardust Bait x10"},                             // 별가루 미끼 10개
	"dye_hair": {270_000, 0, "Hair Dye"},                                     // 머리 염료
	"dye_cloth": {270_000, 0, "Outfit Dye"},                                   // 의상 염료
	"reset_class": {640_000, 0, "Class Reset Scroll"},                           // 클래스 초기화 두루마리
	"reset_stat": {640_000, 0, "Stat Reset Scroll"},                            // 스탯 초기화 두루마리
	"rename": {530_000, 0, "Rename Ticket"},                                // 닉네임 변경권
	"socket_awl": {160_000, 0, "Socket Awl (adds a socket)"},                    // 소켓 송곳 (소켓 0칸 장비에 한 칸)
	"bag_slot": {160_000, 10, "Bag Expansion"},                                // 배낭 확장권
	"arena_pass": {220_000, 0, "Arena Pass"},                                    // 투기장 참가권
	"char_slot": {1_060_000, 2, "Character Slot"},                               // 캐릭터 칸 확장 (계정당 둘까지)
	"cos_gnome_hat": {530_000, 1, "Cosmetic: Gnome Hat"},                          // 꾸미기: 놈 고깔모자
	"cos_star_cape": {530_000, 1, "Cosmetic: Starlight Cape"},                     // 꾸미기: 별빛 망토
	"cos_halo": {850_000, 1, "Cosmetic: Echo Halo"},                          // 꾸미기: 잔향 고리
}

// 장터 매물. 아이템은 게임 저장에 있고, 체인은 "누가 무엇을 얼마에 내놓고 누가 샀나"와 그 돈을 맡는다.
// 게임은 Mine(주소)를 읽어 산 것은 가방에 넣고 Confirm 을 부른다. 아이템이 안 오면 산 사람은 Dispute.
// state: 0 판매 중 · 1 판 사람에게 지급됨 · 2 거둠 · 3 돈 맡아 둠 · 4 이의 중 · 5 산 사람에게 환불
type listing struct {
	seller string
	item   string
	n      int
	price  int64 // ugnot
	buyer  string
	state  int
	paidAt int64  // 산 시각 (unix)
	note   string // 이의·판정 이유 (공개)
}

var (
	listings  = []listing{}         // 번호 = 순서 + 1
	openCount = map[string]int{}    // 주소 → 판매 중인 매물 수
	admin     = ""                  // 배포한 계정
	agent     = map[string]string{} // 휴대폰 열쇠 주소 → 본 계정 주소
	lastDay   = map[string]string{} // 주소 → 마지막 출석 UTC 날짜
	bought    = map[string]int{}    // 주소|상품 → 산 수
	saves     = map[string]string{} // 주소 → 저장 데이터
	savedAt   = map[string]int64{}  // 주소 → 저장 시각 (unix)
	income    int64                 // 상점 수입 (관리자가 꺼낼 수 있는 몫)
	escrow    int64                 // 장터에서 맡아 둔 돈 (꺼낼 수 없음)
	team      = map[string]bool{}   // 팀 지갑 (통계에서 뺌)

	// 아래는 Render(공개 통계)용. 게임은 읽지 않는다.
	players   = map[string]bool{} // 한 번이라도 출석·구매·저장·장터를 한 주소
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
)

func init() {
	admin = unsafe.OriginCaller().String()
}

func today() string { return time.Now().UTC().Format("2006-01-02") }

// ---- 내부 규칙 (테스트가 직접 검사) ----

// cost: 상품 한 개의 값 (ugnot)
func cost(name string) int64 {
	it, ok := catalog[name]
	if !ok {
		return -1
	}
	return it.ugnot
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

// buyListing: paid 는 함께 보낸 ugnot (값과 꼭 같아야 함). 돈은 realm 이 맡아 둠
func buyListing(addr string, id int, paid, now int64) (string, error) {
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
	l.state = 3
	l.paidAt = now
	listings[id-1] = l
	escrow += l.price
	openCount[l.seller]--
	openTotal--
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
	return strconv.Itoa(id) + "|" + l.item + "|" + strconv.Itoa(l.n) + "|" + strconv.FormatInt(l.price, 10) + "|" + l.seller + "|" + strconv.Itoa(l.state) + "|" + l.buyer + "|" + strconv.FormatInt(l.paidAt, 10)
}

func held(id int) (listing, error) {
	if id <= 0 || id > len(listings) {
		return listing{}, ErrNoListing
	}
	return listings[id-1], nil
}

func release(id int, state int, to string) (string, int64) {
	l := listings[id-1]
	l.state = state
	listings[id-1] = l
	escrow -= l.price
	if state == 1 {
		trades++
		volume += l.price
	}
	return to, l.price
}

// confirm: 산 사람이 받았다고 하면 판 사람에게 지급
func confirm(addr string, id int) (string, int64, error) {
	l, err := held(id)
	if err != nil {
		return "", 0, err
	}
	if l.buyer != addr {
		return "", 0, ErrNotBuyer
	}
	if l.state != 3 {
		return "", 0, ErrHeld
	}
	to, amt := release(id, 1, l.seller)
	return to, amt, nil
}

// claim: HoldDays 가 지나도록 이의가 없으면 누구나 판 사람에게 지급시킴
func claim(id int, now int64) (string, int64, error) {
	l, err := held(id)
	if err != nil {
		return "", 0, err
	}
	if l.state != 3 {
		return "", 0, ErrHeld
	}
	if now < l.paidAt+HoldDays*86400 {
		return "", 0, ErrHoldOpen
	}
	to, amt := release(id, 1, l.seller)
	return to, amt, nil
}

func reason(s string) (string, error) {
	s = strings.TrimSpace(s)
	if s == "" || len(s) > MaxReason || strings.ContainsAny(s, "|;\n<>[]()`") {
		return "", ErrReason
	}
	return s, nil
}

// dispute: 산 사람이 HoldDays 안에 이의. 관리자 판정까지 돈은 그대로 맡아 둠
func dispute(addr string, id int, why string, now int64) error {
	l, err := held(id)
	if err != nil {
		return err
	}
	if l.buyer != addr {
		return ErrNotBuyer
	}
	if l.state != 3 {
		return ErrHeld
	}
	if now >= l.paidAt+HoldDays*86400 {
		return ErrHoldOver
	}
	r, err := reason(why)
	if err != nil {
		return err
	}
	l.state, l.note = 4, "dispute: "+r
	listings[id-1] = l
	return nil
}

// resolve: 관리자가 이의를 판정. refund 면 산 사람에게, 아니면 판 사람에게
func resolve(by string, id int, refund bool, why string) (string, int64, error) {
	if by != admin {
		return "", 0, ErrNotAdmin
	}
	l, err := held(id)
	if err != nil {
		return "", 0, err
	}
	if l.state != 4 {
		return "", 0, ErrNotDisputed
	}
	r, err := reason(why)
	if err != nil {
		return "", 0, err
	}
	l.note += " · admin: " + r
	listings[id-1] = l
	if refund {
		to, amt := release(id, 5, l.buyer)
		return to, amt, nil
	}
	to, amt := release(id, 1, l.seller)
	return to, amt, nil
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

// BuyListing buys listing id. Send exactly its price; the GNOT is held until the buyer confirms (or HoldDays pass). 매물 사기.
func BuyListing(cur realm, id int) {
	runtime.AssertOriginCall()
	_, err := buyListing(caller(cur), id, sent(), time.Now().Unix())
	must(err)
}

// Confirm (buyer) says the item arrived in the game; the held GNOT goes to the seller. 받았음 확인.
func Confirm(cur realm, id int) {
	runtime.AssertOriginCall()
	to, amt, err := confirm(caller(cur), id)
	must(err)
	pay(cur, to, amt)
}

// Claim (anyone) pays the seller once HoldDays have passed without a dispute. 기한 지나 판 사람에게 지급.
func Claim(cur realm, id int) {
	runtime.AssertOriginCall()
	to, amt, err := claim(id, time.Now().Unix())
	must(err)
	pay(cur, to, amt)
}

// Dispute (buyer, within HoldDays) holds the payment until the admin decides. 이의 제기.
func Dispute(cur realm, id int, why string) {
	runtime.AssertOriginCall()
	must(dispute(caller(cur), id, why, time.Now().Unix()))
}

// Resolve (admin only) settles a dispute: refund the buyer or pay the seller. The reason is public. 이의 판정.
func Resolve(cur realm, id int, refund bool, why string) {
	runtime.AssertOriginCall()
	to, amt, err := resolve(signer(cur), id, refund, why)
	must(err)
	pay(cur, to, amt)
}

// SetTeam (admin only) marks a team wallet; it is shown as (team) and left out of player stats. 팀 지갑 표시.
func SetTeam(cur realm, addr string, on bool) {
	runtime.AssertOriginCall()
	if signer(cur) != admin {
		panic(ErrNotAdmin.Error())
	}
	if on {
		team[addr] = true
	} else {
		delete(team, addr)
	}
}

// Unlist cancels one of the caller's open listings. 내 매물을 거둠.
func Unlist(cur realm, id int) {
	runtime.AssertOriginCall()
	must(unlist(caller(cur), id))
}

// Withdraw (admin only) takes out shop income. Market escrow cannot be withdrawn. 상점 수입 꺼내기.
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

// ---- 읽기 전용 (read-only, vm/qeval) ----

func AttendedToday(addr string) bool { return lastDay[addr] == today() }
func BoughtOf(addr, name string) int { return bought[addr+"|"+name] }
func LoadGame(addr string) string    { return saves[addr] }
func SavedAt(addr string) int64      { return savedAt[addr] }
func MainOf(phone string) string     { return agent[phone] }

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

// Account returns the summary the game reads at once: "attendedToday savedAt 0" (last field kept for old clients).
func Account(addr string) string {
	return strconv.FormatBool(lastDay[addr] == today()) + " " + strconv.FormatInt(savedAt[addr], 10) + " 0"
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

// Market returns the newest MarketPage open listings: "id|item|n|ugnot|seller|state|buyer|paidAt;…".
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

// Now returns chain time (unix). The game uses it for countdowns.
func Now() int64 { return time.Now().Unix() }

// ---- gnoweb 화면 (Render) ----

// Render shows the public page. Paths: "" home · "market" · "shop" · "players".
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
	default:
		body = "## Page not found\n\nTry one of the pages above.\n"
	}
	nav := "[Home](" + base + ") · [Market](" + base + ":market) · [Shop](" + base + ":shop) · [Players](" + base + ":players) · [Source](" + base + "$source)\n\n"
	return "# Echo Sealer: The First Seal\n\n" + nav + body +
		"\n---\n\n[Play the game](" + PlayURL + ") · [GitHub](" + RepoURL + ") · Times are chain time, UTC.\n"
}

func renderHome(base, day string) string {
	checkToday := 0
	if dayKey == day {
		checkToday = dayCount
	}
	s := "*A 2D monster-sealing RPG you play in the browser (Godot 4). This realm is the game's on-chain layer: " +
		"daily check-ins, the G-Shop (fixed GNOT prices), a player market with escrow, cloud saves and phone keys.*\n\n" +
		"*브라우저에서 하는 몬스터 봉인 RPG 「에코 실러」의 체인 부분입니다.*\n\n" +
		"**[▶ Play Echo Sealer](" + PlayURL + ")** · [Source code on GitHub](" + RepoURL + ")\n\n" +
		"## Live stats\n\n| | |\n|---|---|\n" +
		"| Players (team wallets not counted) | " + strconv.Itoa(nPlayers()) + " |\n" +
		"| Check-ins today (UTC " + day + ") | " + strconv.Itoa(checkToday) + " |\n" +
		"| Check-ins total | " + strconv.Itoa(checkins) + " |\n" +
		"| Cloud saves | " + strconv.Itoa(len(saves)) + " |\n" +
		"| Shop items sold | " + strconv.Itoa(sales) + " (" + gnot(revenue) + ") |\n" +
		"| Market: open listings | " + strconv.Itoa(openTotal) + " |\n" +
		"| Market: trades paid out | " + strconv.Itoa(trades) + " (" + gnot(volume) + " volume) |\n" +
		"| Market: GNOT held in escrow | " + gnot(escrow) + " |\n\n" +
		"## Top check-in streaks\n\n" + streakTable(5, day) +
		renderMarket(base, 5, 5) +
		"## Try it on chain\n\nThese links open the gnoweb call page; sign with your wallet (Adena) or copy the gnokey command.\n\n" +
		"- [Attend](" + base + "$help&func=Attend): daily check-in, builds your streak\n" +
		"- [Buy a Gnotopia ticket](" + base + "$help&func=Buy&name=ticket&n=1): send " + gnot(cost("ticket")) + " (change is refunded) — see [all items](" + base + ":shop)\n" +
		"\n" +
		"## How it works\n\n" +
		"- The game reads this realm with `vm/qeval` (no wallet needed) and every write is signed by the player in Adena.\n" +
		"- Prices, purchase counts and saves are decided here. Values and dates sent by the client are never trusted.\n" +
		"- Shop prices are fixed in GNOT (no price feed). Market payments are held here until the buyer confirms, or " + strconv.Itoa(HoldDays) + " days pass without a dispute; disputes are settled by the admin with a public reason.\n" +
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
		s += "| # | Item | Qty | Price | Seller | |\n|---|---|---|---|---|---|\n" + rows + "\nTo buy, send exactly the listed price. The payment is held until you confirm the item arrived (or " + strconv.Itoa(HoldDays) + " days pass).\n\n"
	}
	s += "## Market: recent trades\n\n"
	rows = ""
	got = 0
	for i := len(listings) - 1; i >= 0 && i >= len(listings)-ScanCap && got < nTrades; i-- {
		l := listings[i]
		if l.state >= 3 || l.state == 1 {
			rows += "| " + strconv.Itoa(i+1) + " | " + safe(l.item) + " | " + strconv.Itoa(l.n) + " | " + gnot(l.price) + " | " + short(l.seller) + " | " + short(l.buyer) + " | " + stateName(l.state) + " " + l.note + " |\n"
			got++
		}
	}
	if rows == "" {
		return s + "No trades yet.\n\n"
	}
	return s + "| # | Item | Qty | Price | Seller | Buyer | Payment |\n|---|---|---|---|---|---|---|\n" + rows + "\n"
}

func renderShop(base string) string {
	s := "## G-Shop\n\nPrices are fixed in GNOT. Send at least the price with Buy; the change comes back.\n\n| Item | Code | Price | Limit per account | |\n|---|---|---|---|---|\n"
	for _, name := range shopOrder {
		it := catalog[name]
		lim := "—"
		if it.limit > 0 {
			lim = strconv.Itoa(it.limit)
		}
		s += "| " + it.label + " | `" + name + "` | " + gnot(it.ugnot) + " | " + lim + " | [Buy](" + base + "$help&func=Buy&name=" + name + "&n=1) |\n"
	}
	return s + "\nSold so far: " + strconv.Itoa(sales) + " items for " + gnot(revenue) + ".\n"
}

func renderPlayers(day string) string {
	return "## Players\n\n" + strconv.Itoa(nPlayers()) + " players (team wallets not counted) · " + strconv.Itoa(checkins) + " check-ins in total.\n\n" +
		"## Check-in streak leaderboard\n\nBest streak of daily check-ins (UTC days in a row). A streak breaks if you skip a day.\n\n" +
		streakTable(TopN, day)
}

func streakTable(n int, day string) string {
	if len(top) == 0 {
		return "No check-ins yet. Be the first: call `Attend`.\n\n"
	}
	s := "| Rank | Player | Best streak | Current streak | Last check-in |\n|---|---|---|---|---|\n"
	for i, a := range top {
		if i >= n {
			break
		}
		s += "| " + strconv.Itoa(i+1) + " | " + short(a) + " | " + strconv.Itoa(best[a]) + " | " + strconv.Itoa(liveStreak(a, day)) + " | " + lastDay[a] + " |\n"
	}
	return s + "\n"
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

func when(t int64) string {
	if t == 0 {
		return "initial value set at deploy"
	}
	return time.Unix(t, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func short(a string) string {
	t := ""
	if team[a] {
		t = " (team)"
	}
	if len(a) < 14 {
		return "`" + a + "`" + t
	}
	return "`" + a[:8] + "…" + a[len(a)-4:] + "`" + t
}

func nPlayers() int {
	n := 0
	for a := range players {
		if !team[a] {
			n++
		}
	}
	return n
}

func stateName(st int) string {
	switch st {
	case 1:
		return "paid to seller"
	case 3:
		return "held"
	case 4:
		return "disputed"
	case 5:
		return "refunded"
	}
	return ""
}

// safe: 플레이어가 지은 아이템 이름을 코드 칸에 넣어 마크다운으로 안 풀리게 ("|" 는 list 가 이미 막음)
func safe(s string) string { return "`" + strings.ReplaceAll(s, "`", "'") + "`" }
