// Package gnomeshop3: Rift Runner 계정 상점 (gnomeshop2 와 같은 규칙, 네트워크 중립 문구판).
//
// 게임 안의 "G"는 테스트 GNOT를 표시하는 단위입니다. 1 G = 1,000,000 ugnot.
// 잔액은 두 칸으로 나뉩니다.
//   - 입금액(deposit): 사용자가 보낸 테스트 GNOT. 사용·출금 가능.
//   - 검증된 파밍 보상(locked): 보상 준비금에서 배정된 몫. 사용 가능 · 출금 잠금.
// 사용자 입금 합계와 보상 준비금은 별도 장부로 관리합니다. 환불·되팔기 함수는 이번 버전에 없습니다.
// 잠긴 보상이 출금 가능액으로 바뀌는 경로는 없습니다(실패한 호출은 트랜잭션 전체가 취소됨).
// 잠긴 보상은 상점에서만 쓰이고 출금되지 않습니다. 입금한 GNOT만 출금할 수 있습니다.
package gnomeshop3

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
	G             int64 = 1_000_000 // 1 G = 1,000,000 ugnot (테스트 GNOT)
	VaultHull           = "prism_vault"
	VaultPrice    int64 = 1 * G       // 프리즘 금고선 1.000 G
	RevivePrice   int64 = 200_000     // 긴급 재출격 0.200 G
	MaxRevivesRun       = 2           // 출격당 최대 2회
	AttendReward  int64 = 50_000      // 출석 보상 0.050 G (잠금, 준비금에서 배정)
	ChickenDemo         = "chicken_demo"
	ChickenSupply       = 10 // 치킨 교환권 [데모] 전체 10장
	MaxSave             = 24000 // 지갑 저장 1건 최대 글자 수
)

var (
	ErrAttended     = errors.New("already attended today (UTC)")
	ErrReserve      = errors.New("reward reserve is empty")
	ErrUnknownItem  = errors.New("unknown item")
	ErrOwned        = errors.New("already owned")
	ErrInsufficient = errors.New("insufficient balance")
	ErrAmount       = errors.New("invalid amount")
	ErrRunID        = errors.New("invalid run id")
	ErrReviveLimit  = errors.New("revive limit reached for this run")
	ErrSoldOut      = errors.New("sold out")
	ErrHasItem      = errors.New("already claimed by this account")
	ErrNotVerifier  = errors.New("caller is not the verifier")
	ErrClaimUsed    = errors.New("claim id already used")
	ErrSaveSize     = errors.New("save data is empty or too large")
)

// 배포 전에 새 지갑 주소로 바꾸세요. 비어 있으면 검증자 지급 기능은 꺼져 있습니다.
var verifier = ""

var (
	deposit     = map[string]int64{}  // 주소 → 입금액 (출금 가능)
	locked      = map[string]int64{}  // 주소 → 검증된 파밍 보상 (출금 잠금)
	totalDep    int64                 // 사용자 입금 합계
	totalLocked int64                 // 배정된 보상 합계
	reserveFree int64                 // 아직 배정되지 않은 보상 준비금
	revenue     int64                 // 상점 매출(구매로 소비된 금액)
	lastDay     = map[string]string{} // 주소 → 마지막 출석 UTC 날짜
	owned       = map[string]bool{}   // 주소|상품
	revives     = map[string]int{}    // 주소|출격ID → 사용 횟수
	claimUsed   = map[string]string{} // 검증 청구 ID → 받은 주소 (재사용 금지)
	minted      = map[string]int{}    // 한정 상품 → 발행 수
	hasLimited  = map[string]bool{}   // 주소|한정 상품
	limitSupply = map[string]int{ChickenDemo: ChickenSupply}
	saves       = map[string]string{} // 주소 → 게임 세이브 (본인만 덮어쓰기)
	savedAt     = map[string]int64{}  // 주소 → 저장 시각 (유닉스 초)
)

func today() string { return time.Now().UTC().Format("2006-01-02") }

// ---------- 내부 규칙 (테스트가 직접 검사) ----------

func addDeposit(addr string, ugnot int64) error {
	if ugnot <= 0 {
		return ErrAmount
	}
	deposit[addr] += ugnot
	totalDep += ugnot
	return nil
}

func takeWithdraw(addr string, ugnot int64) error {
	if ugnot <= 0 || ugnot > deposit[addr] {
		return ErrAmount
	}
	deposit[addr] -= ugnot
	totalDep -= ugnot
	return nil
}

func addReserve(ugnot int64) error {
	if ugnot <= 0 {
		return ErrAmount
	}
	reserveFree += ugnot
	return nil
}

func grantLocked(addr string, ugnot int64) error {
	if ugnot <= 0 {
		return ErrAmount
	}
	if reserveFree < ugnot {
		return ErrReserve
	}
	reserveFree -= ugnot
	locked[addr] += ugnot
	totalLocked += ugnot
	return nil
}

func attend(addr, day string) error {
	if lastDay[addr] == day {
		return ErrAttended
	}
	if err := grantLocked(addr, AttendReward); err != nil {
		return err
	}
	lastDay[addr] = day
	return nil
}

// quote: 잠긴 보상을 먼저 쓰고, 모자라는 만큼 입금액에서 차감.
func quote(addr string, price int64) (fromLocked, fromDeposit int64, ok bool) {
	fromLocked = locked[addr]
	if fromLocked > price {
		fromLocked = price
	}
	fromDeposit = price - fromLocked
	return fromLocked, fromDeposit, deposit[addr] >= fromDeposit
}

func pay(addr string, price int64) error {
	fl, fd, ok := quote(addr, price)
	if !ok {
		return ErrInsufficient
	}
	locked[addr] -= fl
	totalLocked -= fl
	deposit[addr] -= fd
	totalDep -= fd
	revenue += price
	return nil
}

func priceOf(item string) (int64, error) {
	if item == VaultHull {
		return VaultPrice, nil
	}
	return 0, ErrUnknownItem
}

func buy(addr, item string) error {
	p, err := priceOf(item)
	if err != nil {
		return err
	}
	k := addr + "|" + item
	if owned[k] {
		return ErrOwned
	}
	if err := pay(addr, p); err != nil {
		return err
	}
	owned[k] = true
	return nil
}

func validRunID(id string) bool {
	if len(id) < 8 || len(id) > 40 {
		return false
	}
	for _, c := range id {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}

func useRevive(addr, runID string) (int, error) {
	if !validRunID(runID) {
		return 0, ErrRunID
	}
	k := addr + "|" + runID
	if revives[k] >= MaxRevivesRun {
		return 0, ErrReviveLimit
	}
	if err := pay(addr, RevivePrice); err != nil {
		return MaxRevivesRun - revives[k], err
	}
	revives[k]++
	return MaxRevivesRun - revives[k], nil
}

func claimLimited(addr, item string) error {
	sup, ok := limitSupply[item]
	if !ok {
		return ErrUnknownItem
	}
	k := addr + "|" + item
	if hasLimited[k] {
		return ErrHasItem
	}
	if minted[item] >= sup {
		return ErrSoldOut
	}
	minted[item]++
	hasLimited[k] = true
	return nil
}

func verifiedGrant(caller, to string, ugnot int64, claimID string) error {
	if verifier == "" || caller != verifier {
		return ErrNotVerifier
	}
	if claimID == "" || claimUsed[claimID] != "" {
		return ErrClaimUsed
	}
	if err := grantLocked(to, ugnot); err != nil {
		return err
	}
	claimUsed[claimID] = to
	return nil
}

// storeSave: 세이브는 호출한 본인 주소에만 저장 (다른 사람 기록은 못 바꿈).
func storeSave(addr, blob string, now int64) error {
	if len(blob) == 0 || len(blob) > MaxSave {
		return ErrSaveSize
	}
	saves[addr] = blob
	savedAt[addr] = now
	return nil
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// caller: 폰 대리 열쇠면 주인 주소로 해석 (link.gno)
func caller(cur realm) string { return resolve(direct(cur)) }

func sentUgnot() int64 { return unsafe.OriginSend().AmountOf("ugnot") }

// ---------- 서명이 필요한 호출 ----------

// Deposit: 함께 보낸 테스트 GNOT를 입금액(출금 가능)으로 기록.
func Deposit(cur realm) {
	runtime.AssertOriginCall()
	must(addDeposit(caller(cur), sentUgnot()))
}

// Withdraw: 입금액 안에서만 출금. 잠긴 보상은 출금 불가.
func Withdraw(cur realm, ugnot int64) {
	runtime.AssertOriginCall()
	who := direct(cur)
	if isPhone(who) {
		panic(ErrPhoneOnly.Error())
	}
	must(takeWithdraw(who, ugnot))
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), address(who), chain.Coins{{"ugnot", ugnot}})
}

// FundReserve: 보상 준비금 충전 (사용자 입금과 별도 장부).
func FundReserve(cur realm) {
	runtime.AssertOriginCall()
	must(addReserve(sentUgnot()))
}

// Attend: UTC 하루 한 번, 준비금에서 0.050 G를 잠금 보상으로 배정.
func Attend(cur realm) {
	runtime.AssertOriginCall()
	must(attend(caller(cur), today()))
}

// Buy: G 단일 가격. 잠긴 보상 → 입금액 순서로 차감, 소유권과 함께 기록.
func Buy(cur realm, item string) {
	runtime.AssertOriginCall()
	must(buy(caller(cur), item))
}

// UseRevive: 출격 ID당 최대 2회, 회당 0.200 G.
func UseRevive(cur realm, runID string) int {
	runtime.AssertOriginCall()
	left, err := useRevive(caller(cur), runID)
	must(err)
	return left
}

// ClaimLimitedDemo: 한정 [데모] 상품 수령. 전체 수량·계정당 1개는 realm이 판정.
func ClaimLimitedDemo(cur realm, item string) {
	runtime.AssertOriginCall()
	must(claimLimited(caller(cur), item))
}

// GrantVerified: 검증 서비스(verifier)만 호출. 청구 ID는 한 번만, 지정한 주소에만.
func GrantVerified(cur realm, to string, ugnot int64, claimID string) {
	must(verifiedGrant(direct(cur), to, ugnot, claimID))
}

// Save: 게임 세이브를 내 주소에 저장 (송금 없음, 수수료만).
func Save(cur realm, blob string) {
	runtime.AssertOriginCall()
	must(storeSave(caller(cur), blob, time.Now().Unix()))
}

// ---------- 읽기 전용 (vm/qeval) ----------

func SaveOf(addr string) string { return saves[addr] }
func SavedAt(addr string) int64 { return savedAt[addr] }

func DepositOf(addr string) int64          { return deposit[addr] }
func LockedOf(addr string) int64           { return locked[addr] }
func Owns(addr, item string) bool          { return owned[addr+"|"+item] }
func AttendedToday(addr string) bool       { return lastDay[addr] == today() }
func RevivesUsed(addr, runID string) int   { return revives[addr+"|"+runID] }
func LimitedLeft(item string) int          { return limitSupply[item] - minted[item] }
func HasLimited(addr, item string) bool    { return hasLimited[addr+"|"+item] }
func ReserveFree() int64                   { return reserveFree }

// Quote: 결제 전 차감 내역 "가격 잠금보상차감 입금액차감 가능여부" (ugnot).
func Quote(addr, item string) string {
	p := RevivePrice
	if item != "revive" {
		var err error
		if p, err = priceOf(item); err != nil {
			return "unknown"
		}
	}
	fl, fd, ok := quote(addr, p)
	return strconv.FormatInt(p, 10) + " " + strconv.FormatInt(fl, 10) + " " + strconv.FormatInt(fd, 10) + " " + strconv.FormatBool(ok)
}

// Books: 장부 확인 "입금합계 배정보상 미배정준비금 매출" (ugnot).
func Books() string {
	return strconv.FormatInt(totalDep, 10) + " " + strconv.FormatInt(totalLocked, 10) + " " + strconv.FormatInt(reserveFree, 10) + " " + strconv.FormatInt(revenue, 10)
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Rift Runner · account shop\n\n")
	b.WriteString("Prices are in GNOT of the network this realm runs on. 1 G = 1,000,000 ugnot. Locked rewards can only be spent here and never withdrawn; only GNOT you deposited can be withdrawn.\n\n")
	b.WriteString("- Prism Vault hull: 1.000 G · Emergency revive: 0.200 G (max 2 per run)\n")
	b.WriteString("- Deposits are spendable and withdrawable. Verified farming rewards are spendable, withdrawal locked.\n")
	b.WriteString("- Wallet save: each address can store its own game save (Save / SaveOf).\n")
	b.WriteString("- Chicken voucher [demo]: " + strconv.Itoa(LimitedLeft(ChickenDemo)) + "/" + strconv.Itoa(ChickenSupply) + " left. No real exchange.\n")
	return b.String()
}
