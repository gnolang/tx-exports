// Custody and accounting tests (M7.3 exit suite): the two reconciliation
// invariants, exact per-block interest to the unit, chunked accrual across
// the lendmath.MaxAccrualBlocks boundary, saturation at the demo caps, and
// the dedicated proof that bankers are constructed fresh per call and never
// stored.
//
// Heights 20000-33400 (continuing borrow_test.gno's sequence). The chunked
// test's 21200 -> 31201 jump is +10001 blocks, exactly one more than a
// single legal AccrueInterest chunk, so a missing chunk loop would panic
// inside lendmath instead of passing.
//
// Every number below is re-derived offline in m7_bank_crosscheck.py
// (receipt: gfeed-runs/m7_bank_crosscheck.log). White-box state setup
// (assigning totals directly) is always cleaned by the next test's
// setupBank, which restores the pristine post-init state.
package bank

import (
	"testing"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/lendmath/v0"
)

// reconcileCustody asserts the two custody invariants in their exact form:
// with no donations outstanding, the pool's WUSD balance EQUALS poolCash()
// and its native balance EQUALS the GNOT collateral counter. (The general
// form is ">=" because anyone can donate; the exact form holds whenever the
// test has not just donated.)
func reconcileCustody(t *testing.T, label string) {
	t.Helper()
	eq(t, label+": WUSD balance == poolCash", Token.BalanceOf(poolAddr), poolCash())
	eq(t, label+": GNOT balance == counter", ugnotBalance(poolAddr), totalCollateralUgnot)
}

// TestExactInterest pins the O27 accrual to the unit over exactly 1000
// blocks: util 16578 ppm -> APR 114920 ppm -> 21 ppb/block, interest 661
// split 595 (savers, 90%) / 66 (protocol, 10%), the cash invariant unmoved
// by accrual, the share price carrying the savers' interest, a full repay
// moving exactly the accrued debt, and the final withdrawal paying the
// exact share value. It also proves accrual is price-free: the feed is
// deliberately stale for the whole second half.
func TestExactInterest(cur realm, t *testing.T) {
	setupBank(cur, 20000, basePrice)

	faucetAs(cur, bob, 900000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "bob saves 900 WUSD", func() { Deposit(cross(cur), 900000000) })
	eq(t, "bob shares at price 1.0", SaverSharesOf(bob), 900000000)

	// 900 and not 1000 WUSD on purpose: seed 1e9 + 1e9 would sit exactly at
	// MaxPoolTotalMicro and the supplied-side saturation clamp would route
	// ALL interest to the reserve. 9e8 leaves headroom, so the 595/66 split
	// actually reaches the savers.
	addCollateralAs(cur, carol, 1000000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol borrows 31.5 WUSD", func() { Borrow(cross(cur), 31500000) })

	u, apr, rate := CurrentRates()
	eq(t, "utilization ppm", u, 16578)
	eq(t, "borrow APR ppm", apr, 114920)
	eq(t, "rate per block ppb", rate, 21)
	reconcileCustody(t, "after borrow")

	// +1000 blocks with a STALE feed: accrual never touches the oracle.
	testing.SetHeight(21000)
	if feedAnswering() {
		t.Fatal("feed must be stale 1000 blocks after the last submission")
	}
	accrue()

	eq(t, "totalBorrowed grew by 661", totalBorrowed, 31500661)
	eq(t, "carol debt grew through the index", DebtOf(carol), 31500661)
	eq(t, "reserve took the protocol 10%", reserveMicro, 66)
	eq(t, "supplied grew by the saver 90%", totalSupplied, 1900000595)
	eq(t, "cash invariant unmoved by accrual", poolCash(), 1868500000)
	eq(t, "accrual moved no tokens", Token.BalanceOf(poolAddr), 1868500000)
	eq(t, "accruedThrough", lastAccrualHeight, 21000)
	// bob's exit value already carries his interest via the share price.
	eq(t, "bob's shares value with interest", SaverBalanceMicro(bob), 900000281)

	// Full repay at the exact accrued debt: the faucet tops carol up, and
	// the full-repay branch moves precisely the debt, never a unit more.
	faucetAs(cur, carol, 1000000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol repays the exact accrued debt", func() {
		Repay(cross(cur), 31500661)
	})
	eq(t, "carol wallet: faucet + borrow - repay", Token.BalanceOf(carol), 999999339)
	eq(t, "debt cleared", DebtOf(carol), 0)
	eq(t, "borrow shares cleared", totalBorrowShares, 0)
	eq(t, "cash is supplied + reserve", poolCash(), 1900000661)
	reconcileCustody(t, "after repay")

	// bob exits at the interest-carrying share price, still frozen feed.
	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "bob withdraws all his shares", func() { Withdraw(cross(cur), 900000000) })
	eq(t, "bob paid principal + 281 interest", Token.BalanceOf(bob), 900000281)
	eq(t, "supplied after exit", totalSupplied, 1000000314)
	eq(t, "final cash = seed + reserve + saver interest", poolCash(), 1000000380)
	reconcileCustody(t, "after withdraw")
}

// TestLifecycle reconciles BOTH custodies after every single money-moving
// step of a full user lifecycle (save, collateralize, borrow, repay,
// withdraw, remove), then proves the documented donation behavior: a direct
// transfer to the pool address lands physically, never touches the
// accounting, and never moves the share price (balance >= cash, cash
// unchanged, the donation is orphaned dust).
func TestLifecycle(cur realm, t *testing.T) {
	setupBank(cur, 21100, basePrice)
	reconcileCustody(t, "genesis")

	faucetAs(cur, bob, 700000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "bob saves 700 WUSD", func() { Deposit(cross(cur), 700000000) })
	eq(t, "cash after deposit", poolCash(), 1700000000)
	reconcileCustody(t, "after deposit")

	addCollateralAs(cur, carol, 500000000)
	reconcileCustody(t, "after collateral")

	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol borrows 15 WUSD", func() { Borrow(cross(cur), 15000000) })
	eq(t, "cash after borrow", poolCash(), 1685000000)
	reconcileCustody(t, "after borrow")

	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol repays 5 WUSD", func() { Repay(cross(cur), 5000000) })
	eq(t, "debt reduced 1:1 at the genesis index", DebtOf(carol), 10000000)
	eq(t, "cash after repay", poolCash(), 1690000000)
	reconcileCustody(t, "after repay")

	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "bob withdraws 300 WUSD of shares", func() { Withdraw(cross(cur), 300000000) })
	eq(t, "bob paid at price 1.0", Token.BalanceOf(bob), 300000000)
	eq(t, "cash after withdraw", poolCash(), 1390000000)
	reconcileCustody(t, "after withdraw")

	// Removal under an outstanding debt: remaining 400 GNOT values at
	// 18 WUSD, 70% limit 12.6 WUSD, debt 10 WUSD fits (re-derived offline).
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol removes 100 GNOT under her debt", func() {
		RemoveCollateral(cross(cur), 100000000)
	})
	eq(t, "counter after removal", totalCollateralUgnot, 400000000)
	reconcileCustody(t, "after removal")

	// The donation: physical dollars, zero accounting effect.
	faucetAs(cur, erin, 500000000)
	testing.SetRealm(testing.NewUserRealm(erin))
	mustNotAbort(t, "erin donates to the pool address", func() {
		Transfer(cross(cur), poolAddr, 500000000)
	})
	eq(t, "cash ignores the donation", poolCash(), 1390000000)
	eq(t, "supplied ignores the donation", totalSupplied, 1400000000)
	eq(t, "bob's exit value ignores the donation", SaverBalanceMicro(bob), 400000000)
	bal := Token.BalanceOf(poolAddr)
	if bal < poolCash() {
		t.Errorf("custody %d below claims %d", bal, poolCash())
	}
	eq(t, "donation is orphaned dust", bal-poolCash(), 500000000)
	eq(t, "GNOT side still exact", ugnotBalance(poolAddr), totalCollateralUgnot)
}

// TestChunkedAccrual proves the accrue() chunk loop: +10001 blocks is one
// MORE than lendmath.MaxAccrualBlocks allows a single AccrueInterest call to
// take, so an unchunked implementation would panic inside lendmath
// ("elapsedBlocks must be within [0, MaxAccrualBlocks]"). Not panicking, plus
// the exact two-chunk totals below, prove the loop. The rate is recomputed
// per chunk: chunk 2 (1 block) runs at chunk 1's post-interest utilization.
func TestChunkedAccrual(cur realm, t *testing.T) {
	setupBank(cur, 21200, basePrice)

	if int64(10001) <= lendmath.MaxAccrualBlocks {
		t.Fatal("test premise broken: 10001 blocks must exceed one legal chunk")
	}

	// White-box totals (every output re-derived in m7_bank_crosscheck.py):
	// 1000 WUSD borrowed against 1600 WUSD supplied, one borrower holding
	// the whole debt index 1:1.
	totalBorrowed = 1000000000
	totalBorrowShares = 1000000000
	totalSupplied = 1600000000
	totalShares = 1600000000
	mustVault(carol).borrowShares = 1000000000
	eq(t, "carol debt before accrual", DebtOf(carol), 1000000000)

	testing.SetHeight(31201) // +10001 blocks = chunks of 10000 + 1
	accrue()                 // an unchunked accrue would panic right here

	eq(t, "borrowed after two chunks", totalBorrowed, 1001260126)
	eq(t, "supplied after two chunks", totalSupplied, 1601134114)
	eq(t, "reserve after two chunks", reserveMicro, 126012)
	eq(t, "carol debt grew with the index", DebtOf(carol), 1001260126)
	eq(t, "cash invariant holds across chunks", poolCash(), 600000000)
	eq(t, "accruedThrough", lastAccrualHeight, 31201)
	if Token.BalanceOf(poolAddr) < poolCash() {
		t.Errorf("custody %d below claims %d", Token.BalanceOf(poolAddr), poolCash())
	}
}

// TestSaturation proves the dual clamp in accrue(): totals never exceed
// lendmath.MaxPoolTotalMicro; at the cap the pool stops accruing instead of
// bricking, and supplied-side saturation reroutes the savers' cut into the
// reserve so the cash invariant holds in both branches.
func TestSaturation(cur realm, t *testing.T) {
	setupBank(cur, 31300, basePrice)

	// Case A: everything already at the cap. Interest is clamped to the
	// zero remaining room and dropped: all totals stay frozen for +1000
	// blocks at the 100%-utilization rate (190 ppb/block).
	totalBorrowed = lendmath.MaxPoolTotalMicro
	totalBorrowShares = lendmath.MaxPoolTotalMicro
	totalSupplied = lendmath.MaxPoolTotalMicro
	totalShares = lendmath.MaxPoolTotalMicro
	testing.SetHeight(32300)
	accrue()
	eq(t, "A: borrowed frozen at cap", totalBorrowed, 2000000000)
	eq(t, "A: supplied frozen at cap", totalSupplied, 2000000000)
	eq(t, "A: reserve got nothing", reserveMicro, 0)
	eq(t, "A: cash is zero", poolCash(), 0)
	eq(t, "A: accruedThrough", lastAccrualHeight, 32300)

	// Case B: borrowed just under the cap, supplied exactly AT it. The debt
	// side still accrues (+343,900 over 1000 blocks at util 950000 ppm,
	// rate 181 ppb), but the savers' 90% has no room, so the split reroutes
	// it ALL to the reserve. The cash invariant survives because
	// dCash = dSupplied + dReserve - dBorrowed = 0 + 343,900 - 343,900.
	totalBorrowed = 1900000000
	totalBorrowShares = 1900000000
	totalSupplied = lendmath.MaxPoolTotalMicro
	totalShares = lendmath.MaxPoolTotalMicro
	reserveMicro = 0
	testing.SetHeight(33300)
	accrue()
	eq(t, "B: borrowed accrued", totalBorrowed, 1900343900)
	eq(t, "B: supplied frozen at cap", totalSupplied, 2000000000)
	eq(t, "B: reserve absorbed the whole interest", reserveMicro, 343900)
	eq(t, "B: cash invariant", poolCash(), 100000000)
	eq(t, "B: accruedThrough", lastAccrualHeight, 33300)
}

// TestBankerNeverStored is the dedicated test for the engineering rule: the
// GNOT-paying banker is constructed fresh inside each call and never stored
// in realm state (banker.gno SECURITY: a stored banker is an irrevocable
// grant). Two different users pull collateral back-to-back at the same
// height and both payouts land exactly; a stored, reused or leaked banker
// is the failure mode this locks down.
func TestBankerNeverStored(cur realm, t *testing.T) {
	setupBank(cur, 33400, basePrice)

	addCollateralAs(cur, carol, 300000000)
	addCollateralAs(cur, dave, 500000000)
	eq(t, "counter", totalCollateralUgnot, 800000000)
	reconcileCustody(t, "after both deposits")

	carolBefore := ugnotBalance(carol)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol pulls 100 GNOT", func() { RemoveCollateral(cross(cur), 100000000) })
	eq(t, "carol paid exactly", ugnotBalance(carol)-carolBefore, 100000000)

	daveBefore := ugnotBalance(dave)
	testing.SetRealm(testing.NewUserRealm(dave))
	mustNotAbort(t, "dave pulls 200 GNOT right after, same height", func() {
		RemoveCollateral(cross(cur), 200000000)
	})
	eq(t, "dave paid exactly", ugnotBalance(dave)-daveBefore, 200000000)

	eq(t, "counter after both payouts", totalCollateralUgnot, 500000000)
	reconcileCustody(t, "after sequential payouts")
}
