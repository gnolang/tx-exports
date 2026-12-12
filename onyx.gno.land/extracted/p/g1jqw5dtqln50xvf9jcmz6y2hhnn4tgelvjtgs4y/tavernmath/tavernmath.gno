// Package tavernmath is the pure AMM mathematics for the tavern market:
// constant-product (x*y=k) pricing with a 30 bps swap fee that stays in
// the pool, proportional LP share accounting, and overflow-safe 128-bit
// multiply-divide for int64 amounts. No state, no realm access.
package tavernmath

import "math/bits"

const (
	// FeeBps is the swap fee in basis points (30 bps = 0.30%). The fee is
	// not taken out of the pool: the full amountIn enters the reserve and
	// only the output is computed on the after-fee amount, so reserves
	// grow and each LP share appreciates.
	FeeBps = 30
	// BpsDenominator is the basis-point denominator.
	BpsDenominator = 10000
	// MaxDecimals is the largest token decimals the tavern accepts.
	// int64 arithmetic stays safe in the 6-9 decimals band; 18-decimal
	// tokens would overflow reserve products.
	MaxDecimals = 9
)

// MulDiv returns floor(a*b/den) computed with a 128-bit intermediate so
// the product cannot overflow int64. It panics on a non-positive
// denominator or when the exact quotient does not fit in int64.
func MulDiv(a, b, den int64) int64 {
	if den <= 0 {
		panic("tavernmath: denominator must be positive")
	}
	neg := (a < 0) != (b < 0)
	ua, ub, uden := abs64(a), abs64(b), uint64(den)
	hi, lo := bits.Mul64(ua, ub)
	if hi >= uden {
		panic("tavernmath: MulDiv overflow")
	}
	q, _ := bits.Div64(hi, lo, uden)
	if q > uint64(1<<63-1) {
		panic("tavernmath: MulDiv overflow")
	}
	if neg {
		return -int64(q)
	}
	return int64(q)
}

func abs64(v int64) uint64 {
	if v < 0 {
		return uint64(-(v + 1)) + 1
	}
	return uint64(v)
}

// GetAmountOut returns how much of the output token a swap receives for
// amountIn of the input token, given both reserves, after the 30 bps fee.
// The caller must add the FULL amountIn to the input reserve (fee stays
// in the pool) and subtract the returned amount from the output reserve.
func GetAmountOut(amountIn, reserveIn, reserveOut int64) int64 {
	if amountIn <= 0 {
		panic("tavernmath: amountIn must be positive")
	}
	if reserveIn <= 0 || reserveOut <= 0 {
		panic("tavernmath: reserves must be positive")
	}
	fee := MulDiv(amountIn, FeeBps, BpsDenominator)
	amountInAfterFee := amountIn - fee
	out := MulDiv(amountInAfterFee, reserveOut, reserveIn+amountInAfterFee)
	if out >= reserveOut {
		panic("tavernmath: insufficient liquidity")
	}
	return out
}

// Quote returns the amount of token B equivalent to amountA at the
// current reserve ratio, without fee. Used to size proportional deposits.
func Quote(amountA, reserveA, reserveB int64) int64 {
	if amountA <= 0 || reserveA <= 0 || reserveB <= 0 {
		panic("tavernmath: Quote inputs must be positive")
	}
	return MulDiv(amountA, reserveB, reserveA)
}

// SharesForDeposit returns LP shares minted for a deposit. The first
// deposit mints shares == amountA (no square root, no minimum-liquidity
// burn; reserves are stored fields, which is what defeats the
// first-depositor share-inflation attack). Later deposits mint the
// smaller of the two proportional amounts.
func SharesForDeposit(amountA, amountB, reserveA, reserveB, totalShares int64) int64 {
	if amountA <= 0 || amountB <= 0 {
		panic("tavernmath: deposit amounts must be positive")
	}
	if totalShares == 0 {
		return amountA
	}
	if reserveA <= 0 || reserveB <= 0 || totalShares < 0 {
		panic("tavernmath: invalid pool state")
	}
	shareA := MulDiv(amountA, totalShares, reserveA)
	shareB := MulDiv(amountB, totalShares, reserveB)
	if shareA < shareB {
		return shareA
	}
	return shareB
}

// AmountsForShares returns the token amounts redeemable for shares,
// proportional to current reserves. Accumulated swap fees are included
// automatically because they grew the reserves.
func AmountsForShares(shares, reserveA, reserveB, totalShares int64) (int64, int64) {
	if shares <= 0 || totalShares <= 0 || shares > totalShares {
		panic("tavernmath: invalid shares")
	}
	if reserveA < 0 || reserveB < 0 {
		panic("tavernmath: invalid reserves")
	}
	return MulDiv(shares, reserveA, totalShares), MulDiv(shares, reserveB, totalShares)
}

// SpotPriceScaled returns reserveOut/reserveIn multiplied by scale
// (e.g. scale=1_000_000 for 6-decimal display). Display only: a pool
// spot price must never be used as an oracle.
func SpotPriceScaled(reserveIn, reserveOut, scale int64) int64 {
	if reserveIn <= 0 || reserveOut < 0 || scale <= 0 {
		panic("tavernmath: invalid spot price inputs")
	}
	return MulDiv(reserveOut, scale, reserveIn)
}
