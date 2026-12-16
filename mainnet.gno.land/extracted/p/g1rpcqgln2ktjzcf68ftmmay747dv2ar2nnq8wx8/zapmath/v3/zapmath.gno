// Package zapmath holds the deterministic integer math behind a single-token
// zap into a concentrated-liquidity position: how many ticks a price ratio
// spans, which aligned tick range a percentage band covers, and how much of
// the input token to swap so the remainder and the swap output fit the range's
// token ratio.
//
// Everything is integer arithmetic on GnoSwap's Q64.96 fixed point. Nothing
// here reads chain state, so every result is reproducible from its inputs.
package zapmath

import (
	gnsmath "gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"
)

const (
	// MinTick and MaxTick bound GnoSwap ticks (Uniswap v3 compatible).
	MinTick int32 = -887272
	MaxTick int32 = 887272

	// FeeDenominator is the pips denominator: 3000 pips = 0.30%.
	FeeDenominator uint64 = 1_000_000

	// BpsDenominator is the basis-point denominator: 100 bps = 1%.
	BpsDenominator uint64 = 10_000

	// MaxRangeBps caps a symmetric band. The lower edge P*(1-r) must stay
	// positive, so r must be below 100%.
	MaxRangeBps uint64 = 9_900
)

// q96 is 2^96, the Q64.96 scale.
var q96 = u256.NewUint(1).Lsh(u256.NewUint(1), 96)

// referenceLiquidity is the liquidity used to read a range's token ratio.
// Any positive value gives the same ratio; a large one keeps rounding small.
var referenceLiquidity = u256.MustFromDecimal("1000000000000000000")

// priceX96AtTick returns 1.0001^tick scaled by 2^96, floored.
func priceX96AtTick(tick int32) *u256.Uint {
	sqrtRatio := gnsmath.TickMathGetSqrtRatioAtTick(tick)
	return u256.MulDiv(sqrtRatio, sqrtRatio, q96)
}

// TickDeltaForRatio returns the smallest d >= 0 with 1.0001^d >= num/den.
// It panics unless num >= den > 0. The result is at most MaxTick.
func TickDeltaForRatio(num, den uint64) int32 {
	if den == 0 || num < den {
		panic("zapmath: ratio must be >= 1")
	}
	// target = num/den scaled by 2^96, rounded up so the found tick reaches it.
	target := u256.MulDivRoundingUp(u256.NewUint(num), q96, u256.NewUint(den))

	// Bracket the answer analytically so the binary search needs few steps.
	// With x = num/den - 1 and d = ln(1+x)/ln(1.0001):
	//   x/(1+x) <= ln(1+x) <= x  and  1/ln(1.0001) is in (10000.49, 10000.51),
	// so 10000*x/(1+x) <= d <= 10000.51*x. The bounds are widened by one tick
	// and clamped; the binary search below stays exact either way.
	lo, hi := int32(0), MaxTick
	excess := u256.NewUint(num - den)
	// floor(10000 * x/(1+x)) = floor(10000*(num-den)/num), minus one tick
	lower := u256.MulDiv(excess, u256.NewUint(10_000), u256.NewUint(num))
	if lower.IsUint64() && lower.Uint64() < uint64(MaxTick) {
		l := int32(lower.Uint64())
		if l > 0 {
			l--
		}
		lo = l
	}
	// ceil(10001 * x) + 1 = ceil(10001*(num-den)/den) + 1
	upper := u256.MulDivRoundingUp(excess, u256.NewUint(10_001), u256.NewUint(den))
	if upper.IsUint64() && upper.Uint64()+1 < uint64(MaxTick) {
		hi = int32(upper.Uint64() + 1)
	}
	if priceX96AtTick(hi).Lt(target) {
		if hi == MaxTick {
			return MaxTick
		}
		hi = MaxTick // bracket was off; fall back to the full search
	}
	for lo < hi {
		mid := lo + (hi-lo)/2
		if priceX96AtTick(mid).Gte(target) {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	return lo
}

// floorToSpacing rounds tick down to a multiple of spacing (towards -inf).
func floorToSpacing(tick, spacing int32) int32 {
	q := tick / spacing
	if tick%spacing != 0 && tick < 0 {
		q--
	}
	return q * spacing
}

// ceilToSpacing rounds tick up to a multiple of spacing (towards +inf).
func ceilToSpacing(tick, spacing int32) int32 {
	q := tick / spacing
	if tick%spacing != 0 && tick > 0 {
		q++
	}
	return q * spacing
}

// FullRange returns the widest tick range usable with spacing.
func FullRange(spacing int32) (int32, int32) {
	if spacing <= 0 {
		panic("zapmath: tick spacing must be positive")
	}
	return ceilToSpacing(MinTick, spacing), floorToSpacing(MaxTick, spacing)
}

// RangeTicks returns the aligned range covering prices P*(1-r) to P*(1+r)
// around the current tick, where r = rangeBps/10000. rangeBps == 0 means the
// full range. The lower tick is rounded down and the upper tick up, so the
// range never ends up narrower than asked, and it always contains the
// current tick.
func RangeTicks(currentTick, spacing int32, rangeBps uint64) (int32, int32) {
	if spacing <= 0 {
		panic("zapmath: tick spacing must be positive")
	}
	if currentTick < MinTick || currentTick > MaxTick {
		panic("zapmath: current tick out of bounds")
	}
	minAligned, maxAligned := FullRange(spacing)
	if rangeBps == 0 {
		return minAligned, maxAligned
	}
	if rangeBps > MaxRangeBps {
		panic("zapmath: range above 99%")
	}

	up := TickDeltaForRatio(BpsDenominator+rangeBps, BpsDenominator)
	// 1.0001^-d <= 1-r  <=>  1.0001^d >= 1/(1-r)
	down := TickDeltaForRatio(BpsDenominator, BpsDenominator-rangeBps)

	lower := floorToSpacing(clampTick(currentTick-down), spacing)
	upper := ceilToSpacing(clampTick(currentTick+up), spacing)

	if lower < minAligned {
		lower = minAligned
	}
	if upper > maxAligned {
		upper = maxAligned
	}
	if lower >= upper {
		// Only possible when spacing exceeds the band at the bounds.
		upper = lower + spacing
		if upper > maxAligned {
			lower, upper = maxAligned-spacing, maxAligned
		}
	}
	return lower, upper
}

func clampTick(t int32) int32 {
	if t < MinTick {
		return MinTick
	}
	if t > MaxTick {
		return MaxTick
	}
	return t
}

// RangeValues returns what one reference unit of liquidity holds in the range
// [sqrtLower, sqrtUpper] at sqrtPrice, both valued in token1: v0 is the
// token0 part converted at the current price, v1 the token1 part.
func RangeValues(sqrtPrice, sqrtLower, sqrtUpper *u256.Uint) (*u256.Uint, *u256.Uint) {
	if !sqrtLower.Lt(sqrtUpper) {
		panic("zapmath: lower sqrt price must be below upper")
	}
	a0, a1 := gnsmath.GetAmountsForLiquidity(sqrtPrice, sqrtLower, sqrtUpper, referenceLiquidity)
	// token0 -> token1 at price P = sqrtPrice^2 / 2^192
	v0 := u256.MulDiv(u256.MulDiv(a0, sqrtPrice, q96), sqrtPrice, q96)
	return v0, a1
}

// SwapAmount returns how much of amountIn to swap into the other token so the
// unswapped remainder and the swap output match the range's token ratio.
//
// zeroForOne is true when the input is token0. feePips is the total fee taken
// from the swap (pool fee plus router fee, in pips of 1,000,000).
//
// With values in token1 terms (v0 for the token0 side, v1 for the token1
// side) and f the fee fraction:
//
//	input token0 X: s = X*v1 / (v1 + v0*(1-f))
//	input token1 Y: s = Y*v0 / (v0 + v1*(1-f))
//
// Price impact is not modelled; the caller refunds whatever the position
// does not take.
func SwapAmount(sqrtPrice, sqrtLower, sqrtUpper *u256.Uint, amountIn int64, zeroForOne bool, feePips uint64) int64 {
	if amountIn <= 0 {
		panic("zapmath: amountIn must be positive")
	}
	if feePips >= FeeDenominator {
		panic("zapmath: fee must be below 100%")
	}
	v0, v1 := RangeValues(sqrtPrice, sqrtLower, sqrtUpper)

	keep := u256.NewUint(FeeDenominator - feePips)
	denomFee := u256.NewUint(FeeDenominator)
	in := u256.NewUint(uint64(amountIn))

	var numerSide, keepSide *u256.Uint
	if zeroForOne {
		numerSide, keepSide = v1, v0
	} else {
		numerSide, keepSide = v0, v1
	}
	if numerSide.IsZero() {
		return 0 // range needs none of the other token
	}
	if keepSide.IsZero() {
		return amountIn // range needs only the other token
	}

	// s = in * numerSide * 1e6 / (numerSide*1e6 + keepSide*(1e6-f))
	numer := new(u256.Uint).Mul(numerSide, denomFee)
	denom := new(u256.Uint).Add(numer, new(u256.Uint).Mul(keepSide, keep))
	s := u256.MulDiv(in, numer, denom)
	return int64(s.Uint64())
}

// SwapAmountPair is SwapAmount for an input of both tokens, e.g. a position
// being moved to a new range. It returns how much to swap and in which
// direction (zeroForOne: sell token0) so that the holdings after the swap
// match the range's token ratio.
//
// With x = amount0 valued in token1 at the current price, y = amount1, the
// range's values v0, v1 and f the fee fraction:
//
//	v1*x > v0*y: sell token0 worth w = (v1*x - v0*y) / (v1 + v0*(1-f))
//	otherwise:   sell token1      t = (v0*y - v1*x) / (v0 + v1*(1-f))
//
// With amount1 = 0 this is SwapAmount for a token0 input, and likewise for
// token1. Price impact is not modelled.
func SwapAmountPair(sqrtPrice, sqrtLower, sqrtUpper *u256.Uint, amount0, amount1 int64, feePips uint64) (int64, bool) {
	if amount0 < 0 || amount1 < 0 {
		panic("zapmath: amounts must not be negative")
	}
	if feePips >= FeeDenominator {
		panic("zapmath: fee must be below 100%")
	}
	if amount0 == 0 && amount1 == 0 {
		return 0, false
	}
	v0, v1 := RangeValues(sqrtPrice, sqrtLower, sqrtUpper)
	x := u256.MulDiv(u256.MulDiv(u256.NewUint(uint64(amount0)), sqrtPrice, q96), sqrtPrice, q96)
	y := u256.NewUint(uint64(amount1))

	lhs := new(u256.Uint).Mul(v1, x) // excess token0 value, scaled
	rhs := new(u256.Uint).Mul(v0, y) // excess token1 value, scaled
	fee := u256.NewUint(FeeDenominator)
	keep := u256.NewUint(FeeDenominator - feePips)

	if lhs.Gt(rhs) {
		diff := new(u256.Uint).Sub(lhs, rhs)
		denom := new(u256.Uint).Add(new(u256.Uint).Mul(v1, fee), new(u256.Uint).Mul(v0, keep))
		w := u256.MulDiv(diff, fee, denom) // token1 terms
		// back to token0 at the same price
		s := u256.MulDiv(u256.MulDiv(w, q96, sqrtPrice), q96, sqrtPrice)
		return capAmount(s, amount0), true
	}
	diff := new(u256.Uint).Sub(rhs, lhs)
	if diff.IsZero() {
		return 0, false
	}
	denom := new(u256.Uint).Add(new(u256.Uint).Mul(v0, fee), new(u256.Uint).Mul(v1, keep))
	t := u256.MulDiv(diff, fee, denom)
	return capAmount(t, amount1), false
}

// capAmount converts v to int64, at most limit.
func capAmount(v *u256.Uint, limit int64) int64 {
	if !v.IsUint64() || v.Uint64() > uint64(limit) {
		return limit
	}
	return int64(v.Uint64())
}

// QuoteOut estimates the output of swapping amountIn at sqrtPrice with
// feePips taken, ignoring price impact. It is used to bound a swap's minimum
// output against the price the user saw.
func QuoteOut(sqrtPrice *u256.Uint, amountIn int64, zeroForOne bool, feePips uint64) int64 {
	if amountIn <= 0 {
		return 0
	}
	if feePips >= FeeDenominator {
		panic("zapmath: fee must be below 100%")
	}
	netIn := u256.MulDiv(u256.NewUint(uint64(amountIn)), u256.NewUint(FeeDenominator-feePips), u256.NewUint(FeeDenominator))
	var out *u256.Uint
	if zeroForOne {
		// token1 = token0 * sqrtP^2 / 2^192
		out = u256.MulDiv(u256.MulDiv(netIn, sqrtPrice, q96), sqrtPrice, q96)
	} else {
		// token0 = token1 * 2^192 / sqrtP^2
		out = u256.MulDiv(u256.MulDiv(netIn, q96, sqrtPrice), q96, sqrtPrice)
	}
	if !out.IsUint64() || out.Uint64() > uint64(maxInt64) {
		panic("zapmath: quote overflows int64")
	}
	return int64(out.Uint64())
}

const maxInt64 = int64(^uint64(0) >> 1)

// ApplySlippage returns amount reduced by slippageBps, rounded down.
func ApplySlippage(amount int64, slippageBps uint64) int64 {
	if amount <= 0 {
		return 0
	}
	if slippageBps > BpsDenominator {
		panic("zapmath: slippage above 100%")
	}
	r := u256.MulDiv(u256.NewUint(uint64(amount)), u256.NewUint(BpsDenominator-slippageBps), u256.NewUint(BpsDenominator))
	return int64(r.Uint64())
}

// AbsDiff returns |a-b| for ticks.
func AbsDiff(a, b int32) int64 {
	d := int64(a) - int64(b)
	if d < 0 {
		return -d
	}
	return d
}
