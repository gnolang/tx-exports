// Package mathx holds the overflow-safe integer maths Imara needs.
//
// All amounts are unsigned 64-bit integers in base units:
//   - GNOT in ugnot (6 decimals)
//   - IMD in micro-IMD (6 decimals, 1 IMD = 1_000_000)
//   - prices in USD per GNOT with 8 decimals (Clarion's format: 120_000_000 = $1.20)
//
// A product such as collateral × price can reach ~1.3e23 and overflow 64 bits,
// so every multiply-then-divide goes through MulDiv, which computes the exact
// 128-bit product with math/bits. There is no floating point anywhere.
package mathx

import "math/bits"

const (
	// PriceScale is the fixed-point scale of an oracle price (8 decimals).
	PriceScale uint64 = 100_000_000
	// BpsScale is 100% in basis points.
	BpsScale uint64 = 10_000
	// NICRScale is the fixed-point scale of the nominal collateral ratio
	// (collateral per unit of debt, independent of price). It orders troves
	// for redemptions.
	NICRScale uint64 = 1_000_000_000
	// MaxUint64 stands for "infinite" ratios (no debt).
	MaxUint64 uint64 = 1<<64 - 1
)

// MulDiv returns floor(a*b/d) computed exactly. ok is false when d is zero
// or when the result does not fit in 64 bits. Callers must treat !ok as an
// error, never as zero.
func MulDiv(a, b, d uint64) (res uint64, ok bool) {
	if d == 0 {
		return 0, false
	}
	hi, lo := bits.Mul64(a, b)
	if hi >= d {
		return 0, false // quotient would overflow 64 bits
	}
	q, _ := bits.Div64(hi, lo, d)
	return q, true
}

// MulDivUp returns ceil(a*b/d) computed exactly, with the same ok rules.
func MulDivUp(a, b, d uint64) (res uint64, ok bool) {
	if d == 0 {
		return 0, false
	}
	hi, lo := bits.Mul64(a, b)
	if hi >= d {
		return 0, false
	}
	q, r := bits.Div64(hi, lo, d)
	if r > 0 {
		if q == MaxUint64 {
			return 0, false
		}
		q++
	}
	return q, true
}

// MustMulDiv is MulDiv that panics with a stable message on failure.
func MustMulDiv(a, b, d uint64) uint64 {
	r, ok := MulDiv(a, b, d)
	if !ok {
		panic("mathx: muldiv overflow or division by zero")
	}
	return r
}

// MustMulDivUp is MulDivUp that panics with a stable message on failure.
func MustMulDivUp(a, b, d uint64) uint64 {
	r, ok := MulDivUp(a, b, d)
	if !ok {
		panic("mathx: muldiv overflow or division by zero")
	}
	return r
}

// CollValue returns the USD value of collateral, in micro-IMD, rounded down
// (rounding against the borrower).
func CollValue(collUgnot, price uint64) (uint64, bool) {
	return MulDiv(collUgnot, price, PriceScale)
}

// ICRBps returns the individual collateral ratio in basis points
// (15000 = 150%), rounded down. A position with no debt has an infinite ratio.
func ICRBps(collUgnot, debt, price uint64) (uint64, bool) {
	if debt == 0 {
		return MaxUint64, true
	}
	v, ok := CollValue(collUgnot, price)
	if !ok {
		return 0, false
	}
	return MulDiv(v, BpsScale, debt)
}

// NICR returns the nominal collateral ratio coll/debt scaled by NICRScale.
// It does not depend on price, so an ordering by NICR stays valid when the
// price moves. A position with no debt has an infinite NICR.
func NICR(collUgnot, debt uint64) (uint64, bool) {
	if debt == 0 {
		return MaxUint64, true
	}
	return MulDiv(collUgnot, NICRScale, debt)
}

// GnotForUsd returns how many ugnot are worth usdMicro at price, rounded
// down (used for redemptions: the redeemer never gets more than $1 per IMD).
func GnotForUsd(usdMicro, price uint64) (uint64, bool) {
	if price == 0 {
		return 0, false
	}
	return MulDiv(usdMicro, PriceScale, price)
}

// ApplyBps returns floor(amount*bps/10000).
func ApplyBps(amount, bps uint64) (uint64, bool) {
	return MulDiv(amount, bps, BpsScale)
}

// ApplyBpsUp returns ceil(amount*bps/10000) (used for fees owed to the protocol).
func ApplyBpsUp(amount, bps uint64) (uint64, bool) {
	return MulDivUp(amount, bps, BpsScale)
}

// AddChecked returns a+b and false on overflow.
func AddChecked(a, b uint64) (uint64, bool) {
	s, carry := bits.Add64(a, b, 0)
	return s, carry == 0
}

// SubChecked returns a-b and false when b > a.
func SubChecked(a, b uint64) (uint64, bool) {
	if b > a {
		return 0, false
	}
	return a - b, true
}
