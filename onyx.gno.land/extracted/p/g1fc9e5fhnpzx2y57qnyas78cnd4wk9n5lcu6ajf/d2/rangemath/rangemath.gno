// Package rangemath holds the pure math Range Keeper uses to look after a
// concentrated-liquidity position on GnoSwap: where the price sits against a
// range, which new range to choose, how much of which token to swap so the
// tokens fit that range, and the least a swap may return.
//
// It uses GnoSwap's own tick math (gnsmath) so every number here matches what
// the pool will compute.
package rangemath

import (
	"errors"

	"gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"
)

const (
	// MinTick and MaxTick bound every tick a GnoSwap pool accepts.
	MinTick int32 = -887272
	MaxTick int32 = 887272

	// FeeUnit is the denominator GnoSwap uses for fees: 3000 means 0.3%.
	FeeUnit uint64 = 1_000_000

	// BpsUnit is the denominator for basis points: 100 means 1%.
	BpsUnit uint64 = 10_000
)

var (
	ErrBadSpacing = errors.New("rangemath: tick spacing must be positive")
	ErrBadWidth   = errors.New("rangemath: width must be positive")
	ErrBadTick    = errors.New("rangemath: tick out of bounds")
)

// Side says where a price is relative to a range.
type Side int

const (
	Below  Side = -1 // price under the lower tick: the position holds only token0
	Inside Side = 0  // lower <= tick < upper: the position earns fees
	Above  Side = 1  // price at or over the upper tick: the position holds only token1
)

// String returns "below", "inside" or "above".
func (s Side) String() string {
	switch s {
	case Below:
		return "below"
	case Above:
		return "above"
	}
	return "inside"
}

// SideOf reports where tick sits relative to [lower, upper). A GnoSwap
// position earns fees only while lower <= tick < upper.
func SideOf(tick, lower, upper int32) Side {
	if tick < lower {
		return Below
	}
	if tick >= upper {
		return Above
	}
	return Inside
}

// Floor rounds tick down to a multiple of spacing (toward minus infinity).
func Floor(tick, spacing int32) int32 {
	q := tick / spacing
	if tick%spacing != 0 && tick < 0 {
		q--
	}
	return q * spacing
}

// Ceil rounds tick up to a multiple of spacing (toward plus infinity).
func Ceil(tick, spacing int32) int32 {
	f := Floor(tick, spacing)
	if f == tick {
		return f
	}
	return f + spacing
}

// UsableBounds returns the lowest and highest ticks a pool with this spacing
// lets a position use.
func UsableBounds(spacing int32) (int32, int32) {
	return Ceil(MinTick, spacing), Floor(MaxTick, spacing)
}

// Centered returns a range about width ticks wide around tick. Both ends are
// multiples of spacing, the width is rounded to a whole number of spacings (at
// least one), and the result always contains tick: lower <= tick < upper.
func Centered(tick, width, spacing int32) (int32, int32, error) {
	if spacing <= 0 {
		return 0, 0, ErrBadSpacing
	}
	if width <= 0 {
		return 0, 0, ErrBadWidth
	}
	if tick < MinTick || tick > MaxTick {
		return 0, 0, ErrBadTick
	}
	minUsable, maxUsable := UsableBounds(spacing)

	steps := (int64(width) + int64(spacing)/2) / int64(spacing)
	if steps < 1 {
		steps = 1
	}
	maxSteps := (int64(maxUsable) - int64(minUsable)) / int64(spacing)
	if steps > maxSteps {
		steps = maxSteps
	}
	span := int32(steps) * spacing

	// Round the lower edge to the nearest usable tick, so the range's middle
	// is at most half a spacing from the price.
	lower := Floor(tick-span/2+spacing/2, spacing)
	upper := lower + span
	if upper <= tick {
		lower += spacing
		upper += spacing
	}
	if lower > tick {
		lower -= spacing
		upper -= spacing
	}
	if lower < minUsable {
		lower = minUsable
		upper = lower + span
	}
	if upper > maxUsable {
		upper = maxUsable
		lower = upper - span
	}
	return lower, upper, nil
}

// TicksApart returns |a - b|. One tick is a 0.01% price move, so this is
// also the gap between two prices in basis points (close enough for small
// gaps).
func TicksApart(a, b int32) int64 {
	d := int64(a) - int64(b)
	if d < 0 {
		return -d
	}
	return d
}

// PriceX96 turns a Q64.96 square-root price into a Q96 price of token0 in
// token1.
func PriceX96(sqrtPriceX96 *u256.Uint) *u256.Uint {
	return u256.MulDiv(sqrtPriceX96, sqrtPriceX96, q96())
}

// ValueInToken1 returns what amount0 of token0 is worth in token1 at a price.
func ValueInToken1(amount0, sqrtPriceX96 *u256.Uint) *u256.Uint {
	return u256.MulDiv(amount0, PriceX96(sqrtPriceX96), q96())
}

// SwapPlan says which token to sell, and how much, so the tokens left fit a
// range at the current price.
type SwapPlan struct {
	ZeroForOne bool       // true: sell token0 for token1; false: sell token1 for token0
	AmountIn   *u256.Uint // how much of the sold token; zero means no swap
}

// PlanSwap works out the single swap that leaves amount0 and amount1 in the
// proportion a position on [lower, upper) needs. feePPM is the total fee the
// swap pays, in millionths (pool fee plus router fee).
//
// liquidity is the pool liquidity the swap will trade against. When it is
// given, the plan accounts for the swap's own price impact: it finds, by
// bisection, the amount after which the tokens fit the range at the price the
// swap itself leaves behind. This assumes the swap stays within the liquidity
// active at the current price, as most rebalancing swaps do. A nil or zero
// liquidity plans as if the price did not move.
//
// A little of one token may still be left over; callers return it to the
// owner.
func PlanSwap(sqrtPriceX96 *u256.Uint, lower, upper int32, amount0, amount1 *u256.Uint, feePPM uint64, liquidity *u256.Uint) SwapPlan {
	plan := planAtPrice(sqrtPriceX96, lower, upper, amount0, amount1, feePPM)
	if liquidity == nil || liquidity.IsZero() || plan.AmountIn.IsZero() {
		return plan
	}
	sa := gnsmath.TickMathGetSqrtRatioAtTick(lower)
	sb := gnsmath.TickMathGetSqrtRatioAtTick(upper)
	if sqrtPriceX96.Lte(sa) || sqrtPriceX96.Gte(sb) {
		return plan // the range wants one token only: sell all of the other
	}

	held := amount0
	if !plan.ZeroForOne {
		held = amount1
	}
	// leftOver(x) > 0 means selling x still leaves too much of the sold token.
	// It falls as x grows, so bisection finds where it crosses zero.
	lo := u256.Zero()
	hi := held.Clone()
	// Stop at 1/16384 of the held amount: closer than that changes the
	// leftover by well under a basis point, and every step costs gas.
	enough := u256.Zero().Rsh(held, bisectPrecisionBits)
	if enough.IsZero() {
		enough = u256.One()
	}
	for i := 0; i < bisectSteps; i++ {
		gap := u256.Zero().Sub(hi, lo)
		if gap.Lte(enough) {
			break
		}
		mid := u256.Zero().Add(lo, u256.Zero().Rsh(gap, 1))
		if tooMuchLeft(plan.ZeroForOne, mid, sqrtPriceX96, sa, sb, amount0, amount1, feePPM, liquidity) {
			lo = mid
		} else {
			hi = mid
		}
	}
	return SwapPlan{ZeroForOne: plan.ZeroForOne, AmountIn: lo}
}

const (
	// bisectSteps bounds the search; bisectPrecisionBits usually ends it
	// sooner, once the bracket is within 2^-14 of the held amount.
	bisectSteps         = 40
	bisectPrecisionBits = 14
)

// tooMuchLeft simulates selling amountIn and reports whether the tokens left
// still hold more of the sold token than the range wants at the new price.
func tooMuchLeft(zeroForOne bool, amountIn, s, sa, sb, amount0, amount1 *u256.Uint, feePPM uint64, liquidity *u256.Uint) bool {
	out, after := SwapResult(zeroForOne, amountIn, s, liquidity, feePPM)
	x := amount0.Clone()
	y := amount1.Clone()
	if zeroForOne {
		x = u256.Zero().Sub(x, amountIn)
		y = u256.Zero().Add(y, out)
	} else {
		y = u256.Zero().Sub(y, amountIn)
		x = u256.Zero().Add(x, out)
	}
	// Past an end of the range the position wants only one token.
	if after.Lte(sa) {
		return !zeroForOne // wants only token0: selling token1 is never too much
	}
	if after.Gte(sb) {
		return zeroForOne // wants only token1
	}
	w0 := u256.MulDiv(after, u256.Zero().Sub(sb, after), sb)
	w1 := u256.Zero().Sub(after, sa)
	wSum := u256.Zero().Add(w0, w1)
	have0 := u256.MulDiv(ValueInToken1(x, after), w1, wSum) // token0 side, weighted
	have1 := u256.MulDiv(y, w0, wSum)                     // token1 side, weighted
	if zeroForOne {
		return have0.Gt(have1)
	}
	return have1.Gt(have0)
}

// SwapResult models a swap of amountIn against constant liquidity, the way a
// GnoSwap pool trades inside one tick range: it returns the amount out and
// the square-root price the swap leaves. feePPM is taken from the input.
func SwapResult(zeroForOne bool, amountIn, sqrtPriceX96, liquidity *u256.Uint, feePPM uint64) (*u256.Uint, *u256.Uint) {
	if liquidity.IsZero() || feePPM >= FeeUnit {
		return u256.Zero(), sqrtPriceX96.Clone()
	}
	in := u256.MulDiv(amountIn, u256.NewUint(FeeUnit-feePPM), u256.NewUint(FeeUnit))
	s := sqrtPriceX96
	if zeroForOne {
		// 1/s' = 1/s + in/L, and the pool pays out L(s - s') of token1.
		after := u256.MulDiv(s, liquidity, u256.Zero().Add(liquidity, u256.MulDiv(in, s, q96())))
		return u256.MulDiv(liquidity, u256.Zero().Sub(s, after), q96()), after
	}
	// s' = s + in/L, and the pool pays out L(1/s - 1/s') of token0.
	after := u256.Zero().Add(s, u256.MulDiv(in, q96(), liquidity))
	out := u256.MulDiv(u256.MulDiv(liquidity, u256.Zero().Sub(after, s), after), q96(), s)
	return out, after
}

// planAtPrice is the plan when the swap does not move the price.
func planAtPrice(sqrtPriceX96 *u256.Uint, lower, upper int32, amount0, amount1 *u256.Uint, feePPM uint64) SwapPlan {
	none := SwapPlan{AmountIn: u256.Zero()}
	if feePPM >= FeeUnit || lower >= upper {
		return none
	}
	sa := gnsmath.TickMathGetSqrtRatioAtTick(lower)
	sb := gnsmath.TickMathGetSqrtRatioAtTick(upper)
	s := sqrtPriceX96

	// Price at or under the range: the position wants only token0.
	if s.Lte(sa) {
		if amount1.IsZero() {
			return none
		}
		return SwapPlan{ZeroForOne: false, AmountIn: amount1.Clone()}
	}
	// Price at or over the range: the position wants only token1.
	if s.Gte(sb) {
		if amount0.IsZero() {
			return none
		}
		return SwapPlan{ZeroForOne: true, AmountIn: amount0.Clone()}
	}

	// Per unit of liquidity, token0 is worth s(b-s)/b and token1 is worth
	// (s-a), both counted in token1. Their ratio is the mix the range wants.
	w0 := u256.MulDiv(s, u256.Zero().Sub(sb, s), sb)
	w1 := u256.Zero().Sub(s, sa)
	wSum := u256.Zero().Add(w0, w1)
	if wSum.IsZero() {
		return none
	}

	held0 := ValueInToken1(amount0, s)               // value of token0 held, in token1
	total := u256.Zero().Add(held0, amount1)         // value of everything, in token1
	want0 := u256.MulDiv(total, w0, wSum)            // value the range wants in token0
	unit := u256.Zero().Mul(wSum, u256.NewUint(FeeUnit)) // (w0+w1) * 1e6

	if held0.Gt(want0) {
		// Sell token0. Selling d (in token1 terms) leaves held0-d of token0 and
		// adds d(1-fee) of token1, so d = (held0-want0) / (1 - w0*fee).
		excess := u256.Zero().Sub(held0, want0)
		den := u256.Zero().Sub(unit, u256.Zero().Mul(w0, u256.NewUint(feePPM)))
		d := u256.MulDiv(excess, unit, den)
		price := PriceX96(s)
		if price.IsZero() {
			return none
		}
		in := u256.MulDiv(d, q96(), price)
		if in.Gt(amount0) {
			in = amount0.Clone()
		}
		return SwapPlan{ZeroForOne: true, AmountIn: in}
	}
	if want0.Gt(held0) {
		// Sell token1: d = (want0-held0) / (1 - w1*fee), already in token1.
		short := u256.Zero().Sub(want0, held0)
		den := u256.Zero().Sub(unit, u256.Zero().Mul(w1, u256.NewUint(feePPM)))
		in := u256.MulDiv(short, unit, den)
		if in.Gt(amount1) {
			in = amount1.Clone()
		}
		return SwapPlan{ZeroForOne: false, AmountIn: in}
	}
	return none
}

// MinOut returns the least a swap of amountIn may return when priced at a
// reference square-root price (normally the oracle's average, not the spot
// price), after feePPM of fees and slippageBps of allowed slippage.
func MinOut(zeroForOne bool, amountIn, sqrtRefX96 *u256.Uint, feePPM, slippageBps uint64) *u256.Uint {
	if feePPM >= FeeUnit || slippageBps >= BpsUnit {
		return u256.Zero()
	}
	price := PriceX96(sqrtRefX96)
	var out *u256.Uint
	if zeroForOne {
		out = u256.MulDiv(amountIn, price, q96())
	} else {
		if price.IsZero() {
			return u256.Zero()
		}
		out = u256.MulDiv(amountIn, q96(), price)
	}
	out = u256.MulDiv(out, u256.NewUint(FeeUnit-feePPM), u256.NewUint(FeeUnit))
	return u256.MulDiv(out, u256.NewUint(BpsUnit-slippageBps), u256.NewUint(BpsUnit))
}

// LessBps returns amount reduced by bps basis points, rounded down.
func LessBps(amount *u256.Uint, bps uint64) *u256.Uint {
	if bps >= BpsUnit {
		return u256.Zero()
	}
	return u256.MulDiv(amount, u256.NewUint(BpsUnit-bps), u256.NewUint(BpsUnit))
}

// Bps returns bps basis points of amount, rounded down.
func Bps(amount *u256.Uint, bps uint64) *u256.Uint {
	if bps > BpsUnit {
		bps = BpsUnit
	}
	return u256.MulDiv(amount, u256.NewUint(bps), u256.NewUint(BpsUnit))
}

// PriceString formats the price of token0 in token1 at a square-root price
// with the given number of decimals, for display only. decimalsShift is
// token0 decimals minus token1 decimals.
func PriceString(sqrtPriceX96 *u256.Uint, decimals int, decimalsShift int) string {
	scale := u256.One()
	for i := 0; i < decimals; i++ {
		scale = u256.Zero().Mul(scale, u256.NewUint(10))
	}
	shift := u256.One()
	n := decimalsShift
	if n < 0 {
		n = -n
	}
	for i := 0; i < n; i++ {
		shift = u256.Zero().Mul(shift, u256.NewUint(10))
	}
	v := u256.MulDiv(PriceX96(sqrtPriceX96), scale, q96())
	if decimalsShift > 0 {
		v = u256.Zero().Mul(v, shift)
	} else if decimalsShift < 0 {
		v = u256.Zero().Div(v, shift)
	}
	return FormatFixed(v, decimals)
}

// PriceAtTick formats the price of token0 in token1 at a tick (display only).
func PriceAtTick(tick int32, decimals int, decimalsShift int) string {
	if tick < MinTick || tick > MaxTick {
		return "?"
	}
	return PriceString(gnsmath.TickMathGetSqrtRatioAtTick(tick), decimals, decimalsShift)
}

// FormatFixed prints v as a decimal number with the given number of
// decimals, dropping trailing zeros: FormatFixed(1500000, 6) is "1.5".
func FormatFixed(v *u256.Uint, decimals int) string {
	s := v.ToString()
	if decimals <= 0 {
		return s
	}
	for len(s) <= decimals {
		s = "0" + s
	}
	whole := s[:len(s)-decimals]
	frac := s[len(s)-decimals:]
	end := len(frac)
	for end > 0 && frac[end-1] == '0' {
		end--
	}
	if end == 0 {
		return whole
	}
	return whole + "." + frac[:end]
}

// q96 returns 2^96, the fixed-point unit of GnoSwap's square-root prices.
func q96() *u256.Uint {
	return u256.Zero().Lsh(u256.One(), 96)
}
