package router

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/feehook"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
)

// maxSaleShares is the largest sale that MergeSwap plans.
const maxSaleShares = 1<<63 - 1

// MergeSwap plans the AMM leg of a sale of one side of a market: the swap x of
// the sold shares that merges the most pairs, min(sharesIn - x, out(x)), with
// the shares it leaves unswapped, and those pairs. Both are zero when no swap
// merges a pair, which is a sale without a route.
//
// out is the pool's own quote, feehook.AmountOutExactIn on the reserves r0 and
// r1 at feeBps in the direction zeroForOne, so a swap of x on the same pool
// state returns exactly out(x). When ceilingBps is not zero, a swap counts only
// if its price impact, by the rule the pool enforces (feehook.PriceImpactBps
// with yesIsToken0), is at most ceilingBps. Of the swaps that merge the most
// pairs it returns the smallest, which leaves the seller the most unsold
// shares.
//
// A sale of more than 2^63 - 1 shares has no route. The realms mint shares
// against int64 collateral amounts and pay collateral in int64 coins, so such
// a sale is outside the range they trade, and the bound keeps each search
// within 63 steps.
//
// out never falls as x grows and the unsold rest falls by one per share, so the
// pairs follow out up to the last x whose output does not exceed the rest, and
// fall after it. The price impact never falls as x grows either, so when the
// best swap breaches the ceiling, the largest allowed swap is the best one
// left. Each of these points is found by a binary search within 0 to sharesIn,
// so a plan takes at most three searches of the bit length of sharesIn steps
// and a few single quotes.
func MergeSwap(sharesIn, r0, r1 *uint256.Uint, zeroForOne, yesIsToken0 bool, feeBps, ceilingBps int64) (
	*uint256.Uint, *uint256.Uint) {
	if sharesIn.GtUint64(maxSaleShares) {
		return uint256.Zero(), uint256.Zero()
	}
	rIn, rOut := r1, r0
	if zeroForOne {
		rIn, rOut = r0, r1
	}
	out := func(x *uint256.Uint) *uint256.Uint {
		return feehook.AmountOutExactIn(x, rIn, rOut, feeBps)
	}
	fits := func(x *uint256.Uint) bool {
		return out(x).Lte(math.Sub(sharesIn, x))
	}
	allowed := func(x *uint256.Uint) bool {
		if ceilingBps == 0 {
			return true
		}
		got := out(x)
		var r0After, r1After *uint256.Uint
		if zeroForOne {
			r0After, r1After = math.Add(r0, x), math.Sub(r1, got)
		} else {
			r0After, r1After = math.Sub(r0, got), math.Add(r1, x)
		}
		return feehook.PriceImpactBps(yesIsToken0, r0, r1, r0After, r1After) <= ceilingBps
	}

	// The root of the merge quadratic leaves out the pool's rounding, which
	// only lowers the output, so the last swap that fits is at or above it,
	// and usually within a few shares. The searches check a bracket there
	// first and keep the whole range when the check fails, so the bracket
	// saves quotes and never changes the result.
	const bracket = 4
	lo, hi := uint256.Zero(), sharesIn
	if root := CalcSwapAmountForMerge(sharesIn, rIn, rOut, feeBps); fits(root) {
		lo = root
		if above := math.Add(root, math.I64(bracket)); above.Lt(sharesIn) && !fits(above) {
			hi = above
		}
	}
	last := lastWhere(lo, hi, fits)
	swap := last
	if last.Lt(sharesIn) {
		next := math.Add(last, uint256.One())
		if math.Sub(sharesIn, next).Gt(out(last)) {
			swap = next
		}
	}
	if !allowed(swap) {
		swap = lastWhere(uint256.Zero(), swap, allowed)
	}
	merged := math.Min(math.Sub(sharesIn, swap), out(swap))
	if merged.IsZero() {
		return uint256.Zero(), uint256.Zero()
	}
	if swap.Lte(last) {
		// Up to last the pairs are the output, so the first swap with this
		// output merges as many.
		covers := func(x *uint256.Uint) bool {
			return out(x).Gte(merged)
		}
		from := uint256.Zero()
		if below := math.SubOrZero(swap, math.I64(bracket)); !covers(below) {
			from = below
		}
		swap = firstWhere(from, swap, covers)
	}
	return swap, merged
}

// lastWhere returns the largest x from lo to hi for which ok holds. ok must
// hold at lo and fail for every x above one where it fails. It evaluates ok at
// most the bit length of hi - lo plus one times.
func lastWhere(lo, hi *uint256.Uint, ok func(x *uint256.Uint) bool) *uint256.Uint {
	if ok(hi) {
		return hi.Clone()
	}
	for math.Sub(hi, lo).Gt(uint256.One()) {
		mid := math.Add(lo, new(uint256.Uint).Rsh(math.Sub(hi, lo), 1))
		if ok(mid) {
			lo = mid
		} else {
			hi = mid
		}
	}
	return lo.Clone()
}

// firstWhere returns the smallest x from lo to hi for which ok holds. ok must
// hold at hi and hold for every x above one where it holds. It evaluates ok at
// most the bit length of hi - lo plus one times.
func firstWhere(lo, hi *uint256.Uint, ok func(x *uint256.Uint) bool) *uint256.Uint {
	if ok(lo) {
		return lo.Clone()
	}
	for math.Sub(hi, lo).Gt(uint256.One()) {
		mid := math.Add(lo, new(uint256.Uint).Rsh(math.Sub(hi, lo), 1))
		if ok(mid) {
			hi = mid
		} else {
			lo = mid
		}
	}
	return hi.Clone()
}
