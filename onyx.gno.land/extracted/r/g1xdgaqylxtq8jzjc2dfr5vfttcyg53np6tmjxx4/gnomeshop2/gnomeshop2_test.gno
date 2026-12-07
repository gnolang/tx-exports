package gnomeshop2

import (
	"strconv"
	"testing"
)

const (
	alice = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	bob   = "g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec"
	carol = "g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj"
)

func reset() {
	deposit = map[string]int64{}
	locked = map[string]int64{}
	totalDep, totalLocked, reserveFree, revenue = 0, 0, 0, 0
	lastDay = map[string]string{}
	owned = map[string]bool{}
	revives = map[string]int{}
	claimUsed = map[string]string{}
	minted = map[string]int{}
	hasLimited = map[string]bool{}
	verifier = ""
	saves = map[string]string{}
	savedAt = map[string]int64{}
}

// 장부 불변식: 들어온 돈 = 입금합계 + 배정보상 + 미배정준비금 + 매출
func books(t *testing.T, in int64) {
	if totalDep+totalLocked+reserveFree+revenue != in {
		t.Fatalf("books broken: dep=%d locked=%d free=%d rev=%d in=%d", totalDep, totalLocked, reserveFree, revenue, in)
	}
}

func TestAttendOncePerUTCDayFromReserve(t *testing.T) {
	reset()
	if err := attend(alice, "2026-11-27"); err != ErrReserve || locked[alice] != 0 {
		t.Fatalf("empty reserve must not credit: %v", err)
	}
	must(addReserve(100_000))
	if err := attend(alice, "2026-11-27"); err != nil || locked[alice] != AttendReward {
		t.Fatalf("first attend: %v", err)
	}
	if err := attend(alice, "2026-11-27"); err != ErrAttended || locked[alice] != AttendReward {
		t.Fatalf("same UTC day must be blocked: %v", err)
	}
	if deposit[alice] != 0 {
		t.Fatalf("attendance must never become withdrawable")
	}
	books(t, 100_000)
}

func TestSpendLockedFirstAndNeverUnlock(t *testing.T) {
	reset()
	must(addReserve(G))
	must(grantLocked(alice, 300_000))
	must(addDeposit(alice, 500_000))
	if fl, fd, ok := quote(alice, VaultPrice); fl != 300_000 || fd != 700_000 || ok {
		t.Fatalf("quote: %d %d %v", fl, fd, ok)
	}
	if err := buy(alice, VaultHull); err != ErrInsufficient || locked[alice] != 300_000 || deposit[alice] != 500_000 || Owns(alice, VaultHull) {
		t.Fatalf("failed buy must change nothing: %v", err)
	}
	must(addDeposit(alice, 700_000))
	if err := buy(alice, VaultHull); err != nil || locked[alice] != 0 || deposit[alice] != 500_000 || !Owns(alice, VaultHull) {
		t.Fatalf("buy: %v locked=%d dep=%d", err, locked[alice], deposit[alice])
	}
	if err := buy(alice, VaultHull); err != ErrOwned || deposit[alice] != 500_000 {
		t.Fatalf("rebuy must not charge: %v", err)
	}
	if err := takeWithdraw(alice, 500_001); err != ErrAmount {
		t.Fatalf("cannot withdraw more than deposit")
	}
	books(t, G+1_200_000)
}

func TestLockedRewardCannotBeWithdrawn(t *testing.T) {
	reset()
	must(addReserve(G))
	must(grantLocked(bob, 400_000))
	if err := takeWithdraw(bob, 1); err != ErrAmount || locked[bob] != 400_000 {
		t.Fatalf("locked reward must not be withdrawable: %v", err)
	}
	must(addDeposit(bob, 100_000))
	if err := takeWithdraw(bob, 100_000); err != nil || deposit[bob] != 0 || locked[bob] != 400_000 {
		t.Fatalf("withdraw deposit only: %v", err)
	}
	books(t, G)
}

func TestReviveTwicePerRun(t *testing.T) {
	reset()
	must(addDeposit(alice, 10*RevivePrice))
	run := "run-abc12345"
	for i, want := range []int{1, 0} {
		if left, err := useRevive(alice, run); err != nil || left != want {
			t.Fatalf("use %d: left=%d err=%v", i+1, left, err)
		}
	}
	before := deposit[alice]
	if _, err := useRevive(alice, run); err != ErrReviveLimit || deposit[alice] != before {
		t.Fatalf("3rd must fail without charge: %v", err)
	}
	if _, err := useRevive(bob, run); err != ErrInsufficient || RevivesUsed(bob, run) != 0 {
		t.Fatalf("insufficient must not count: %v", err)
	}
	if _, err := useRevive(alice, "BAD ID"); err != ErrRunID {
		t.Fatalf("run id: %v", err)
	}
}

func TestChickenVoucherTenOnly(t *testing.T) {
	reset()
	for i := 0; i < ChickenSupply-1; i++ {
		must(claimLimited("g1player"+strconv.Itoa(i), ChickenDemo))
	}
	if err := claimLimited(alice, ChickenDemo); err != nil {
		t.Fatalf("10th: %v", err)
	}
	if err := claimLimited(bob, ChickenDemo); err != ErrSoldOut || LimitedLeft(ChickenDemo) != 0 || HasLimited(bob, ChickenDemo) {
		t.Fatalf("11th must fail: %v", err)
	}
	if err := claimLimited(alice, ChickenDemo); err != ErrHasItem {
		t.Fatalf("one per account: %v", err)
	}
}

func TestVerifiedGrantOnceAndOnlyVerifier(t *testing.T) {
	reset()
	must(addReserve(G))
	if err := verifiedGrant(alice, alice, 1000, "c1"); err != ErrNotVerifier {
		t.Fatalf("disabled verifier: %v", err)
	}
	verifier = carol
	if err := verifiedGrant(alice, alice, 1000, "c1"); err != ErrNotVerifier {
		t.Fatalf("non-verifier: %v", err)
	}
	must(verifiedGrant(carol, alice, 1000, "c1"))
	if err := verifiedGrant(carol, bob, 1000, "c1"); err != ErrClaimUsed || locked[bob] != 0 {
		t.Fatalf("claim id reuse by another wallet: %v", err)
	}
	if deposit[alice] != 0 || locked[alice] != 1000 {
		t.Fatalf("verified reward must stay locked")
	}
}

// 입금 5 G + 검증된 파밍 2 G → 사용 가능 7 G, 출금 가능 5 G.
// 3 G 결제(파밍액부터) → 사용 가능 4 G, 출금 가능 4 G. 실패하면 어느 잔액도 바뀌지 않음.
// (상점의 Buy·UseRevive가 공통으로 쓰는 결제 규칙 pay()를 3 G 금액으로 직접 검사)
func TestSpendableAndWithdrawableAfter3GPurchase(t *testing.T) {
	reset()
	must(addReserve(10 * G))
	must(addDeposit(alice, 5*G))
	must(grantLocked(alice, 2*G))
	spendable := func() int64 { return DepositOf(alice) + LockedOf(alice) }
	withdrawable := func() int64 { return DepositOf(alice) }
	same := func(step string) {
		if spendable() != 7*G || withdrawable() != 5*G || LockedOf(alice) != 2*G {
			t.Fatalf("%s: balances must not change (spendable=%d withdrawable=%d locked=%d)", step, spendable(), withdrawable(), LockedOf(alice))
		}
	}
	same("start")
	if err := takeWithdraw(alice, 5*G+1); err != ErrAmount {
		t.Fatalf("withdraw above 5 G must fail: %v", err)
	}
	same("withdraw over limit")
	if err := pay(alice, 8*G); err != ErrInsufficient {
		t.Fatalf("8 G payment must fail: %v", err)
	}
	same("insufficient payment")
	if err := buy(alice, "no_such_item"); err != ErrUnknownItem {
		t.Fatalf("unknown item must fail: %v", err)
	}
	same("unknown item")
	if fl, fd, ok := quote(alice, 3*G); fl != 2*G || fd != 1*G || !ok {
		t.Fatalf("quote 3 G: fromLocked=%d fromDeposit=%d ok=%v", fl, fd, ok)
	}
	same("quote only")
	if err := pay(alice, 3*G); err != nil {
		t.Fatalf("3 G payment: %v", err)
	}
	if spendable() != 4*G || withdrawable() != 4*G || LockedOf(alice) != 0 {
		t.Fatalf("after 3 G: spendable=%d withdrawable=%d locked=%d", spendable(), withdrawable(), LockedOf(alice))
	}
	books(t, 15*G)
}

// v1.8.0 공식 counter_test.gno 형식: 테스트 함수가 cur realm을 받고 cross(cur)로 호출.
func TestAttendCrossingCreditsSigner(cur realm, t *testing.T) {
	reset()
	must(addReserve(G))
	testing.SetRealm(testing.NewUserRealm(address(alice)))
	Attend(cross(cur))
	if LockedOf(alice) != AttendReward || LockedOf(bob) != 0 || DepositOf(alice) != 0 || !AttendedToday(alice) {
		t.Fatalf("attendance must be credited as locked reward to the signer only")
	}
}

func TestSaveOwnAddressAndSize(t *testing.T) {
	reset()
	if err := storeSave(alice, "", 1); err != ErrSaveSize {
		t.Fatalf("empty save must fail: %v", err)
	}
	big := make([]byte, MaxSave+1)
	for i := range big {
		big[i] = 'a'
	}
	if err := storeSave(alice, string(big), 1); err != ErrSaveSize {
		t.Fatalf("oversized save must fail: %v", err)
	}
	must(storeSave(alice, "v1", 10))
	must(storeSave(bob, "bob", 11))
	must(storeSave(alice, "v2", 12))
	if SaveOf(alice) != "v2" || SavedAt(alice) != 12 || SaveOf(bob) != "bob" || SaveOf(carol) != "" {
		t.Fatalf("save map wrong: a=%q b=%q c=%q", SaveOf(alice), SaveOf(bob), SaveOf(carol))
	}
}
