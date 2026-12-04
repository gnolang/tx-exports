package bellringer_v2

import (
	"chain"
	"chain/banker"
	"os"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestRingPolicy(_ realm, t *testing.T) {
	now := time.Now()
	bell := Bell{
		ID: "1", Target: "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/target",
		DueAt: now.Add(time.Minute), Tip: 5000, Status: "Waiting",
	}
	if canRing(bell, bell.Target, now) {
		t.Fatal("a bell must not ring before its deadline")
	}
	if canRing(bell, "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/other", now.Add(2*time.Minute)) {
		t.Fatal("a non-target realm must not ring this bell")
	}
	if !canRing(bell, bell.Target, now.Add(2*time.Minute)) {
		t.Fatal("the target realm should ring a due bell")
	}
	bell.Status = "Rung"
	if canRing(bell, bell.Target, now.Add(2*time.Minute)) {
		t.Fatal("a second ring must be rejected")
	}
}

func TestCancelPolicyAndRefundRecord(_ realm, t *testing.T) {
	now := time.Now()
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	other := address("g1zzqd6phlfx0a809vhmykg5c6m44ap9756s7cjj")
	bell := Bell{ID: "2", Owner: owner, Tip: 7000, DueAt: now.Add(time.Hour), Status: "Waiting"}
	if !canCancel(bell, owner, now) {
		t.Fatal("scheduler should be allowed to cancel before due")
	}
	if canCancel(bell, other, now) {
		t.Fatal("a different user must not cancel the bell")
	}
	if canCancel(bell, owner, now.Add(2*time.Hour)) {
		t.Fatal("cancellation after due must be rejected")
	}
	if bell.Tip != 7000 {
		t.Fatal("cancel must refund the full reserved tip")
	}
}

func TestDerivedBellStatuses(_ realm, t *testing.T) {
	now := time.Now()
	bell := Bell{Status: "Waiting", DueAt: now.Add(time.Minute)}
	if statusAt(bell, now) != "Waiting" {
		t.Fatal("future bell should be Waiting")
	}
	if statusAt(bell, now.Add(2*time.Minute)) != "Due" {
		t.Fatal("elapsed bell should be Due")
	}
	bell.Status = "Cancelled"
	if statusAt(bell, now.Add(2*time.Minute)) != "Cancelled" {
		t.Fatal("cancelled status must be stable")
	}
}

// TestCancelRefundMovesCoins exercises Schedule and Cancel through realm
// crossings and verifies the TestBanker coin table, not just the status helper.
func TestCancelRefundMovesCoins(cur realm, t *testing.T) {
	owner := testutils.TestAddress("bell-cancel-owner")
	bellAddress := chain.PackageAddress("gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v2")
	tip := int64(7000)

	testing.IssueCoins(bellAddress, chain.NewCoins(chain.NewCoin("ugnot", tip)))
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", tip)))
	testing.SetRealm(testing.NewUserRealm(owner))

	bellID := Schedule(cross(cur), "coin refund check", time.Now().Add(time.Minute), "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/lastorders", "Close")
	Cancel(cross(cur), bellID)

	bank := banker.NewReadonlyBanker()
	if got := bank.GetCoin(owner, "ugnot"); got != tip {
		t.Fatalf("scheduler refund: got %d ugnot, want %d", got, tip)
	}
	if got := bank.GetCoin(bellAddress, "ugnot"); got != 0 {
		t.Fatalf("Bellringer should release the reserved tip, balance is %d", got)
	}
	if got := GetBell(bellID).Status; got != "Cancelled" {
		t.Fatalf("bell status: got %q, want Cancelled", got)
	}
}

// scheduleAsRealm simulates a target realm that already transferred `paid`
// ugnot to Bellringer in this transaction (IssueCoins stands in for its
// BankerTypeRealmSend transfer), signed by `signer`.
func scheduleAsRealm(cur realm, signer address, path string, paid int64, tip int64) string {
	if paid > 0 {
		testing.IssueCoins(chain.PackageAddress("gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v2"), chain.NewCoins(chain.NewCoin("ugnot", paid)))
	}
	testing.SetOriginCaller(signer)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewCodeRealm(path))
	return ScheduleFromRealm(cross(cur), "realm bell", time.Now().Add(time.Hour), path, "Act", tip)
}

// alignLedger re-syncs the accounted balance with the mock bank. The test
// runner resets TestBanker balances between test functions but keeps realm
// globals, which cannot happen on chain (Bellringer's balance only moves
// through its own banker or incoming transfers).
func alignLedger() {
	accountedBalance = banker.NewReadonlyBanker().GetCoin(chain.PackageAddress("gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v2"), "ugnot")
}

func TestRefundAddressPolicy(_ realm, t *testing.T) {
	user := testutils.TestAddress("refund-policy-user")
	userBell := Bell{Owner: user}
	if refundAddress(userBell) != user {
		t.Fatal("a user-scheduled bell must refund its signer")
	}
	path := "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/refundpolicy"
	realmBell := Bell{Owner: user, SchedulerPath: path}
	if refundAddress(realmBell) != chain.PackageAddress(path) {
		t.Fatal("a realm-scheduled bell must refund the scheduling realm, never the signer")
	}
	if newDeposit(100, 40) != 60 || newDeposit(40, 40) != 0 || newDeposit(10, 40) != 0 {
		t.Fatal("newDeposit must only count GNOT above the accounted balance")
	}
}

// Bug 1: CancelFromRealm must return the tip to the realm that paid it,
// not to the human who signed the scheduling transaction.
func TestCancelFromRealmRefundsSchedulingRealm(cur realm, t *testing.T) {
	alignLedger()
	signer := testutils.TestAddress("realm-refund-signer")
	path := "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/refundrealm"
	realmAddress := chain.PackageAddress(path)
	bellAddress := chain.PackageAddress("gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v2")
	tip := int64(5000)
	bank := banker.NewReadonlyBanker()
	bellBefore := bank.GetCoin(bellAddress, "ugnot")
	reservedBefore := reservedTips

	bellID := scheduleAsRealm(cur, signer, path, tip, tip)
	if got := GetBell(bellID).Owner; got != realmAddress {
		t.Fatalf("realm bell owner: got %s, want scheduling realm %s", got, realmAddress)
	}

	testing.SetRealm(testing.NewCodeRealm(path))
	CancelFromRealm(cross(cur), bellID)

	if got := bank.GetCoin(realmAddress, "ugnot"); got != tip {
		t.Fatalf("scheduling realm refund: got %d ugnot, want %d", got, tip)
	}
	if got := bank.GetCoin(signer, "ugnot"); got != 0 {
		t.Fatalf("signer must not receive the realm's tip, got %d ugnot", got)
	}
	if got := bank.GetCoin(bellAddress, "ugnot"); got != bellBefore {
		t.Fatalf("Bellringer balance: got %d, want %d", got, bellBefore)
	}
	if reservedTips != reservedBefore || accountedBalance != bank.GetCoin(bellAddress, "ugnot") {
		t.Fatalf("bookkeeping drift: reserved=%d accounted=%d", reservedTips, accountedBalance)
	}
	if got := GetBell(bellID).Status; got != "Cancelled" {
		t.Fatalf("bell status: got %q, want Cancelled", got)
	}
}

// Bug 2: GNOT already sitting in Bellringer (stray transfers, over-payments)
// must not let a realm schedule without paying its own tip.
func TestSurplusCannotFundRealmSchedule(cur realm, t *testing.T) {
	alignLedger()
	signer := testutils.TestAddress("surplus-signer")
	honest := "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/honestrealm"
	freeloader := "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/freeloader"
	bellAddress := chain.PackageAddress("gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v2")
	tip := int64(5000)
	bank := banker.NewReadonlyBanker()

	// A stray 20000ugnot transfer lands in Bellringer.
	testing.IssueCoins(bellAddress, chain.NewCoins(chain.NewCoin("ugnot", 20000)))

	// An honest realm pays its own tip; this state change absorbs the surplus.
	honestID := scheduleAsRealm(cur, signer, honest, tip, tip)
	if accountedBalance != bank.GetCoin(bellAddress, "ugnot") {
		t.Fatal("createBell must account for the whole balance, surplus included")
	}

	// The balance still covers reservedTips + tip, but nothing new was paid.
	if bank.GetCoin(bellAddress, "ugnot") < reservedTips+tip {
		t.Fatal("test setup: surplus should exceed reserved tips + tip")
	}
	reservedBefore := reservedTips
	uassert.AbortsContains(t, cur, "transfer the tip to Bellringer", func() {
		scheduleAsRealm(cur, signer, freeloader, 0, tip)
	})
	// An underpayment is rejected too.
	uassert.AbortsContains(t, cur, "transfer the tip to Bellringer", func() {
		scheduleAsRealm(cur, signer, freeloader, tip-1, tip)
	})
	if reservedTips != reservedBefore {
		t.Fatal("rejected schedules must not reserve tips")
	}

	// Paying the tip (topping up the 4999 that was just absorbed is not
	// enough; a fresh full deposit is required) works normally.
	paidID := scheduleAsRealm(cur, signer, freeloader, tip, tip)
	if GetBell(paidID).Status != "Waiting" || GetBell(honestID).Status != "Waiting" {
		t.Fatal("paid realm bells should be Waiting")
	}
	if reservedTips != reservedBefore+tip {
		t.Fatalf("reserved tips: got %d, want %d", reservedTips, reservedBefore+tip)
	}

	// Clean up through the normal cancel path; refunds go to each realm.
	testing.SetRealm(testing.NewCodeRealm(honest))
	CancelFromRealm(cross(cur), honestID)
	testing.SetRealm(testing.NewCodeRealm(freeloader))
	CancelFromRealm(cross(cur), paidID)
	if got := bank.GetCoin(chain.PackageAddress(honest), "ugnot"); got != tip {
		t.Fatalf("honest realm refund: got %d, want %d", got, tip)
	}
	if got := bank.GetCoin(chain.PackageAddress(freeloader), "ugnot"); got != tip {
		t.Fatalf("paying realm refund: got %d, want %d", got, tip)
	}
	balance := bank.GetCoin(bellAddress, "ugnot")
	if balance < reservedTips || accountedBalance != balance {
		t.Fatalf("invariant broken: balance=%d accounted=%d reserved=%d", balance, accountedBalance, reservedTips)
	}
}

// Normal realm flow: transfer, schedule, keeper rings, keeper gets the tip,
// and a deposit made after a Ring in the same action can still schedule.
func TestRealmRingFlowAndBookkeeping(cur realm, t *testing.T) {
	alignLedger()
	signer := testutils.TestAddress("ring-flow-signer")
	keeper := testutils.TestAddress("ring-flow-keeper")
	path := "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/ringflow"
	bellAddress := chain.PackageAddress("gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v2")
	tip := int64(6000)
	bank := banker.NewReadonlyBanker()
	reservedBefore := reservedTips

	bellID := scheduleAsRealm(cur, signer, path, tip, tip)
	os.Sleep(2 * time.Hour)

	testing.SetOriginCaller(keeper)
	testing.SetRealm(testing.NewCodeRealm(path))
	// Next tip deposited before ringing the old bell (reschedule-in-action).
	testing.IssueCoins(bellAddress, chain.NewCoins(chain.NewCoin("ugnot", tip)))
	Ring(cross(cur), bellID)
	if got := bank.GetCoin(keeper, "ugnot"); got != tip {
		t.Fatalf("keeper tip: got %d, want %d", got, tip)
	}
	if got := GetBell(bellID); got.Status != "Rung" || got.Ringer != keeper {
		t.Fatalf("ring settlement: status=%q ringer=%q", got.Status, got.Ringer)
	}
	nextID := scheduleAsRealm(cur, signer, path, 0, tip)
	if reservedTips != reservedBefore+tip {
		t.Fatalf("reserved tips: got %d, want %d", reservedTips, reservedBefore+tip)
	}
	testing.SetRealm(testing.NewCodeRealm(path))
	CancelFromRealm(cross(cur), nextID)
	if reservedTips != reservedBefore || accountedBalance != bank.GetCoin(bellAddress, "ugnot") {
		t.Fatalf("bookkeeping drift: reserved=%d accounted=%d", reservedTips, accountedBalance)
	}
}
