// Package math provides checked nonnegative int64 accounting arithmetic.
// vf_local is a local development namespace, not a verified public namespace.
package math

import "math/bits"

const MaxAmount int64 = 1<<63 - 1

func nonnegative(value int64) {
	if value < 0 {
		panic("vaultmath: negative amount")
	}
}

func Add(a, b int64) int64 {
	nonnegative(a)
	nonnegative(b)
	if a > MaxAmount-b {
		panic("vaultmath: addition overflow")
	}
	return a + b
}

func Sub(a, b int64) int64 {
	nonnegative(a)
	nonnegative(b)
	if b > a {
		panic("vaultmath: subtraction underflow")
	}
	return a - b
}

// mulDiv keeps the entire 128-bit product until division. It refuses results
// outside the canonical signed-int64 token range before any narrowing cast.
func mulDiv(a, b, denominator int64) (int64, uint64) {
	nonnegative(a)
	nonnegative(b)
	if denominator <= 0 {
		panic("vaultmath: positive denominator required")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(denominator) {
		panic("vaultmath: quotient overflow")
	}
	quotient, remainder := bits.Div64(hi, lo, uint64(denominator))
	if quotient > uint64(MaxAmount) {
		panic("vaultmath: quotient overflow")
	}
	return int64(quotient), remainder
}

func MulDivFloor(a, b, denominator int64) int64 {
	quotient, _ := mulDiv(a, b, denominator)
	return quotient
}

func MulDivCeil(a, b, denominator int64) int64 {
	quotient, remainder := mulDiv(a, b, denominator)
	if remainder != 0 {
		return Add(quotient, 1)
	}
	return quotient
}

// ProductGTE compares two full-width products without dividing a price floor
// or narrowing either intermediate to int64.
func ProductGTE(a, b, c, d int64) bool {
	nonnegative(a)
	nonnegative(b)
	nonnegative(c)
	nonnegative(d)
	ahi, alo := bits.Mul64(uint64(a), uint64(b))
	bhi, blo := bits.Mul64(uint64(c), uint64(d))
	return ahi > bhi || (ahi == bhi && alo >= blo)
}
