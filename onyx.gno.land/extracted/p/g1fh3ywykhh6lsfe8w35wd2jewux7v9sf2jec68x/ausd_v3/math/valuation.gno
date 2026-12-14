// Package math implements the aUSD core protocol mathematics as pure,
// deterministic integer functions (zero floating point):
//
//   - collateral valuation, ICR / TCR, MCR collateral bounds      (valuation.gno)
//   - interest accrual, borrow index, 7-day rate-change fee, fee split (interest.gno)
//   - Liquity-V2-style O(1) Stability Pool P / S / B / Epoch / Scale  (stability_pool.gno)
//   - Debt redistribution accumulators L_Coll / L_Debt             (redistribution.gno)
//   - Redemption base-rate exponential decay (12h half-life) & fees (redemption.gno)
//
// Rounding rule (TECHNICAL_SPEC §2.3): values paid OUT to users (collateral value,
// gains, compounded deposits) round DOWN; obligations (debt, interest, fees,
// collateral required to meet MCR) round UP.
package math

import (
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/fp"
)

// MaxICR is returned as the collateral ratio of a debt-free position.
const MaxICR uint64 = ^uint64(0)

// CollValueUsd8 returns floor(coll * priceUsd8 / 10^collDec) as an exact U128.
func CollValueUsd8(coll, priceUsd8 uint64, collDec uint8) types_v2.U128 {
	prod := types_v2.Mul64(coll, priceUsd8)
	return fp.DivPow10U128(prod, collDec, false)
}

// CollValueUsd8U64 is CollValueUsd8 narrowed to uint64 (ok=false if it does not fit).
func CollValueUsd8U64(coll, priceUsd8 uint64, collDec uint8) (uint64, bool) {
	return fp.U128ToU64(CollValueUsd8(coll, priceUsd8, collDec))
}

// CRFromValueBps computes floor(collValueUsd8 * BpsScale / (debtAusd * UsdToAusdFactor))
// = floor(collValueUsd8 * 100 / debtAusd). Saturates at MaxICR; debt == 0 -> MaxICR.
func CRFromValueBps(collValueUsd8 types_v2.U128, debtAusd uint64) uint64 {
	if debtAusd == 0 {
		return MaxICR
	}
	// BpsScale / UsdToAusdFactor == 100 exactly.
	q, ok := fp.MulDivU128x64Floor(collValueUsd8, fp.BpsScale/fp.UsdToAusdFactor, debtAusd)
	if !ok || q.Hi != 0 {
		return MaxICR
	}
	return q.Lo
}

// ICRBps returns the individual collateral ratio in bps (15000 = 150%), floored.
func ICRBps(coll, priceUsd8 uint64, collDec uint8, totalDebtAusd uint64) uint64 {
	return CRFromValueBps(CollValueUsd8(coll, priceUsd8, collDec), totalDebtAusd)
}

// TCRBps returns the branch total collateral ratio in bps, floored.
func TCRBps(totalColl, priceUsd8 uint64, collDec uint8, totalDebtAusd uint64) uint64 {
	return CRFromValueBps(CollValueUsd8(totalColl, priceUsd8, collDec), totalDebtAusd)
}

// MeetsCR reports whether crBps >= thresholdBps.
func MeetsCR(crBps, thresholdBps uint64) bool {
	return crBps >= thresholdBps
}

// MaxDebtForCollateral returns the largest debt (aUSD 1e6) keeping ICR >= mcrBps (floored).
func MaxDebtForCollateral(coll, priceUsd8 uint64, collDec uint8, mcrBps uint64) uint64 {
	if mcrBps == 0 {
		return fp.MaxUint64
	}
	v := CollValueUsd8(coll, priceUsd8, collDec)
	q, ok := fp.MulDivU128x64Floor(v, fp.BpsScale/fp.UsdToAusdFactor, mcrBps)
	if !ok || q.Hi != 0 {
		return fp.MaxUint64
	}
	return q.Lo
}

// MinCollateralForDebt returns the smallest collateral amount (collDec units) such that
// ICRBps(coll, price, collDec, debt) >= mcrBps (rounded UP). ok=false on overflow / zero price.
func MinCollateralForDebt(debtAusd, priceUsd8 uint64, collDec uint8, mcrBps uint64) (uint64, bool) {
	if priceUsd8 == 0 {
		return 0, false
	}
	if debtAusd == 0 || mcrBps == 0 {
		return 0, true
	}
	// needV = ceil(debt * mcr / 100)  (Usd8 value required)
	needV, ok := fp.MulDiv64Ceil(debtAusd, mcrBps, fp.BpsScale/fp.UsdToAusdFactor)
	if !ok {
		return 0, false
	}
	// coll = ceil(needV * 10^collDec / price)
	num := fp.U128From64(needV)
	rem := collDec
	for rem > 0 {
		step := rem
		if step > fp.MaxPow10Exp {
			step = fp.MaxPow10Exp
		}
		p, _ := fp.Pow10(step)
		num, ok = fp.MulU128x64(num, p)
		if !ok {
			return 0, false
		}
		rem -= step
	}
	q, ok := fp.MulDivU128x64Ceil(num, 1, priceUsd8)
	if !ok {
		return 0, false
	}
	return fp.U128ToU64(q)
}

// AusdToCollateral converts an aUSD (1e6) amount into collateral units at priceUsd8:
// ausd * 100 * 10^collDec / price. roundUp=false for payouts (redemption / liquidation
// collateral sent out), roundUp=true for obligations.
func AusdToCollateral(ausd, priceUsd8 uint64, collDec uint8, roundUp bool) (uint64, bool) {
	if priceUsd8 == 0 {
		return 0, false
	}
	if ausd == 0 {
		return 0, true
	}
	num := types_v2.Mul64(ausd, fp.UsdToAusdFactor)
	rem := collDec
	ok := true
	for rem > 0 {
		step := rem
		if step > fp.MaxPow10Exp {
			step = fp.MaxPow10Exp
		}
		p, _ := fp.Pow10(step)
		num, ok = fp.MulU128x64(num, p)
		if !ok {
			return 0, false
		}
		rem -= step
	}
	var q types_v2.U128
	if roundUp {
		q, ok = fp.MulDivU128x64Ceil(num, 1, priceUsd8)
	} else {
		q, ok = fp.MulDivU128x64Floor(num, 1, priceUsd8)
	}
	if !ok {
		return 0, false
	}
	return fp.U128ToU64(q)
}
