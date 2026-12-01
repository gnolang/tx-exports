// Package lendmath is the bank's pure-math core: collateral valuation,
// health factor, borrow limits, liquidation seize math, utilization-based
// interest, and share accounting.
//
// It is a /p/ package, not a realm: no persistent state, no caller context,
// no chain access - the same split feedmath uses, for the same reasons. Every
// number the bank's solvency depends on lives here so it can be tested
// exhaustively and cheaply, cross-checked against an independent offline
// model (m7_lendmath_crosscheck.py, §0.1), and audited as one small surface.
//
// UNITS (all int64, no floats anywhere - ledger O7 applies to the bank too):
//
//   - WUSD amounts are micro-WUSD: 1 WUSD = 1e6 units (O27: 6 decimals).
//   - GNOT amounts are ugnot: 1 GNOT = 1e6 units (chain-native).
//   - Prices are micro-USD per 1 GNOT: the exact scale of feedmath.Price
//     (Scale = 1e6), so the realm passes int64(price) straight through.
//
// THE ONE FACT THIS PACKAGE EXISTS FOR (ledger O25): the debt is
// dollar-denominated while the collateral is GNOT, so the USD price never
// cancels out - every risk decision below reads a price, which is what makes
// the oracle structurally load-bearing instead of decorative.
//
// OVERFLOW DISCIPLINE. int64 tops out near 9.22e18. Every product in this
// package is bounded by the caps below, and the bound is written next to the
// multiplication it protects. The caps are deliberately small in dollars
// (thousands, not millions) because this is a testnet bank where GNOT trades
// around $0.05 and faucets drip 100 GNOT; they can only be raised in a v2
// realm with re-derived bounds (public realms are immutable, ledger O24).
// The split-product pattern for value and interest follows ale_lend, the live
// Onyx lending pool whose full source is receipted in
// gfeed-runs/m6_ale_lend_source.gno.txt.
//
// Facts verified 2026-11-30 against gnolang/gno v1.8.0 on disk (receipt
// gfeed-runs/m7_preflight_banker_grc20.log): grc20 v0 has no hook/callback
// surface, so no arithmetic here can be re-entered mid-call; banker panics
// on error, matching this package's panic-on-invalid convention.
package lendmath

// ---- scales ---------------------------------------------------------------

const (
	// MicroScale converts whole units to micro units for both WUSD and
	// ugnot (both are 6-decimal assets), and is the price scale divisor:
	// value(micro-USD) = ugnot * price(micro-USD/GNOT) / MicroScale.
	MicroScale = int64(1000000)

	// BpsScale is the basis-point denominator, same convention as feedmath:
	// 10% = 1000 bps.
	BpsScale = int64(10000)

	// PpmScale is the parts-per-million denominator used for utilization.
	PpmScale = int64(1000000)
)

// ---- caps (v1 constants; changing any of them means a v2 realm) -----------

const (
	// MaxAmountMicro caps any single operation: one deposit, one borrow,
	// one repay, one collateral move. 1e9 micro = 1,000 WUSD or 1,000 GNOT,
	// which at ~$0.05/GNOT dwarfs anything a testnet wallet holds.
	// Bound it protects: amount * totalShares <= 1e9 * 2e9 = 2e18 < 9.22e18.
	MaxAmountMicro = int64(1000000000)

	// MaxPoolTotalMicro caps every pool-wide total: total supplied WUSD,
	// total borrowed WUSD, total shares on either side. 2e9 micro = 2,000
	// WUSD. The O26 seed (1,000 WUSD = 1e9) is exactly half the cap, so the
	// pool opens with room to grow.
	// Bound it protects: shares * supplied <= 2e9 * 2e9 = 4e18 < 9.22e18.
	MaxPoolTotalMicro = int64(2000000000)

	// MaxCollateralUgnot caps one vault's locked GNOT: 1e9 ugnot = 1,000
	// GNOT (~$50 at current prices; the faucet drips 100).
	// Bound it protects: value = collateral * price / 1e6 <= 1e9 * 1e10 /
	// 1e6 = 1e13, and value * LiqThresholdBps <= 7.5e16 (123x headroom).
	MaxCollateralUgnot = int64(1000000000)

	// MaxTotalCollateralUgnot caps system-wide locked GNOT: 2,000 GNOT.
	MaxTotalCollateralUgnot = int64(2000000000)

	// MaxLendPrice caps the price the bank will do math on: 1e10 micro-USD
	// = $10,000 per GNOT. GNOT has traded under $0.10; this is a sanity
	// ceiling with five orders of magnitude of headroom, NOT a market view.
	// If the oracle ever published above it the bank refuses to compute -
	// refusal is always the safe direction (O12). It is tighter than
	// feedmath.MaxPrice ($100M) on purpose: the value-product bounds above
	// are derived from THIS cap, not the oracle's.
	MaxLendPrice = int64(10000000000)
)

// ---- risk parameters (ledger O27, owner-approved 2026-11-30) --------------

const (
	// MaxLTVBps is the borrow limit: after any borrow, debt must not exceed
	// 70% of the collateral's USD value.
	MaxLTVBps = int64(7000)

	// LiqThresholdBps is the liquidation trigger: a position is liquidatable
	// iff debt exceeds 75% of the collateral's USD value (health factor <
	// 1.00). The 5-point gap below MaxLTVBps means a max borrow is not
	// instantly liquidatable.
	LiqThresholdBps = int64(7500)

	// LiqBonusBps is the liquidator's profit: seizing repayValue * 110%
	// worth of GNOT per unit of debt repaid. Without a bonus nobody runs
	// the enforcement layer.
	LiqBonusBps = int64(1000)

	// CloseFactorBps caps one liquidation at 50% of the position's debt:
	// no whole-position seizures in a single call.
	CloseFactorBps = int64(5000)
)

// NoDebtHealthFactor100 is the sentinel health factor for a zero-debt
// position: 10,000.00 on the x100 scale, "effectively infinite" (the same
// convention ale_lend uses). Callers display it as "no debt", not as a ratio.
const NoDebtHealthFactor100 = int64(1000000)

// ---- validation -----------------------------------------------------------

// MustValidAmount panics unless a is a legal single-operation amount:
// strictly positive, at most MaxAmountMicro.
func MustValidAmount(a int64) {
	if a <= 0 || a > MaxAmountMicro {
		panic("lendmath: amount must be > 0 and <= MaxAmountMicro")
	}
}

// MustValidTotal panics unless n is a legal pool-wide total: zero or more,
// at most MaxPoolTotalMicro.
func MustValidTotal(n int64) {
	if n < 0 || n > MaxPoolTotalMicro {
		panic("lendmath: total must be >= 0 and <= MaxPoolTotalMicro")
	}
}

// MustValidCollateral panics unless c is a legal per-vault collateral
// amount: zero or more (an empty vault is legal), at most MaxCollateralUgnot.
func MustValidCollateral(c int64) {
	if c < 0 || c > MaxCollateralUgnot {
		panic("lendmath: collateral must be >= 0 and <= MaxCollateralUgnot")
	}
}

// MustValidLendPrice panics unless p is a price the bank will compute on:
// strictly positive, at most MaxLendPrice. Zero is a missing quote, not a
// price - the same rule feedmath.ValidPrice enforces for the oracle.
func MustValidLendPrice(p int64) {
	if p <= 0 || p > MaxLendPrice {
		panic("lendmath: price must be > 0 and <= MaxLendPrice")
	}
}

// ---- valuation ------------------------------------------------------------

// CollateralValueMicroUSD converts locked GNOT to its USD value in micro-USD
// at the given price, floor-rounded.
//
// The product is split around MicroScale so it cannot overflow:
//
//	collateral/1e6 * price          <= 1e3 * 1e10 = 1e13
//	collateral%1e6 * price / 1e6    <  1e6 * 1e10 / 1e6 = 1e10
//
// so the result is at most ~1e13 micro-USD with both terms inside int64.
// Floor rounding means the bank never counts a fraction of a micro-dollar
// of collateral that is not really there - the conservative direction for
// every caller (borrow limits, health factor, liquidation).
func CollateralValueMicroUSD(collateralUgnot, priceMicroUSD int64) int64 {
	MustValidCollateral(collateralUgnot)
	MustValidLendPrice(priceMicroUSD)
	return collateralUgnot/MicroScale*priceMicroUSD +
		collateralUgnot%MicroScale*priceMicroUSD/MicroScale
}

// HealthFactor100 returns the position's health factor scaled by 100
// (100 = 1.00, exactly the demo vault's display convention), using the
// liquidation threshold:
//
//	HF = collateralValue * 75% / debt      (real-number view)
//	HF100 = value * 7500 / 10000 * 100 / debt   (as computed, in that order)
//
// A position is liquidatable iff HealthFactor100 < 100, equivalently
// IsLiquidatable. Both floor divisions lose at most 1 unit each, so the
// result can read up to 0.02 HF points low - never high. Understating
// health is the safe direction: no position is ever treated as safer than
// the exact math says.
//
// A zero-debt position returns NoDebtHealthFactor100.
//
// Overflow: value * 7500 <= 1e13 * 7500 = 7.5e16 (123x headroom); the
// intermediate after /1e4 is <= 7.5e12, and *100 keeps it <= 7.5e14.
func HealthFactor100(collateralUgnot, priceMicroUSD, debtMicroWUSD int64) int64 {
	MustValidTotal(debtMicroWUSD)
	if debtMicroWUSD == 0 {
		return NoDebtHealthFactor100
	}
	value := CollateralValueMicroUSD(collateralUgnot, priceMicroUSD)
	return value * LiqThresholdBps / BpsScale * 100 / debtMicroWUSD
}

// MaxAdditionalBorrowMicroWUSD returns how much more WUSD the vault may
// borrow right now: the 70% LTV cap on the collateral's value minus the
// existing debt, floored at zero. A zero result means the vault is at or
// over its borrow limit (which price movement alone can cause - that is
// what IsLiquidatable is for).
//
// The result is clamped to MaxPoolTotalMicro: one vault's debt can never
// exceed the system-wide debt cap, and the clamp keeps every return value a
// legal total, so realms can pass it straight back into the other functions
// here without re-checking. At extreme prices (1,000 GNOT at the $10,000
// ceiling gives 70% room of 7e12) the LTV math alone would return a number
// no pool could ever hold - the clamp is what makes that case safe. How
// much the POOL can still lend overall is the realm's job, not this
// function's: it only sees one vault.
//
// Overflow: value * 7000 <= 1e13 * 7000 = 7e16.
func MaxAdditionalBorrowMicroWUSD(collateralUgnot, priceMicroUSD, existingDebtMicroWUSD int64) int64 {
	MustValidTotal(existingDebtMicroWUSD)
	value := CollateralValueMicroUSD(collateralUgnot, priceMicroUSD)
	limit := value * MaxLTVBps / BpsScale // not "cap": Gno forbids shadowing the builtin
	if existingDebtMicroWUSD >= limit {
		return 0
	}
	room := limit - existingDebtMicroWUSD
	if room > MaxPoolTotalMicro {
		return MaxPoolTotalMicro
	}
	return room
}

// IsLiquidatable reports whether the position is underwater: debt strictly
// exceeds the liquidation threshold (75%) of the collateral's value.
//
// It compares cross-products instead of dividing - value*7500 vs debt*10000
// - so there is no rounding at the boundary at all: at exact equality the
// position is NOT liquidatable (HF exactly 1.00 is safe, per O27 "debt
// exceeds 75 cents"). Overflow: value*7500 <= 7.5e16; debt*10000 <= 2e13.
func IsLiquidatable(collateralUgnot, priceMicroUSD, debtMicroWUSD int64) bool {
	MustValidTotal(debtMicroWUSD)
	if debtMicroWUSD == 0 {
		return false
	}
	value := CollateralValueMicroUSD(collateralUgnot, priceMicroUSD)
	return value*LiqThresholdBps < debtMicroWUSD*BpsScale
}

// SeizeUgnotForRepayMicroWUSD returns how much collateral GNOT a liquidator
// seizes for repaying the given WUSD amount: the repayment plus the 10%
// bonus, valued at the oracle price.
//
//	seizeValue = repay * 11000 / 10000   (floor: never over-values the repay)
//	seize      = ceil(seizeValue * 1e6 / price)
//
// The outer rounding is CEILING on purpose, the only ceil in the package:
// a floor here could quote a liquidator 1 ugnot less than the bonus math
// promises and strand sub-micro dust in every liquidation. The ceiling
// overstates the seizure by at most 1 ugnot (a tenth of a micro-cent at
// $0.05), and the realm MUST clamp the result to the vault's remaining
// collateral - at extreme prices the raw seize can exceed what the vault
// holds, and the vault, not the math, knows the balance.
//
// Overflow: repay * 11000 <= 2e9 * 11000 = 2.2e13; seizeValue <= 2.2e9;
// seizeValue * 1e6 <= 2.2e15; + price <= 2.2e15 + 1e10, inside int64.
func SeizeUgnotForRepayMicroWUSD(repayMicroWUSD, priceMicroUSD int64) int64 {
	MustValidTotal(repayMicroWUSD)
	MustValidLendPrice(priceMicroUSD)
	seizeValue := repayMicroWUSD * (BpsScale + LiqBonusBps) / BpsScale
	return (seizeValue*MicroScale + priceMicroUSD - 1) / priceMicroUSD
}

// MaxRepayableMicroWUSD applies the close factor: one Liquidate call may
// repay at most 50% of the position's debt. Floor-rounded - the cap on what
// a liquidator may do rounds down, never up.
//
// Overflow: debt * 5000 <= 2e9 * 5000 = 1e13.
func MaxRepayableMicroWUSD(debtMicroWUSD int64) int64 {
	MustValidTotal(debtMicroWUSD)
	return debtMicroWUSD * CloseFactorBps / BpsScale
}
