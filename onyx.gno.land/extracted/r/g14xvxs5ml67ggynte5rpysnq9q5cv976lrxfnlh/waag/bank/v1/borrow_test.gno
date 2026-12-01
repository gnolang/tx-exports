// Collateral and borrow tests (M7.3 exit suite): the 70% LTV cap enforced
// to the unit, the health-factor boundary at exactly 1.00, the pool-cash
// and system-debt ceilings, the frozen-feed refusals, and the honest
// illiquidity story (savers wait for repayments; the bank never prints).
//
// Heights 10000-11100 (continuing bank_test.gno's sequence). Baseline price
// 45000 micro-USD ($0.045): 1,000 GNOT collateral values at exactly
// 45,000,000 micro-USD, so the 70% headroom is exactly 31,500,000 and every
// expectation below is an exact integer (re-derived in
// m7_bank_crosscheck.py).
package bank

import (
	"strings"
	"testing"

	"chain"
)

// TestAddRemoveCollateralNoDebt covers the GNOT custody door: sent coins are
// the only input, caps hold, and payouts land - with the realm's native
// balance reconciling to the counter at every step.
func TestAddRemoveCollateralNoDebt(cur realm, t *testing.T) {
	setupBank(cur, 10000, basePrice)

	addCollateralAs(cur, carol, 1000000000) // 1,000 GNOT
	eq(t, "vault collateral", CollateralOf(carol), 1000000000)
	eq(t, "system collateral", totalCollateralUgnot, 1000000000)
	eq(t, "GNOT custody reconciles", ugnotBalance(poolAddr), totalCollateralUgnot)

	// One more ugnot would exceed the per-vault cap (MaxCollateralUgnot =
	// 1e9): refused BEFORE any state moves, and without crediting the pool
	// (a real aborted tx returns the coins), so custody stays reconciled.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1)))
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "per-vault collateral cap", "collateral must be", func() {
		AddCollateral(cross(cur))
	})
	testing.SetOriginSend(nil)
	eq(t, "custody still reconciled after refusal", ugnotBalance(poolAddr), totalCollateralUgnot)

	// Wrong denom and empty sends are refused, not guessed at.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("uatom", 5)))
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "wrong denom", "not ugnot", func() { AddCollateral(cross(cur)) })
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "empty send", "send exactly one coin type", func() {
		AddCollateral(cross(cur))
	})

	// Partial removal pays out through a freshly constructed banker.
	before := ugnotBalance(carol)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "remove 400 GNOT", func() { RemoveCollateral(cross(cur), 400000000) })
	eq(t, "carol paid", ugnotBalance(carol)-before, 400000000)
	eq(t, "vault reduced", CollateralOf(carol), 600000000)
	eq(t, "system reduced", totalCollateralUgnot, 600000000)
	eq(t, "custody reconciles after payout", ugnotBalance(poolAddr), totalCollateralUgnot)

	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "over-removal", "not enough locked collateral", func() {
		RemoveCollateral(cross(cur), 600000001)
	})
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "zero removal", "must be positive", func() {
		RemoveCollateral(cross(cur), 0)
	})
}

// TestBorrowExactCapAndOver pins the LTV math to the unit: at $0.045 and
// 1,000 GNOT, borrowing exactly 31,500,000 micro-WUSD (70.000% of value)
// succeeds and one more unit is refused.
func TestBorrowExactCapAndOver(cur realm, t *testing.T) {
	setupBank(cur, 10100, basePrice)

	addCollateralAs(cur, carol, 1000000000)

	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "borrow exactly 70% of value", func() { Borrow(cross(cur), 31500000) })

	eq(t, "debt", DebtOf(carol), 31500000)
	eq(t, "dollars delivered", Token.BalanceOf(carol), 31500000)
	eq(t, "pool WUSD drawn down", Token.BalanceOf(poolAddr), 968500000)
	eq(t, "cash identity", poolCash(), 968500000)
	eq(t, "totalBorrowed", totalBorrowed, 31500000)
	eq(t, "genesis debt index is 1:1", totalBorrowShares, 31500000)

	// HF = 45,000,000 * 75% * 100 / 31,500,000 = 107 (floor of 107.14).
	eq(t, "health factor at max borrow", HealthFactorOf(carol), 107)

	// Rates at this utilization: util = 31,500 ppm, APR = 128,350 ppm,
	// per-block rate = 24 ppb (all re-derived offline).
	u, apr, rate := CurrentRates()
	eq(t, "utilization ppm", u, 31500)
	eq(t, "borrow APR ppm", apr, 128350)
	eq(t, "rate per block ppb", rate, 24)

	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "one unit over the LTV cap", "70% LTV", func() {
		Borrow(cross(cur), 1)
	})
	eq(t, "debt unchanged after refusal", DebtOf(carol), 31500000)
}

// TestBorrowGuardsFrozenAndNoCollateral walks the frozen-feed split: the
// price-touching entries refuse, everything else stays open - deposits,
// collateral, exits and the faucet all keep working with a dead oracle.
func TestBorrowGuardsFrozenAndNoCollateral(cur realm, t *testing.T) {
	setupBank(cur, 10200, basePrice)

	testing.SetRealm(testing.NewUserRealm(dave))
	mustAbortContaining(t, "borrow without collateral", "no collateral", func() {
		Borrow(cross(cur), 1000000)
	})

	// Freeze by staleness: 400 blocks past the last submission (window 300).
	testing.SetHeight(10600)
	if feedAnswering() {
		t.Fatal("feed must be frozen at +400 blocks")
	}

	addCollateralAs(cur, carol, 1000000000) // open while frozen: adds safety
	faucetAs(cur, bob, 100000000)

	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "borrow while frozen", "frozen", func() { Borrow(cross(cur), 1000000) })
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "remove collateral while frozen", "frozen", func() {
		RemoveCollateral(cross(cur), 1)
	})
	testing.SetRealm(testing.NewUserRealm(dave))
	mustAbortContaining(t, "liquidate while frozen", "frozen", func() {
		Liquidate(cross(cur), carol, 1)
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "deposit while frozen", func() { Deposit(cross(cur), 100000000) })
	mustNotAbort(t, "withdraw while frozen", func() { Withdraw(cross(cur), 100000000) })
	eq(t, "bob made whole while frozen", Token.BalanceOf(bob), 100000000)
}

// TestBorrowCeilings proves the two system-wide ceilings beyond the per-vault
// LTV: the pool lends only dollars it physically holds (poolCash), and total
// debt can never exceed lendmath.MaxPoolTotalMicro. Both scenarios set the
// pool totals directly (white-box, same package) and are cleaned by the next
// setupBank.
func TestBorrowCeilings(cur realm, t *testing.T) {
	setupBank(cur, 10700, basePrice)

	addCollateralAs(cur, carol, 1000000000) // headroom 31,500,000 at 45000

	// Liquidity ceiling: pretend other borrowers already hold 999 WUSD of
	// the seed's 1,000 (index stays 1.0, so the debt math is consistent).
	totalBorrowed = 999000000
	totalBorrowShares = 999000000
	eq(t, "cash is 1 WUSD", poolCash(), 1000000)

	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "borrow beyond pool cash", "liquidity", func() {
		Borrow(cross(cur), 2000000)
	})
	mustNotAbort(t, "borrow exactly the remaining cash", func() { Borrow(cross(cur), 1000000) })
	eq(t, "cash drained to zero", poolCash(), 0)
	eq(t, "debt booked", DebtOf(carol), 1000000)
	eq(t, "pool physically paid", Token.BalanceOf(poolAddr), 999000000)

	// System debt ceiling: with the pool refilled by accounting (reserve),
	// a borrow that would push totalBorrowed past MaxPoolTotalMicro aborts
	// in lendmath validation before anything moves.
	totalSupplied = 2000000000
	reserveMicro = 1000000
	totalBorrowed = 1999999900
	totalBorrowShares = 1999999900
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "borrow past the system debt cap", "MaxPoolTotalMicro", func() {
		Borrow(cross(cur), 200)
	})
}

// TestRemoveCollateralLTVCap proves removals are gated at the 70% borrow
// limit (not merely the 75% liquidation line): with debt at exactly the
// limit, removing even ONE ugnot is refused; after a full repay any removal
// is fine.
func TestRemoveCollateralLTVCap(cur realm, t *testing.T) {
	setupBank(cur, 10800, basePrice)

	addCollateralAs(cur, carol, 1000000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "borrow to the exact limit", func() { Borrow(cross(cur), 31500000) })

	// One ugnot out: remaining value = 44,999,999 micro-USD, 70% limit =
	// 31,499,999, debt = 31,500,000 -> over by 1. Refused.
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbortContaining(t, "1-ugnot removal breaks the LTV", "70% borrow limit", func() {
		RemoveCollateral(cross(cur), 1)
	})

	// Full repay (same height: zero accrual, debt is exactly 31,500,000).
	mustNotAbort(t, "repay the full debt", func() { Repay(cross(cur), 31500000) })
	eq(t, "debt cleared", DebtOf(carol), 0)
	eq(t, "borrow shares cleared", totalBorrowShares, 0)
	eq(t, "pool dollars returned", Token.BalanceOf(poolAddr), 1000000000)
	eq(t, "carol wallet after repay", Token.BalanceOf(carol), 0)

	before := ugnotBalance(carol)
	mustNotAbort(t, "debt-free removal of everything", func() {
		RemoveCollateral(cross(cur), 1000000000)
	})
	eq(t, "all collateral returned", ugnotBalance(carol)-before, 1000000000)
	eq(t, "custody empty and reconciled", ugnotBalance(poolAddr), 0)
	eq(t, "counter zero", totalCollateralUgnot, 0)
}

// TestHFBoundaryExact pins the O27 boundary: at HF exactly 1.00 the position
// is NOT liquidatable (debt must strictly exceed 75% of value); one price
// tick below, it is.
func TestHFBoundaryExact(cur realm, t *testing.T) {
	setupBank(cur, 10900, basePrice)

	addCollateralAs(cur, carol, 1000000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "borrow 31,500,000", func() { Borrow(cross(cur), 31500000) })

	// Price to 42000: value 42,000,000; 75% = 31,500,000 == debt exactly.
	movePrice(cur, 42000)
	eq(t, "HF is exactly 100", HealthFactorOf(carol), 100)
	faucetAs(cur, dave, 1000000000)
	testing.SetRealm(testing.NewUserRealm(dave))
	mustAbortContaining(t, "liquidation at HF exactly 1.00 refused", "healthy", func() {
		Liquidate(cross(cur), carol, 1000000)
	})

	// One price step lower: value 41,900,000; 75% = 31,425,000 < debt.
	movePrice(cur, 41900)
	eq(t, "HF dropped below 100", HealthFactorOf(carol), 99)

	// Debt-free positions report the sentinel, not a ratio.
	eq(t, "dave has no debt", HealthFactorOf(dave), 1000000)
}

// TestWithdrawLiquidityHonest tells the O26 story end to end: when borrowers
// hold the pool's dollars, a saver's withdrawal is refused honestly (never
// paid with freshly printed WUSD), and repayments reopen the exit - to the
// unit.
func TestWithdrawLiquidityHonest(cur realm, t *testing.T) {
	setupBank(cur, 11100, basePrice)

	faucetAs(cur, bob, 1000000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "bob saves 900 WUSD", func() { Deposit(cross(cur), 900000000) })

	// At $4.50/GNOT (walked up within the deviation guard), 1,000 GNOT of
	// collateral supports borrowing the whole pool.
	movePrice(cur, 4500000)
	addCollateralAs(cur, carol, 1000000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol borrows 1,000 WUSD", func() { Borrow(cross(cur), 1000000000) })
	mustNotAbort(t, "carol borrows 900 WUSD more", func() { Borrow(cross(cur), 900000000) })
	eq(t, "pool fully drawn", poolCash(), 0)

	// The refusal is about liquidity, not about permission.
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "withdrawal while pool is empty", "liquidity", func() {
		Withdraw(cross(cur), 1)
	})

	// A repayment reopens the exit for exactly what came back.
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol repays 100 WUSD", func() { Repay(cross(cur), 100000000) })
	eq(t, "cash equals the repayment", poolCash(), 100000000)

	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "bob withdraws exactly the repaid liquidity", func() {
		Withdraw(cross(cur), 100000000)
	})
	// bob's wallet: 100 WUSD leftover from the faucet + the 100 WUSD payout.
	eq(t, "bob paid to the unit", Token.BalanceOf(bob), 200000000)
	eq(t, "custody reconciles after everything", Token.BalanceOf(poolAddr), poolCash())

	page := Render("")
	if !strings.Contains(page, "borrowed out:     1800.000000 WUSD") {
		t.Errorf("dashboard should show the outstanding debt:\n%s", page)
	}
}

// mustRefuseCoins asserts that an entry (called inside fn, in the proven
// inline cross(cur) shape) rejects the attached native coins announced
// here. SetRealm stays at the call site, immediately before the crossing,
// per the harness rule.
func mustRefuseCoins(t *testing.T, op string, fn func()) {
	t.Helper()
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
	mustAbortContaining(t, op+" with attached coins", "takes no coins", fn)
	testing.SetOriginSend(nil)
}

// TestUnexpectedCoinsRefused covers the M7.4 security-pass fix: every entry
// except AddCollateral refuses attached native coins instead of silently
// absorbing them as orphaned donations. A refusal reverts the whole tx, so
// a real sender keeps their GNOT (only the fee is spent). The guard fires
// BEFORE any pricing, so this holds in every feed state.
func TestUnexpectedCoinsRefused(cur realm, t *testing.T) {
	setupBank(cur, 11200, basePrice)

	testing.SetRealm(testing.NewUserRealm(bob))
	mustRefuseCoins(t, "Faucet", func() { Faucet(cross(cur), 1000000) })
	testing.SetRealm(testing.NewUserRealm(bob))
	mustRefuseCoins(t, "Deposit", func() { Deposit(cross(cur), 1000000) })
	testing.SetRealm(testing.NewUserRealm(bob))
	mustRefuseCoins(t, "Withdraw", func() { Withdraw(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(bob))
	mustRefuseCoins(t, "Transfer", func() { Transfer(cross(cur), carol, 1) })
	testing.SetRealm(testing.NewUserRealm(carol))
	mustRefuseCoins(t, "Borrow", func() { Borrow(cross(cur), 1000000) })
	testing.SetRealm(testing.NewUserRealm(carol))
	mustRefuseCoins(t, "Repay", func() { Repay(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(carol))
	mustRefuseCoins(t, "RemoveCollateral", func() { RemoveCollateral(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(bob))
	mustRefuseCoins(t, "Liquidate", func() { Liquidate(cross(cur), carol, 1) })

	// Without coins the same doors behave normally.
	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "Faucet without coins", func() { Faucet(cross(cur), 1000000) })

	// Custody is untouched by all eight refusals: the pool's native balance
	// still equals the counter exactly.
	eq(t, "GNOT custody reconciles after refusals", ugnotBalance(poolAddr), totalCollateralUgnot)
}
