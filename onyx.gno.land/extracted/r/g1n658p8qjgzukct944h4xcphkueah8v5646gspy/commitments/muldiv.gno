// SPDX-License-Identifier: MIT

package commitments

import "math/bits"

// mulDiv returns floor(a * b / denom) for non-negative a and b and a positive
// denom. The product is computed at 128-bit width so settlement can multiply
// a reward pool by a deposit without overflowing int64 in the middle.
func mulDiv(a, b, denom int64) int64 {
	if denom <= 0 || a < 0 || b < 0 {
		panic("bad muldiv")
	}
	if a == 0 || b == 0 {
		return 0
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	quo, _ := bits.Div64(hi, lo, uint64(denom))
	if quo > uint64(maxInt64) {
		panic("muldiv overflow")
	}
	return int64(quo)
}
