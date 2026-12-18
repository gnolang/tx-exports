// Package router holds the pure math that the Gaze routers use to split an
// order between the vault, the AMM, and a mint.
//
// MergeSwap plans the AMM leg of a sale for r/gaze/router and
// r/gaze/pmrouter: the swap that merges the most pairs with the shares it
// leaves unswapped, by the pool's own quote and price impact rule. It starts
// its search at CalcSwapAmountForMerge, the quadratic solver of PMHookRouter,
// which returns how many shares to swap so that the remaining shares merge
// with the AMM output, before the pool rounds the fee and the output. Every
// overflow guard of the Solidity assembly is preserved and returns zero
// instead of reverting.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// The economic design is theirs; the Gno adaptation is described in
// docs/PORTING.md. See README.md for the credit.
package router

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
)

// CalcSwapAmountForMerge solves for the AMM swap size that maximizes the
// collateral a seller receives.
//
// The quadratic comes from merging the unsold shares with the shares bought by
// the swap: a * x^2 + b * x + c = 0 with
//
//	a = 10000 - feeBps
//	b = rIn * 10000 + (10000 - feeBps) * (rOut - sharesIn)
//	c = -(sharesIn * rIn * 10000)
//
// and the positive root is x = (-b + sqrt(b^2 - 4ac)) / (2a).
func CalcSwapAmountForMerge(sharesIn, rIn, rOut *uint256.Uint, feeBps int64) *uint256.Uint {
	if sharesIn.IsZero() || rIn.IsZero() || rOut.IsZero() || feeBps < 0 || feeBps >= math.BPS {
		return uint256.Zero()
	}
	fm := math.I64(math.BPS - feeBps)

	// Guard 1: rIn * 10000 must fit in 256 bits.
	rIn10k, overflow := math.MulGuard(rIn, math.I64(math.BPS))
	if overflow {
		return uint256.Zero()
	}

	// b = rIn10k + fm * (rOut - sharesIn), possibly negative.
	bPositive := true
	var b *uint256.Uint
	if rOut.Gt(sharesIn) {
		delta, ovf := math.MulGuard(fm, math.Sub(rOut, sharesIn))
		if ovf {
			return uint256.Zero()
		}
		b, overflow = new(uint256.Uint).AddOverflow(rIn10k, delta)
		if overflow {
			return uint256.Zero()
		}
	} else {
		diff := math.Sub(sharesIn, rOut)
		// Guard 2: fm * diff must fit in 256 bits.
		fmDiff, ovf := math.MulGuard(fm, diff)
		if ovf {
			return uint256.Zero()
		}
		if fmDiff.Gt(rIn10k) {
			b = math.Sub(fmDiff, rIn10k)
			bPositive = false
		} else {
			b = math.Sub(rIn10k, fmDiff)
		}
	}

	// Guard 3: sharesIn * rIn10k must fit in 256 bits.
	absC, ovf := math.MulGuard(sharesIn, rIn10k)
	if ovf {
		return uint256.Zero()
	}

	// Guard 4: b^2 must fit in 256 bits.
	bSquared, ovf := math.MulGuard(b, b)
	if ovf {
		return uint256.Zero()
	}

	// Guard 5: fm * |c| must fit in 256 bits.
	fmAbsC, ovf := math.MulGuard(fm, absC)
	if ovf {
		return uint256.Zero()
	}

	// Guard 6: 4 * fm * |c| must fit in 256 bits.
	maxQuarter := new(uint256.Uint).Rsh(new(uint256.Uint).SetAllOne(), 2)
	if fmAbsC.Gt(maxQuarter) {
		return uint256.Zero()
	}
	fourAC := new(uint256.Uint).Lsh(fmAbsC, 2)

	// Guard 7: b^2 + 4ac must not overflow.
	discriminant, overflow := new(uint256.Uint).AddOverflow(bSquared, fourAC)
	if overflow {
		return uint256.Zero()
	}

	sqrtD := math.Sqrt(discriminant)

	var numerator *uint256.Uint
	if bPositive {
		if !sqrtD.Gt(b) {
			numerator = uint256.Zero()
		} else {
			numerator = math.Sub(sqrtD, b)
		}
	} else {
		numerator = math.Add(sqrtD, b)
	}

	denominator := new(uint256.Uint).Lsh(fm, 1)
	if denominator.IsZero() {
		return uint256.Zero()
	}
	result := math.Div(numerator, denominator)
	if result.Gt(sharesIn) {
		return sharesIn.Clone()
	}
	return result
}

// CollateralFromMerge returns the collateral obtained by merging the shares that
// remain after the swap with the AMM output.
func CollateralFromMerge(sharesIn, swapAmount, amountOut *uint256.Uint) *uint256.Uint {
	remaining := math.Sub(sharesIn, swapAmount)
	if amountOut.Lt(remaining) {
		return amountOut.Clone()
	}
	return remaining.Clone()
}

// OptimalSplit reports the swap size, the merged collateral, and whether the AMM
// leg is worth executing at all.
func OptimalSplit(sharesIn, rIn, rOut *uint256.Uint, feeBps int64) (*uint256.Uint, *uint256.Uint) {
	swapAmount := CalcSwapAmountForMerge(sharesIn, rIn, rOut, feeBps)
	if swapAmount.IsZero() {
		return swapAmount, uint256.Zero()
	}
	amountOut := feehookAmountOut(swapAmount, rIn, rOut, feeBps)
	if amountOut.IsZero() {
		return uint256.Zero(), uint256.Zero()
	}
	return swapAmount, amountOut
}

// feehookAmountOut duplicates the constant product quote locally so the router
// package has no dependency on the pool package.
func feehookAmountOut(amountIn, rIn, rOut *uint256.Uint, feeBps int64) *uint256.Uint {
	if amountIn.IsZero() || feeBps < 0 || feeBps >= math.BPS {
		return uint256.Zero()
	}
	inWithFee := math.MulDiv(amountIn, math.I64(math.BPS-feeBps), math.I64(math.BPS))
	return math.Div(math.Mul(inWithFee, rOut), math.Add(rIn, inWithFee))
}

// VaultQuote prices a vault fill. The vault holds shares of one side and pays
// collateral at the posted spread price.
func VaultQuote(collateralIn, priceBps *uint256.Uint) *uint256.Uint {
	if priceBps.IsZero() || priceBps.Gt(math.I64(math.BPS)) {
		return uint256.Zero()
	}
	return math.MulDiv(collateralIn, math.I64(math.BPS), priceBps)
}
