// Liquidation tests (M7.3 exit suite): the happy path at the exact O27
// numbers (50% close factor, 10% liquidator bonus, ceiling seize), every
// guard (healthy position, no debt, close factor, bad amounts), the seize
// clamp at an extreme price with its disclosed bad debt and the
// refuse-if-zero donation guard, and deliberate self-liquidation.
//
// Heights 40000-40300 (continuing custody_test.gno's sequence). Baseline
// 45000 micro-USD ($0.045): a max-LTV position crash to 37000 lands at HF
// 88 (liquidatable), and the clamp case crashes to 5000 ($0.005). Every
// ladder step stays within the oracle's 10% deviation guard and every
// expected number is re-derived in m7_bank_crosscheck.py (receipt:
// gfeed-runs/m7_bank_crosscheck.log).
//
// GNOT wallet assertions use DELTAS: user native balances carry over across
// tests (resetBank restores WUSD and the pool's custody, not user wallets).
package bank

import (
	"testing"
)

// TestLiquidateHappyPath runs the canonical liquidation: carol is max-LTV
// at baseline, the price crashes to 37000 (HF 88), and dave repays exactly
// the close-factor maximum, seizing repayment + 10% bonus valued at the live
// median, ceiling-rounded: ceil(15,750,000 * 1.1 * 1e6 / 37000) =
// 468,243,244 ugnot. The position survives half-cured and still liquidatable
// - that is what the close factor is for.
func TestLiquidateHappyPath(cur realm, t *testing.T) {
	setupBank(cur, 40000, basePrice)

	addCollateralAs(cur, carol, 1000000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol borrows to the exact 70% cap", func() { Borrow(cross(cur), 31500000) })

	// Crash to $0.037 (3 guarded ladder steps): value 37 WUSD against
	// 31.5 WUSD of debt -> HF 88, liquidatable.
	movePrice(cur, 37000)
	eq(t, "HF at 37000", HealthFactorOf(carol), 88)

	faucetAs(cur, dave, 1000000000)
	daveGnotBefore := ugnotBalance(dave)
	testing.SetRealm(testing.NewUserRealm(dave))
	mustNotAbort(t, "dave liquidates the close-factor max", func() {
		Liquidate(cross(cur), carol, 15750000)
	})

	// WUSD side: dave paid exactly the debt he extinguished.
	eq(t, "dave wallet", Token.BalanceOf(dave), 984250000)
	eq(t, "carol debt halved", DebtOf(carol), 15750000)
	eq(t, "totalBorrowed halved", totalBorrowed, 15750000)
	eq(t, "cash is seed minus remaining debt", poolCash(), 984250000)
	eq(t, "WUSD custody reconciles", Token.BalanceOf(poolAddr), poolCash())

	// GNOT side: the seized collateral went to the liquidator, and the
	// pool's native custody matches the reduced counter exactly.
	eq(t, "dave seized repayment + 10% bonus", ugnotBalance(dave)-daveGnotBefore, 468243244)
	eq(t, "carol collateral left", CollateralOf(carol), 531756756)
	eq(t, "counter reduced by the seize", totalCollateralUgnot, 531756756)
	eq(t, "GNOT custody reconciles", ugnotBalance(poolAddr), totalCollateralUgnot)

	// Half-cured at a crashed price: still underwater, still liquidatable.
	eq(t, "HF after one close-factor call", HealthFactorOf(carol), 93)
}

// TestLiquidateGuards walks every refusal in Liquidate's check order and
// proves each one leaves the state untouched: a healthy position is never
// seized, a debt-free address has nothing to liquidate, bad amounts die in
// lendmath validation, and one unit over the 50% close factor is refused
// even when the position IS liquidatable.
func TestLiquidateGuards(cur realm, t *testing.T) {
	setupBank(cur, 40100, basePrice) // walks 37000 -> 45000 (3 steps)

	addCollateralAs(cur, carol, 1000000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol borrows 31.5 WUSD", func() { Borrow(cross(cur), 31500000) })
	faucetAs(cur, dave, 1000000000)
	daveGnotBefore := ugnotBalance(dave)

	// Healthy at baseline (HF 107): the bank does not seize solvent collateral.
	eq(t, "HF at baseline", HealthFactorOf(carol), 107)
	testing.SetRealm(testing.NewUserRealm(dave))
	mustAbortContaining(t, "healthy position", "healthy", func() {
		Liquidate(cross(cur), carol, 1000000)
	})

	// No vault, no debt, nothing to liquidate.
	testing.SetRealm(testing.NewUserRealm(dave))
	mustAbortContaining(t, "debt-free address", "no open debt", func() {
		Liquidate(cross(cur), bob, 1000000)
	})

	// Bad amounts: lendmath single-operation validation.
	testing.SetRealm(testing.NewUserRealm(dave))
	mustAbortContaining(t, "zero repay", "amount must be", func() {
		Liquidate(cross(cur), carol, 0)
	})
	testing.SetRealm(testing.NewUserRealm(dave))
	mustAbortContaining(t, "repay over the single-operation cap", "amount must be", func() {
		Liquidate(cross(cur), carol, 1000000001)
	})

	// Crash to 37000: liquidatable now, but ONE unit over the 50% close
	// factor (max repay 15,750,000) is still refused.
	movePrice(cur, 37000)
	eq(t, "HF at 37000", HealthFactorOf(carol), 88)
	testing.SetRealm(testing.NewUserRealm(dave))
	mustAbortContaining(t, "one unit over the close factor", "close factor", func() {
		Liquidate(cross(cur), carol, 15750001)
	})

	// Every refusal above rolled back: nothing moved, anywhere.
	eq(t, "debt untouched by refusals", DebtOf(carol), 31500000)
	eq(t, "collateral untouched by refusals", CollateralOf(carol), 1000000000)
	eq(t, "dave wallet untouched by refusals", Token.BalanceOf(dave), 1000000000)
	eq(t, "dave GNOT untouched by refusals", ugnotBalance(dave), daveGnotBefore)
	eq(t, "GNOT custody exact", ugnotBalance(poolAddr), totalCollateralUgnot)
	eq(t, "WUSD custody exact", Token.BalanceOf(poolAddr), poolCash())
}

// TestLiquidateSeizeClamp walks to an extreme price ($0.005) where the raw
// 110% seize (346,500,000 ugnot) exceeds the whole vault (100,000,000): the
// realm clamps to what exists, the pool eats the shortfall as DISCLOSED bad
// debt, and a second call - whose raw seize (173,250,000) clamps to ZERO
// against the empty vault - refuses with the donation guard instead of
// taking the liquidator's money for nothing.
func TestLiquidateSeizeClamp(cur realm, t *testing.T) {
	setupBank(cur, 40200, basePrice) // walks 37000 -> 45000 (3 steps)

	addCollateralAs(cur, carol, 100000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol borrows the exact 3.15 WUSD cap", func() { Borrow(cross(cur), 3150000) })

	// Crash to $0.005 (24 guarded steps): 100 GNOT of collateral values at
	// 0.5 WUSD against 3.15 WUSD of debt -> HF 11, deep underwater.
	movePrice(cur, 5000)
	eq(t, "HF deep underwater", HealthFactorOf(carol), 11)

	faucetAs(cur, dave, 1000000000)
	daveGnotBefore := ugnotBalance(dave)
	testing.SetRealm(testing.NewUserRealm(dave))
	mustNotAbort(t, "dave liquidates the close-factor max", func() {
		Liquidate(cross(cur), carol, 1575000)
	})

	eq(t, "seize clamped to the whole vault", ugnotBalance(dave)-daveGnotBefore, 100000000)
	eq(t, "dave wallet", Token.BalanceOf(dave), 998425000)
	eq(t, "vault emptied", CollateralOf(carol), 0)
	eq(t, "counter emptied", totalCollateralUgnot, 0)
	eq(t, "bad debt remains (disclosed, pool eats it)", DebtOf(carol), 1575000)
	eq(t, "GNOT custody reconciles at zero", ugnotBalance(poolAddr), 0)
	eq(t, "cash is seed - borrow + repay", poolCash(), 998425000)
	eq(t, "WUSD custody reconciles", Token.BalanceOf(poolAddr), poolCash())

	// Second call: max repay is now 787,500, raw seize 173,250,000 clamps
	// to 0 against the empty vault -> refused as the donation it would be.
	testing.SetRealm(testing.NewUserRealm(dave))
	mustAbortContaining(t, "seize clamps to zero", "donation", func() {
		Liquidate(cross(cur), carol, 787500)
	})
	eq(t, "bad debt unchanged", DebtOf(carol), 1575000)
	eq(t, "dave wallet unchanged", Token.BalanceOf(dave), 998425000)
	eq(t, "dave GNOT unchanged", ugnotBalance(dave), daveGnotBefore+100000000)
}

// TestSelfLiquidation proves the deliberate design choice: a borrower may
// liquidate her OWN underwater position through the same door, getting
// exactly what any liquidator gets (the same ceil seize, paid to herself),
// and the pool ends in the identical state. One fewer special case, one
// fewer way to be wrong.
func TestSelfLiquidation(cur realm, t *testing.T) {
	setupBank(cur, 40300, basePrice) // walks 5000 -> 45000 (26 steps)

	addCollateralAs(cur, carol, 1000000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol borrows to the cap", func() { Borrow(cross(cur), 31500000) })
	movePrice(cur, 37000)
	eq(t, "HF at 37000", HealthFactorOf(carol), 88)

	faucetAs(cur, carol, 1000000000)
	carolGnotBefore := ugnotBalance(carol)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol liquidates herself", func() {
		Liquidate(cross(cur), carol, 15750000)
	})

	// Identical numbers to the happy path: same repay, same ceil seize,
	// same remaining position - just paid to herself.
	eq(t, "carol wallet: faucet + borrow - repay", Token.BalanceOf(carol), 1015750000)
	eq(t, "carol seized her own collateral", ugnotBalance(carol)-carolGnotBefore, 468243244)
	eq(t, "debt halved", DebtOf(carol), 15750000)
	eq(t, "collateral left", CollateralOf(carol), 531756756)
	eq(t, "counter", totalCollateralUgnot, 531756756)
	eq(t, "GNOT custody reconciles", ugnotBalance(poolAddr), totalCollateralUgnot)
	eq(t, "WUSD custody reconciles", Token.BalanceOf(poolAddr), poolCash())
	eq(t, "HF after", HealthFactorOf(carol), 93)
}
