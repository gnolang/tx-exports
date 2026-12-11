// Package fp provides overflow-checked 64-bit, 128-bit, and 192-bit intermediate
// fixed-point math helpers layered on top of AstroOracle's types_v2.{U128,I128}.
package fp

import (
	"math/bits"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
)

const (
	// PriceScale represents 1.0 USD in 8-decimal oracle precision (1e8).
	PriceScale uint64 = 100_000_000
	// UsdScale represents 1.0 USD in internal 8-decimal perp accounting precision (1e8).
	UsdScale uint64 = 100_000_000
	// TokenScale represents 1.0 aUSDC or 1.0 GNOT (1e6 base units).
	TokenScale uint64 = 1_000_000
	// UsdToTokenFactor converts between 1e8 USD and 1e6 token units (100).
	UsdToTokenFactor uint64 = UsdScale / TokenScale
	// AccScale represents 1.0 in 18-decimal cumulative funding/borrowing index precision (1e18).
	AccScale uint64 = 1_000_000_000_000_000_000
	// BpsScale represents 100.00% in basis points.
	BpsScale uint64 = 10_000
	// SecPerYear represents 365 days in seconds.
	SecPerYear uint64 = 31_536_000
)

// MulDiv64Floor computes floor(a * b / d) without intermediate uint64 overflow.
func MulDiv64Floor(a, b, d uint64) (uint64, bool) {
	if d == 0 {
		return 0, false
	}
	if a == 0 || b == 0 {
		return 0, true
	}
	hi, lo := bits.Mul64(a, b)
	if hi >= d {
		return 0, false
	}
	q, _ := bits.Div64(hi, lo, d)
	return q, true
}

// MulDiv64Ceil computes ceil(a * b / d) without intermediate uint64 overflow.
func MulDiv64Ceil(a, b, d uint64) (uint64, bool) {
	if d == 0 {
		return 0, false
	}
	if a == 0 || b == 0 {
		return 0, true
	}
	hi, lo := bits.Mul64(a, b)
	if hi >= d {
		return 0, false
	}
	q, r := bits.Div64(hi, lo, d)
	if r > 0 {
		if q == ^uint64(0) {
			return 0, false
		}
		q++
	}
	return q, true
}

func mulU128x64(x types_v2.U128, m uint64) (w2, w1, w0 uint64) {
	p0Hi, lo := bits.Mul64(x.Lo, m)
	p1Hi, p1Lo := bits.Mul64(x.Hi, m)
	mid, c := bits.Add64(p1Lo, p0Hi, 0)
	top, _ := bits.Add64(p1Hi, 0, c)
	return top, mid, lo
}

func div192x64(w2, w1, w0, d uint64) (types_v2.U128, uint64, bool) {
	if d == 0 || w2 >= d {
		return types_v2.U128{}, 0, false
	}
	qHi, r1 := bits.Div64(w2, w1, d)
	qLo, r0 := bits.Div64(r1, w0, d)
	return types_v2.U128{Hi: qHi, Lo: qLo}, r0, true
}

// MulDivU128x64Floor computes floor(x * mul / div) using exact 192-bit intermediate arithmetic.
func MulDivU128x64Floor(x types_v2.U128, mul, div uint64) (types_v2.U128, bool) {
	if div == 0 {
		return types_v2.U128{}, false
	}
	if x.IsZero() || mul == 0 {
		return types_v2.U128{}, true
	}
	w2, w1, w0 := mulU128x64(x, mul)
	q, _, ok := div192x64(w2, w1, w0, div)
	return q, ok
}

// MulDivU128x64Ceil computes ceil(x * mul / div) using exact 192-bit intermediate arithmetic.
func MulDivU128x64Ceil(x types_v2.U128, mul, div uint64) (types_v2.U128, bool) {
	if div == 0 {
		return types_v2.U128{}, false
	}
	if x.IsZero() || mul == 0 {
		return types_v2.U128{}, true
	}
	w2, w1, w0 := mulU128x64(x, mul)
	q, rem, ok := div192x64(w2, w1, w0, div)
	if !ok {
		return types_v2.U128{}, false
	}
	if rem > 0 {
		sum, ov := q.Add(types_v2.U128{Lo: 1})
		if ov {
			return types_v2.U128{}, false
		}
		q = sum
	}
	return q, true
}

// MulDivI128x64TowardZero computes trunc(x * mul / div) using exact 192-bit intermediate arithmetic.
func MulDivI128x64TowardZero(x types_v2.I128, mul, div uint64) (types_v2.I128, bool) {
	if div == 0 {
		return types_v2.I128{}, false
	}
	if x.IsZero() || mul == 0 {
		return types_v2.I128Zero(), true
	}
	q, ok := MulDivU128x64Floor(x.Mag, mul, div)
	if !ok {
		return types_v2.I128{}, false
	}
	return types_v2.I128FromU128(q, x.Neg), true
}

// MulDivI128x64FavorPool computes x * mul / div rounding up for positive amounts and toward zero for negative amounts.
func MulDivI128x64FavorPool(x types_v2.I128, mul, div uint64) (types_v2.I128, bool) {
	if div == 0 {
		return types_v2.I128{}, false
	}
	if x.IsZero() || mul == 0 {
		return types_v2.I128Zero(), true
	}
	if x.IsPos() {
		q, ok := MulDivU128x64Ceil(x.Mag, mul, div)
		if !ok {
			return types_v2.I128{}, false
		}
		return types_v2.I128FromU128(q, false), true
	}
	q, ok := MulDivU128x64Floor(x.Mag, mul, div)
	if !ok {
		return types_v2.I128{}, false
	}
	return types_v2.I128FromU128(q, true), true
}

// ClampI128 clamps x into [minVal, maxVal].
func ClampI128(x, minVal, maxVal types_v2.I128) types_v2.I128 {
	if x.Cmp(minVal) < 0 {
		return minVal
	}
	if x.Cmp(maxVal) > 0 {
		return maxVal
	}
	return x
}

// Tokens6ToUsd8 converts a 6-decimal token amount (e.g. aUSDC) to 8-decimal USD scale.
func Tokens6ToUsd8(amt uint64) (uint64, bool) {
	if amt == 0 {
		return 0, true
	}
	prod := types_v2.Mul64(amt, UsdToTokenFactor)
	if prod.Hi != 0 {
		return 0, false
	}
	return prod.Lo, true
}

// Usd8ToTokens6Floor converts an 8-decimal USD amount to 6-decimal token units rounding down.
func Usd8ToTokens6Floor(usd uint64) uint64 {
	return usd / UsdToTokenFactor
}

// Usd8ToTokens6Ceil converts an 8-decimal USD amount to 6-decimal token units rounding up.
func Usd8ToTokens6Ceil(usd uint64) (uint64, bool) {
	if usd == 0 {
		return 0, true
	}
	q := usd / UsdToTokenFactor
	if usd%UsdToTokenFactor != 0 {
		if q == ^uint64(0) {
			return 0, false
		}
		q++
	}
	return q, true
}
