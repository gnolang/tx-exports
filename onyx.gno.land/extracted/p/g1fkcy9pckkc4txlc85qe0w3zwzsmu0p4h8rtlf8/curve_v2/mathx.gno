package curve_v2

import (
	"math"
	"math/bits"
)

const (
	// BpsDenominator is the denominator for basis point values.
	BpsDenominator uint64 = 10000
	// MaxFeeBps caps every configurable fee at 10%.
	MaxFeeBps uint64 = 1000

	maxUint64 uint64 = math.MaxUint64
	maxInt64  uint64 = math.MaxInt64
)

// mulDivFloor returns floor(a*b/d) using a 128-bit intermediate. ok is false
// when d is zero or the quotient does not fit in 64 bits.
func mulDivFloor(a, b, d uint64) (uint64, bool) {
	if d == 0 {
		return 0, false
	}
	hi, lo := bits.Mul64(a, b)
	if hi >= d {
		return 0, false
	}
	q, _ := bits.Div64(hi, lo, d)
	return q, true
}

// mulDivCeil returns ceil(a*b/d), with the same ok rules as mulDivFloor.
func mulDivCeil(a, b, d uint64) (uint64, bool) {
	if d == 0 {
		return 0, false
	}
	hi, lo := bits.Mul64(a, b)
	return ceilDiv128(hi, lo, d)
}

// ceilDiv128 returns ceil((hi:lo)/d).
func ceilDiv128(hi, lo, d uint64) (uint64, bool) {
	if d == 0 || hi >= d {
		return 0, false
	}
	q, r := bits.Div64(hi, lo, d)
	if r != 0 {
		if q == maxUint64 {
			return 0, false
		}
		q++
	}
	return q, true
}

// add returns a+b and false on overflow.
func add(a, b uint64) (uint64, bool) {
	s, c := bits.Add64(a, b, 0)
	return s, c == 0
}

// FeeCeil returns ceil(amount*bps/10000). A fee never rounds down, so the
// protocol side of a trade never loses to rounding. bps above the
// denominator is clamped.
func FeeCeil(amount, bps uint64) uint64 {
	if bps > BpsDenominator {
		bps = BpsDenominator
	}
	f, ok := mulDivCeil(amount, bps, BpsDenominator)
	if !ok || f > amount {
		return amount
	}
	return f
}

// MulDiv returns floor(a*b/d) and false if d is zero or the result overflows.
// It is exported so realms can do ratio math (prices, percentages) safely.
func MulDiv(a, b, d uint64) (uint64, bool) { return mulDivFloor(a, b, d) }

func mul(a, b uint64) (uint64, uint64) { return bits.Mul64(a, b) }
