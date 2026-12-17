// Package math implements AstroLend's deterministic 128-bit financial formulas:
//   - Virtual-share anti-inflation accounting (protocol-favorable rounding)
//   - Adaptive Curve IRM (Morpho-style trapezoidal integration via pure-integer WExp)
//   - Cross-decimal collateral valuation, Health Factor & Dynamic LIF
//   - Curated Vault Management + Performance fee accrual on positive net yield
package math

import (
	"gno.land/p/nym-astro000/astrooracle/types_v2"
	"gno.land/p/nym-astro000/astrolend_beta/fp"
	"gno.land/p/nym-astro000/astrolend_beta/types"
)

const (
	MaxLifWad             uint64 = 1_150_000_000_000_000_000 // 1.15 WAD (15% max penalty)
	LiquidationProtocolBp uint64 = 2_000                     // 20% of LIF bonus goes to market InsuranceReserve
)

// ---------------------------------------------------------------- Virtual Share Accounting

func ToSharesDown(assets, totalAssets, totalShares uint64) (uint64, bool) {
	s, ok1 := fp.AddU64(totalShares, fp.VirtualShares)
	a, ok2 := fp.AddU64(totalAssets, fp.VirtualAssets)
	if !ok1 || !ok2 {
		return 0, false
	}
	return fp.MulDivDown(assets, s, a)
}

func ToSharesUp(assets, totalAssets, totalShares uint64) (uint64, bool) {
	s, ok1 := fp.AddU64(totalShares, fp.VirtualShares)
	a, ok2 := fp.AddU64(totalAssets, fp.VirtualAssets)
	if !ok1 || !ok2 {
		return 0, false
	}
	return fp.MulDivUp(assets, s, a)
}

func ToAssetsDown(shares, totalAssets, totalShares uint64) (uint64, bool) {
	a, ok1 := fp.AddU64(totalAssets, fp.VirtualAssets)
	s, ok2 := fp.AddU64(totalShares, fp.VirtualShares)
	if !ok1 || !ok2 {
		return 0, false
	}
	return fp.MulDivDown(shares, a, s)
}

func ToAssetsUp(shares, totalAssets, totalShares uint64) (uint64, bool) {
	a, ok1 := fp.AddU64(totalAssets, fp.VirtualAssets)
	s, ok2 := fp.AddU64(totalShares, fp.VirtualShares)
	if !ok1 || !ok2 {
		return 0, false
	}
	return fp.MulDivUp(shares, a, s)
}

// ---------------------------------------------------------------- Adaptive Curve IRM

type AdaptiveIRMParams struct {
	TargetUtilWad    uint64 // 0.90e18
	CurveSteepness   uint64 // 4.0e18
	AdjustSpeedWad   uint64 // 50e18 / SecPerYear (per-sec adaptation speed scaled by WAD)
	InitRateAtTarget uint64 // 0.04e18 / SecPerYear
	MinRateAtTarget  uint64 // 0.005e18 / SecPerYear
	MaxRateAtTarget  uint64 // 2.00e18 / SecPerYear
}

func DefaultAdaptiveIRMParams() AdaptiveIRMParams {
	return AdaptiveIRMParams{
		TargetUtilWad:    900_000_000_000_000_000,                  // 90%
		CurveSteepness:   4 * fp.WAD,                               // 4.0x
		AdjustSpeedWad:   uint64(1_585_489_599_188),                // 50e18 / 31_536_000
		InitRateAtTarget: (40_000_000_000_000_000) / fp.SecPerYear, // 4% APR
		MinRateAtTarget:  (5_000_000_000_000_000) / fp.SecPerYear,  // 0.5% APR
		MaxRateAtTarget:  (2 * fp.WAD) / fp.SecPerYear,             // 200% APR
	}
}

func clampRate(r uint64, p AdaptiveIRMParams) uint64 {
	if r < p.MinRateAtTarget {
		return p.MinRateAtTarget
	}
	if r > p.MaxRateAtTarget {
		return p.MaxRateAtTarget
	}
	return r
}

// UtilizationAndError computes u in [0, WAD] and signed normalized error e in [-WAD, +WAD].
func UtilizationAndError(totalSupply, totalBorrow uint64, targetUtilWad uint64) (u uint64, errI128 types_v2.I128) {
	if totalBorrow == 0 {
		u = 0
	} else if totalSupply == 0 || totalBorrow >= totalSupply {
		u = fp.WAD
	} else {
		var ok bool
		u, ok = fp.WDivDown(totalBorrow, totalSupply)
		if !ok {
			u = fp.WAD
		}
		if u > fp.WAD {
			u = fp.WAD
		}
	}

	if u >= targetUtilWad {
		diff := u - targetUtilWad
		denom := fp.WAD - targetUtilWad
		if denom == 0 {
			return u, types_v2.I128FromUint64(fp.WAD)
		}
		e, _ := fp.WDivDown(diff, denom)
		if e > fp.WAD {
			e = fp.WAD
		}
		return u, types_v2.I128FromUint64(e)
	}
	diff := targetUtilWad - u
	e, _ := fp.WDivDown(diff, targetUtilWad)
	if e > fp.WAD {
		e = fp.WAD
	}
	return u, types_v2.I128FromU128(fp.U128From64(e), true)
}

// curveMultiplier computes g(e) in WAD:
//
//	e >= 0 -> 1 + (C - 1) * e
//	e <  0 -> 1 + (1 - 1/C) * e  (since e < 0, reduces multiplier down to 1/C)
func curveMultiplier(errI128 types_v2.I128, steepnessWad uint64) uint64 {
	if errI128.IsZero() {
		return fp.WAD
	}
	if !errI128.IsNeg() {
		delta, _ := fp.WMulDown(steepnessWad-fp.WAD, errI128.Mag.Lo)
		return fp.WAD + delta
	}
	invC, _ := fp.WDivDown(fp.WAD, steepnessWad)
	slope := fp.WAD - invC
	sub, _ := fp.WMulDown(slope, errI128.Mag.Lo)
	if sub >= fp.WAD {
		return invC
	}
	res := fp.WAD - sub
	if res < invC {
		return invC
	}
	return res
}

// ComputeAdaptiveRate returns (avgBorrowRatePerSecWad, endRateAtTargetPerSecWad).
func ComputeAdaptiveRate(
	p AdaptiveIRMParams,
	rateAtTargetStart uint64,
	totalSupply uint64,
	totalBorrow uint64,
	dt uint64,
) (avgBorrowRate uint64, rateAtTargetEnd uint64) {
	if rateAtTargetStart == 0 {
		rateAtTargetStart = p.InitRateAtTarget
	}
	rStart := clampRate(rateAtTargetStart, p)
	_, errI128 := UtilizationAndError(totalSupply, totalBorrow, p.TargetUtilWad)

	rEnd := rStart
	if dt > 0 && !errI128.IsZero() {
		// linearAdaptation = err * adjustSpeed * dt / WAD (magnitude <= dt * adjustSpeed)
		stepMag, ok := fp.MulDivDown(errI128.Mag.Lo, p.AdjustSpeedWad, fp.WAD)
		if !ok {
			if errI128.IsNeg() {
				rEnd = p.MinRateAtTarget
			} else {
				rEnd = p.MaxRateAtTarget
			}
		} else {
			xProd := types_v2.Mul64(stepMag, dt)
			// If |x| > 45 WAD, exp clamps straight to min/max rate without overflow.
			if xProd.Cmp(types_v2.Mul64(45, fp.WAD)) > 0 {
				if errI128.IsNeg() {
					rEnd = p.MinRateAtTarget
				} else {
					rEnd = p.MaxRateAtTarget
				}
			} else {
				expFactor, expOk := fp.WExp(types_v2.I128FromU128(xProd, errI128.Neg))
				if !expOk {
					rEnd = p.MaxRateAtTarget
				} else {
					rawEnd, mulOk := fp.MulDivU128x64ToU64Floor(expFactor, rStart, fp.WAD)
					if !mulOk {
						rEnd = p.MaxRateAtTarget
					} else {
						rEnd = clampRate(rawEnd, p)
					}
				}
			}
		}
	}

	avgTarget := (rStart + rEnd) / 2
	g := curveMultiplier(errI128, p.CurveSteepness)
	avgBorrow, ok := fp.WMulDown(avgTarget, g)
	if !ok {
		avgBorrow = p.MaxRateAtTarget * 4
	}
	return avgBorrow, rEnd
}

// ComputeAccruedInterest computes compound borrow interest over dt (rounded DOWN to prevent
// per-block ceiling griefing) and protocol fee split, clamping dormant overflows safely.
func ComputeAccruedInterest(totalBorrowAssets uint64, borrowRatePerSecWad uint64, dt uint64, feeBps uint64) (interest uint64, feeAssets uint64, ok bool) {
	interest, feeAssets, _, ok = ComputeAccruedInterestWithRemainder(totalBorrowAssets, borrowRatePerSecWad, dt, feeBps, 0)
	return interest, feeAssets, ok
}

// ComputeAccruedInterestWithRemainder tracks sub-unit WAD interest remainders across
// zero-interest periods so LastUpdate can always advance without interest erosion or
// backdated compound bombs (CORE-C1).
func ComputeAccruedInterestWithRemainder(totalBorrowAssets, borrowRatePerSecWad, dt, feeBps, remWad uint64) (interest, feeAssets, nextRemWad uint64, ok bool) {
	if dt == 0 || totalBorrowAssets == 0 || borrowRatePerSecWad == 0 {
		return 0, 0, remWad, true
	}
	compoundU128, cOk := fp.WCompoundU128(borrowRatePerSecWad, dt)
	if !cOk {
		// Clamp extreme dormant rate*dt products rather than wedging market exits forever.
		interest = totalBorrowAssets
		nextRemWad = 0
	} else {
		num, okAdd := fp.AddU64(0, remWad)
		_ = okAdd
		// Exact numerator = compoundU128 * totalBorrowAssets + remWad
		// Compute step1 = compoundU128 * (totalBorrowAssets / WAD?) -> use MulDivU128x64Down is exact?
		// Since WCompoundU128 is uint128, use 192-bit helper indirectly via compoundU128:
		stepInt, mOk := fp.MulDivU128x64ToU64Floor(compoundU128, totalBorrowAssets, fp.WAD)
		if !mOk {
			interest = totalBorrowAssets
			nextRemWad = 0
		} else {
			// Remainder contribution: (compoundU128 * totalBorrowAssets) mod WAD
			// = compoundU128 * totalBorrowAssets - stepInt * WAD
			if compoundU128.Hi == 0 {
				full := types_v2.Mul64(compoundU128.Lo, totalBorrowAssets)
				if withRem, ov := full.Add(fp.U128From64(num)); !ov {
					q, rem := withRem.Div64(fp.WAD)
					if qU64, okQ := fp.U128ToU64(q); okQ {
						interest = qU64
						nextRemWad = rem
					} else {
						interest = totalBorrowAssets
						nextRemWad = 0
					}
				} else {
					interest = stepInt
					nextRemWad = remWad
				}
			} else {
				// Large rate*dt (> 2^64 WAD): stepInt is already huge; carry remWad untouched
				interest = stepInt
				nextRemWad = remWad
			}
		}
	}
	if feeBps > 0 && interest > 0 {
		feeAssets, ok = fp.MulDivDown(interest, feeBps, fp.BpsScale)
		if !ok {
			return 0, 0, nextRemWad, false
		}
	}
	return interest, feeAssets, nextRemWad, true
}

// ---------------------------------------------------------------- Collateral, Health & Liquidation

// CollateralValueInLoan converts collAmount (collDec) to loan asset units (loanDec),
// rounding DOWN to avoid inflating borrowing capacity.
func CollateralValueInLoan(collAmount, collUSD8, loanUSD8 uint64, collDec, loanDec uint8) (uint64, bool) {
	if collAmount == 0 {
		return 0, true
	}
	if collUSD8 == 0 || loanUSD8 == 0 {
		return 0, false
	}
	prod128 := types_v2.Mul64(collAmount, collUSD8)
	if loanDec == collDec {
		return fp.MulDivU128x64ToU64Floor(prod128, 1, loanUSD8)
	}
	if loanDec > collDec {
		scaleUp, ok := fp.Pow10(loanDec - collDec)
		if !ok {
			return 0, false
		}
		return fp.MulDivU128x64ToU64Floor(prod128, scaleUp, loanUSD8)
	}
	// collDec > loanDec: exact nested floor division floor(floor(prod128 / loanUSD8) / 10^(collDec - loanDec))
	scaleDown, ok := fp.Pow10(collDec - loanDec)
	if !ok {
		return 0, false
	}
	q1, _ := prod128.Div64(loanUSD8)
	q2, _ := q1.Div64(scaleDown)
	return fp.U128ToU64(q2)
}

// CollateralValueInLoanUp converts collAmount (collDec) to loan asset units (loanDec),
// rounding UP so Liquidation Mode A never under-prices seized collateral.
func CollateralValueInLoanUp(collAmount, collUSD8, loanUSD8 uint64, collDec, loanDec uint8) (uint64, bool) {
	if collAmount == 0 {
		return 0, true
	}
	if collUSD8 == 0 || loanUSD8 == 0 {
		return 0, false
	}
	prod128 := types_v2.Mul64(collAmount, collUSD8)
	if loanDec == collDec {
		return fp.MulDivU128x64ToU64Ceil(prod128, 1, loanUSD8)
	}
	if loanDec > collDec {
		scaleUp, ok := fp.Pow10(loanDec - collDec)
		if !ok {
			return 0, false
		}
		return fp.MulDivU128x64ToU64Ceil(prod128, scaleUp, loanUSD8)
	}
	// ceil(ceil(prod128 / loanUSD8) / scaleDown)
	scaleDown, ok := fp.Pow10(collDec - loanDec)
	if !ok {
		return 0, false
	}
	q1, rem1 := prod128.Div64(loanUSD8)
	if rem1 > 0 {
		var ov bool
		q1, ov = q1.Add(types_v2.U128{Lo: 1})
		if ov {
			return 0, false
		}
	}
	q2, rem2 := q1.Div64(scaleDown)
	if rem2 > 0 {
		var ov bool
		q2, ov = q2.Add(types_v2.U128{Lo: 1})
		if ov {
			return 0, false
		}
	}
	return fp.U128ToU64(q2)
}

func MaxBorrowable(collValueInLoan, lltvBps uint64) (uint64, bool) {
	return fp.MulDivDown(collValueInLoan, lltvBps, fp.BpsScale)
}

// HealthFactorWad returns B_max * WAD / B_cur (MaxUint64 if debt == 0).
func HealthFactorWad(collAmount, collUSD8, loanUSD8 uint64, collDec, loanDec uint8, lltvBps, totalBorrowAssets, totalBorrowShares, userBorrowShares uint64) (hfWad uint64, maxBorrow uint64, curBorrow uint64, ok bool) {
	if userBorrowShares == 0 {
		val, vOk := CollateralValueInLoan(collAmount, collUSD8, loanUSD8, collDec, loanDec)
		if !vOk {
			return fp.MaxUint64, 0, 0, false
		}
		mb, _ := MaxBorrowable(val, lltvBps)
		return fp.MaxUint64, mb, 0, true
	}
	val, vOk := CollateralValueInLoan(collAmount, collUSD8, loanUSD8, collDec, loanDec)
	if !vOk {
		return 0, 0, 0, false
	}
	mb, mOk := MaxBorrowable(val, lltvBps)
	var cb uint64
	var cOk bool
	if userBorrowShares == totalBorrowShares {
		cb, cOk = totalBorrowAssets, true
	} else {
		cb, cOk = ToAssetsUp(userBorrowShares, totalBorrowAssets, totalBorrowShares)
	}
	if !mOk || !cOk {
		return 0, 0, 0, false
	}
	if cb == 0 {
		return fp.MaxUint64, mb, 0, true
	}
	hf, hOk := fp.WDivDown(mb, cb)
	if !hOk {
		return fp.MaxUint64, mb, cb, true
	}
	return hf, mb, cb, true
}

// LiquidationIncentiveWad returns LIF(LLTV) = min(1.15e18, WAD / (1 - 0.30*(1 - LLTV))).
func LiquidationIncentiveWad(lltvBps uint64) uint64 {
	if lltvBps >= types.MaxLLTVBps {
		lltvBps = types.MaxLLTVBps
	}
	// denom = 1_000_000 - 30 * (10000 - lltvBps)
	denom := uint64(1_000_000) - 30*(fp.BpsScale-lltvBps)
	lif, ok := fp.MulDivDown(fp.WAD, 1_000_000, denom)
	if !ok || lif > MaxLifWad {
		return MaxLifWad
	}
	if lif < fp.WAD {
		return fp.WAD
	}
	return lif
}

// QuoteSeizeFromRepay converts repaid loan assets into total seized collateral (keeper + protocol reserve)
// using Dynamic LIF, rounding strictly DOWN in favor of the borrower/protocol (MED-03 fix).
func QuoteSeizeFromRepay(repaidAssets, collUSD8, loanUSD8 uint64, collDec, loanDec uint8, lltvBps uint64) (seizedTotalColl uint64, ok bool) {
	if repaidAssets == 0 {
		return 0, true
	}
	if collUSD8 == 0 || loanUSD8 == 0 {
		return 0, false
	}
	lifWad := LiquidationIncentiveWad(lltvBps)
	// Base scaled numerator before collUSD8 division: floor(repaidAssets * lifWad * loanUSD8 / WAD)
	numUSD128, okM := fp.MulDivU128x64Down(types_v2.Mul64(repaidAssets, lifWad), loanUSD8, fp.WAD)
	if !okM {
		return 0, false
	}
	if collDec == loanDec {
		return fp.MulDivU128x64ToU64Floor(numUSD128, 1, collUSD8)
	}
	if collDec > loanDec {
		scale, okP := fp.Pow10(collDec - loanDec)
		if !okP {
			return 0, false
		}
		return fp.MulDivU128x64ToU64Floor(numUSD128, scale, collUSD8)
	}
	scale, okP := fp.Pow10(loanDec - collDec)
	if !okP {
		return 0, false
	}
	// Preserve nested floor identity: floor(floor(x / collUSD8) / scale) == floor(x / (collUSD8 * scale))
	step1, ok1 := fp.MulDivU128x64Down(numUSD128, 1, collUSD8)
	if !ok1 {
		return 0, false
	}
	return fp.MulDivU128x64ToU64Floor(step1, 1, scale)
}

// SplitLiquidationBonus computes how much of repaidAssets goes to protocol InsuranceReserve
// (20% of the LIF bonus portion in loan asset terms, rounded down).
func SplitLiquidationBonus(repaidAssets uint64, lltvBps uint64) uint64 {
	lifWad := LiquidationIncentiveWad(lltvBps)
	if lifWad <= fp.WAD || repaidAssets == 0 {
		return 0
	}
	bonusWad := lifWad - fp.WAD
	bonusLoan, ok := fp.MulDivDown(repaidAssets, bonusWad, fp.WAD)
	if !ok {
		return 0
	}
	reserveCut, ok := fp.MulDivDown(bonusLoan, LiquidationProtocolBp, fp.BpsScale)
	if !ok {
		return 0
	}
	return reserveCut
}

// ---------------------------------------------------------------- Curated Vault Dual Fees

// ComputeVaultFees calculates Management Fee (annualized TVL) + Performance Fee (strictly on positive net yield).
func ComputeVaultFees(totalAssetsNow, totalAssetsRef uint64, dt uint64, mgmtFeeBps, perfFeeBps uint64) (mgmtAssets, perfAssets uint64) {
	if totalAssetsNow == 0 || dt == 0 {
		return 0, 0
	}
	if mgmtFeeBps > 0 {
		mProd := types_v2.Mul64(totalAssetsNow, mgmtFeeBps)
		if m, ok := fp.MulDivU128x64ToU64Floor(mProd, dt, fp.BpsScale*fp.SecPerYear); ok {
			mgmtAssets = m
		}
	}
	refPlusMgmt, okRef := fp.AddU64(totalAssetsRef, mgmtAssets)
	if perfFeeBps > 0 && okRef && totalAssetsNow > refPlusMgmt {
		netYield := totalAssetsNow - refPlusMgmt
		if p, ok := fp.MulDivDown(netYield, perfFeeBps, fp.BpsScale); ok {
			perfAssets = p
		}
	}
	totFee, okTot := fp.AddU64(mgmtAssets, perfAssets)
	// Safety cap: total fee can never exceed totalAssetsNow
	if !okTot || totFee > totalAssetsNow {
		return 0, 0
	}
	return mgmtAssets, perfAssets
}
