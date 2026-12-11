package qfmath

// ISqrt returns the integer floor square root of n using Newton-Raphson.
func ISqrt(n uint64) uint64 {
	if n < 2 {
		return n
	}

	// Pick initial guess >= sqrt(n) and <= 2^32 so (x + n/x) cannot overflow.
	shift := uint(0)
	for tmp := n; tmp > 0; tmp >>= 1 {
		shift++
	}
	x := uint64(1) << ((shift + 1) >> 1)
	if x > 0xffffffff {
		x = 0xffffffff
	}

	for {
		y := (x + n/x) >> 1
		if y >= x {
			return x
		}
		x = y
	}
}

// mul64 multiplies two 64-bit unsigned integers into a 128-bit (hi, lo) pair.
func mul64(a, b uint64) (hi, lo uint64) {
	const mask32 = 0xffffffff
	aLo, aHi := a&mask32, a>>32
	bLo, bHi := b&mask32, b>>32

	p0 := aLo * bLo
	p1 := aLo * bHi
	p2 := aHi * bLo
	p3 := aHi * bHi

	mid := (p0 >> 32) + (p1 & mask32) + (p2 & mask32)
	lo = (p0 & mask32) | (mid << 32)
	hi = p3 + (p1 >> 32) + (p2 >> 32) + (mid >> 32)
	return hi, lo
}

// MulDiv computes floor((a * b) / d) using 128-bit intermediate precision.
func MulDiv(a, b, d uint64) (uint64, error) {
	if d == 0 {
		return 0, ErrDivisionByZero
	}
	if a == 0 || b == 0 {
		return 0, nil
	}

	hi, lo := mul64(a, b)
	if hi >= d {
		return 0, ErrOverflow
	}
	if hi == 0 {
		return lo / d, nil
	}

	var q uint64
	for i := 0; i < 64; i++ {
		carry := hi >> 63
		hi = (hi << 1) | (lo >> 63)
		lo <<= 1
		q <<= 1
		if carry == 1 || hi >= d {
			hi -= d
			q |= 1
		}
	}
	return q, nil
}
