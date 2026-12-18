// Package math provides the fixed width arithmetic shared by the Gaze
// prediction market stack.
//
// The original Solidity contracts compute with uint256 and rely on checked
// arithmetic for every operation that Solidity 0.8 compiles with overflow
// checks. This package mirrors that behavior on top of the pure Gno uint256
// type so that a port never silently wraps where the source would revert.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// The economic design is theirs; the Gno adaptation is described in
// docs/PORTING.md. See README.md for the credit.
package math

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"strconv"

	"gno.land/p/onbloc/uint256/v0"
)

// Basis point constants. The whole stack expresses fees and prices in basis
// points, so these values appear in nearly every module.
const (
	BPS         int64 = 10_000
	BPSSquared  int64 = 100_000_000
	BPSCubed    int64 = 1_000_000_000_000
	BPSQuartic  int64 = 10_000_000_000_000_000
	MaxUint112  int64 = 5_192_296_729_838_628_953
	HaltedFeeBp int64 = BPS + 1
)

// Q is the fixed point scale used for share prices and odds.
func Q() *uint256.Uint {
	return uint256.NewUint(1_000_000_000_000_000_000)
}

// U64 returns a fresh uint256 holding v.
func U64(v uint64) *uint256.Uint {
	return uint256.NewUint(v)
}

// I64 returns a fresh uint256 holding the non negative v.
func I64(v int64) *uint256.Uint {
	if v < 0 {
		errors.Fail(errors.Overflow, "negative value in unsigned conversion")
	}
	return uint256.NewUint(uint64(v))
}

// Amount converts the int64 amount argument of an entry point into uint256. A
// MsgCall can only pass primitive arguments, so paid entry points take int64
// and convert at their boundary. name labels the argument in the error.
func Amount(name string, v int64) *uint256.Uint {
	if v < 0 {
		errors.Fail(errors.Validation, name+" is negative")
	}
	return uint256.NewUint(uint64(v))
}

// Bps converts an int64 basis point value to uint256.
func Bps(v int64) *uint256.Uint {
	return I64(v)
}

// Max returns the larger of a and b.
func Max(a, b *uint256.Uint) *uint256.Uint {
	if a.Gt(b) {
		return a.Clone()
	}
	return b.Clone()
}

// Min returns the smaller of a and b.
func Min(a, b *uint256.Uint) *uint256.Uint {
	if a.Lt(b) {
		return a.Clone()
	}
	return b.Clone()
}

// Add performs checked addition and panics on overflow like Solidity 0.8.
func Add(x, y *uint256.Uint) *uint256.Uint {
	z, overflow := new(uint256.Uint).AddOverflow(x, y)
	if overflow {
		errors.Fail(errors.Overflow, "addition overflow")
	}
	return z
}

// Sub performs checked subtraction and panics on underflow like Solidity 0.8.
func Sub(x, y *uint256.Uint) *uint256.Uint {
	z, underflow := new(uint256.Uint).SubOverflow(x, y)
	if underflow {
		errors.Fail(errors.Overflow, "subtraction underflow")
	}
	return z
}

// SubOrZero subtracts y from x and returns zero when y is larger than x. It is
// the safe form used where the source contract clamps instead of reverting.
func SubOrZero(x, y *uint256.Uint) *uint256.Uint {
	if x.Lt(y) {
		return uint256.Zero()
	}
	return Sub(x, y)
}

// Mul performs checked multiplication and panics on overflow.
func Mul(x, y *uint256.Uint) *uint256.Uint {
	z, overflow := new(uint256.Uint).MulOverflow(x, y)
	if overflow {
		errors.Fail(errors.Overflow, "multiplication overflow")
	}
	return z
}

// MulGuard multiplies and reports whether the product overflowed.
func MulGuard(x, y *uint256.Uint) (*uint256.Uint, bool) {
	return new(uint256.Uint).MulOverflow(x, y)
}

// Div performs unsigned division and panics on a zero divisor.
func Div(x, y *uint256.Uint) *uint256.Uint {
	if y.IsZero() {
		errors.Fail(errors.Validation, "division by zero")
	}
	return new(uint256.Uint).Div(x, y)
}

// DivOrZero performs unsigned division, returning zero on a zero divisor.
func DivOrZero(x, y *uint256.Uint) *uint256.Uint {
	if y.IsZero() {
		return uint256.Zero()
	}
	return new(uint256.Uint).Div(x, y)
}

// Mod performs unsigned modulo and panics on a zero divisor.
func Mod(x, y *uint256.Uint) *uint256.Uint {
	if y.IsZero() {
		errors.Fail(errors.Validation, "modulo by zero")
	}
	return new(uint256.Uint).Mod(x, y)
}

// MulDiv returns floor(a * b / denominator) with full precision. A zero
// denominator preserves this helper's zero-result contract. Only an overflowing
// final quotient aborts.
func MulDiv(a, b, denominator *uint256.Uint) *uint256.Uint {
	if denominator.IsZero() {
		return uint256.Zero()
	}
	low, overflow := new(uint256.Uint).MulOverflow(a, b)
	if !overflow {
		return new(uint256.Uint).Div(low, denominator)
	}
	quotient, _ := mulDivWide(a, b, denominator, low)
	return quotient
}

// mulDivWide returns quotient and remainder when a*b spans two limbs and low
// is the lower limb. The division follows Remco Bloemen's mulDiv algorithm
// (https://xn--2-umb.com/21/muldiv/) and Uniswap v3-core FullMath (MIT).
func mulDivWide(a, b, denominator, low *uint256.Uint) (*uint256.Uint, *uint256.Uint) {
	// Recover the high limb from the product modulo 2^256 - 1. The arithmetic
	// in this algorithm deliberately wraps modulo 2^256 after each operation.
	modulus := new(uint256.Uint).SetAllOne()
	mm := new(uint256.Uint).MulMod(a, b, modulus)
	high := new(uint256.Uint).Sub(mm, low)
	if mm.Lt(low) {
		high.Sub(high, uint256.One())
	}
	// The quotient fits exactly when the high limb is below the divisor.
	if high.Gte(denominator) {
		errors.Fail(errors.Overflow, "mulDiv overflow")
	}

	// Subtract the remainder from the full product to make division exact.
	remainder := new(uint256.Uint).MulMod(a, b, denominator)
	if remainder.Gt(low) {
		high.Sub(high, uint256.One())
	}
	low.Sub(low, remainder)

	// Divide out the divisor's power of two, moving the corresponding high
	// product bits into the low limb. The remaining divisor is odd.
	twos := new(uint256.Uint).And(denominator, new(uint256.Uint).Neg(denominator))
	divisor := new(uint256.Uint).Div(denominator, twos)
	low.Div(low, twos)
	shift := new(uint256.Uint).Div(new(uint256.Uint).Neg(twos), twos)
	shift.Add(shift, uint256.One())
	low.Or(low, new(uint256.Uint).Mul(high, shift))

	// Newton iteration doubles the number of correct inverse bits each time.
	// The seed is valid modulo 16, so six iterations cover all 256 bits.
	inverse := new(uint256.Uint).Xor(new(uint256.Uint).Mul(I64(3), divisor), I64(2))
	for i := 0; i < 6; i++ {
		correction := new(uint256.Uint).Sub(I64(2), new(uint256.Uint).Mul(divisor, inverse))
		inverse.Mul(inverse, correction)
	}
	return new(uint256.Uint).Mul(low, inverse), remainder
}

// MulDivOrZero returns floor(a * b / denominator) and yields zero instead of
// panicking when the intermediate product does not fit in 256 bits. It matches
// the graceful degradation the source contracts use in overflow guarded paths.
func MulDivOrZero(a, b, denominator *uint256.Uint) *uint256.Uint {
	if denominator.IsZero() {
		return uint256.Zero()
	}
	product, overflow := new(uint256.Uint).MulOverflow(a, b)
	if overflow {
		return uint256.Zero()
	}
	return new(uint256.Uint).Div(product, denominator)
}

// MulDivUp returns ceil(a * b / denominator) with full precision. It aborts
// on a zero divisor or when the rounded quotient does not fit in 256 bits.
func MulDivUp(a, b, denominator *uint256.Uint) *uint256.Uint {
	if denominator.IsZero() {
		errors.Fail(errors.Validation, "division by zero")
	}
	low, overflow := new(uint256.Uint).MulOverflow(a, b)
	var quotient, remainder *uint256.Uint
	if overflow {
		quotient, remainder = mulDivWide(a, b, denominator, low)
	} else {
		quotient, remainder = new(uint256.Uint).DivMod(low, denominator, new(uint256.Uint))
	}
	if remainder.IsZero() {
		return quotient
	}
	return Add(quotient, uint256.One())
}

// MulBps returns amount * bps / 10_000 truncated toward zero.
func MulBps(amount *uint256.Uint, bps *uint256.Uint) *uint256.Uint {
	return MulDiv(amount, bps, I64(BPS))
}

// MulBpsOrZero is the graceful form of MulBps.
func MulBpsOrZero(amount *uint256.Uint, bps *uint256.Uint) *uint256.Uint {
	return MulDivOrZero(amount, bps, I64(BPS))
}

// Sqrt returns floor(sqrt(x)) by Newton iteration. The result is exact for
// perfect squares and the same integer the EVM assembly helper produces.
func Sqrt(x *uint256.Uint) *uint256.Uint {
	if x.IsZero() {
		return uint256.Zero()
	}
	if x.Eq(uint256.One()) {
		return uint256.One()
	}
	// Initial guess is 2^(ceil(bitlen/2)), always at or above the true root.
	guess := new(uint256.Uint).SetOne()
	shift := (x.BitLen() + 1) / 2
	if shift > 0 {
		guess.Lsh(guess, uint(shift))
	}
	for {
		quotient := new(uint256.Uint).Div(x, guess)
		next := new(uint256.Uint).Add(guess, quotient)
		next.Rsh(next, 1)
		if next.Gte(guess) {
			return guess
		}
		guess = next
	}
}

// AbsDiff returns |a - b|.
func AbsDiff(a, b *uint256.Uint) *uint256.Uint {
	if a.Gt(b) {
		return Sub(a, b)
	}
	return Sub(b, a)
}

// ToInt64 converts x to int64 for coin transfers and panics when x does not
// fit, which can only happen if a caller ignores a balance bound.
func ToInt64(x *uint256.Uint) int64 {
	if x.Gt(uint256.NewUint(9_223_372_036_854_775_807)) {
		errors.Fail(errors.State, "amount exceeds int64 coin range")
	}
	return int64(x.Uint64())
}

// ParseDecimal converts a decimal string into uint256, panicking on bad input.
func ParseDecimal(s string) *uint256.Uint {
	v, err := uint256.FromDecimal(s)
	if err != nil {
		errors.Fail(errors.Validation, "invalid decimal "+s)
	}
	return v
}

// FormatI64 renders an int64 without importing fmt.
func FormatI64(v int64) string {
	return strconv.FormatInt(v, 10)
}

// FormatUint renders a uint256 as a decimal string.
func FormatUint(v *uint256.Uint) string {
	return v.String()
}

// MinInt64 returns the smaller of two int64 values.
func MinInt64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}

// MaxInt64 returns the larger of two int64 values.
func MaxInt64(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}

// ClampInt64 bounds v into the inclusive range [lo, hi].
func ClampInt64(v, lo, hi int64) int64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}
