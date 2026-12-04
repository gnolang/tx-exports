package walras

// PriceScale is the fixed-point scale for prices (1.000000 quote per 1 base).
const (
	PriceScale int64 = 1_000_000
	BpsScale   int64 = 10_000
	maxInt64         = int64(^uint64(0) >> 1)
	minInt64         = -maxInt64 - 1
)

// safeNegAbs returns |x| clamped to maxInt64 when x == minInt64,
// eliminating two's-complement negation overflow (-minInt64 == minInt64 < 0).
func safeNegAbs(x int64) int64 {
	if x == minInt64 {
		return maxInt64
	}
	if x < 0 {
		return -x
	}
	return x
}

// satAdd adds two signed int64 values with saturation at [minInt64, maxInt64].
func satAdd(a, b int64) int64 {
	if b > 0 && a > maxInt64-b {
		return maxInt64
	}
	if b < 0 && a < minInt64-b {
		return minInt64
	}
	return a + b
}

// mul64 returns the 128-bit product (hi, lo) of two uint64 values without using math/bits.
func mul64(a, b uint64) (hi, lo uint64) {
	const mask32 = (1 << 32) - 1
	a0, a1 := a&mask32, a>>32
	b0, b1 := b&mask32, b>>32

	p00 := a0 * b0
	p01 := a0 * b1
	p10 := a1 * b0
	p11 := a1 * b1

	mid := (p00 >> 32) + (p01 & mask32) + (p10 & mask32)
	hi = p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32)
	lo = (p00 & mask32) | (mid << 32)
	return hi, lo
}

// div128by64 divides (hi, lo) by d (d > 0) using a 64-bit fast path when hi == 0
// and bitwise restoring division when hi > 0. Caller must ensure hi < d.
func div128by64(hi, lo, d uint64) (q, rem uint64) {
	if hi == 0 {
		return lo / d, lo % d
	}
	rem = hi
	for i := 63; i >= 0; i-- {
		bit := (lo >> uint(i)) & 1
		overflow := (rem >> 63) != 0
		rem = (rem << 1) | bit
		if overflow || rem >= d {
			rem -= d
			q |= 1 << uint(i)
		}
	}
	return q, rem
}

// MulDivDown computes floor(a * b / d) for non-negative int64 values without intermediate overflow.
// Returns (0, false) if d <= 0, a < 0, b < 0, or the quotient exceeds math.MaxInt64.
func MulDivDown(a, b, d int64) (int64, bool) {
	if a < 0 || b < 0 || d <= 0 {
		return 0, false
	}
	if a == 0 || b == 0 {
		return 0, true
	}
	hi, lo := mul64(uint64(a), uint64(b))
	ud := uint64(d)
	if hi >= ud {
		return 0, false
	}
	q, _ := div128by64(hi, lo, ud)
	if q > uint64(maxInt64) {
		return 0, false
	}
	return int64(q), true
}

// MulDivUp computes ceil(a * b / d) for non-negative int64 values without intermediate overflow.
// Returns (0, false) if d <= 0, a < 0, b < 0, or the result exceeds math.MaxInt64.
func MulDivUp(a, b, d int64) (int64, bool) {
	if a < 0 || b < 0 || d <= 0 {
		return 0, false
	}
	if a == 0 || b == 0 {
		return 0, true
	}
	hi, lo := mul64(uint64(a), uint64(b))
	ud := uint64(d)
	if hi >= ud {
		return 0, false
	}
	q, rem := div128by64(hi, lo, ud)
	if rem > 0 {
		if q >= uint64(maxInt64) {
			return 0, false
		}
		q++
	}
	if q > uint64(maxInt64) {
		return 0, false
	}
	return int64(q), true
}
