package demo2

import "math/bits"

// GNOT per IMD can be large at the oracle's low-price end. S needs 128 bits;
// multiplying it by a depositor's balance needs a fixed 192-bit temporary.
// Quotients use mathx-backed mulDiv; no floating point or arbitrary integers.
type spSum128 struct {
	lo uint64
	hi uint64
}

func sumAdd(a, b spSum128) spSum128 {
	lo, c := bits.Add64(a.lo, b.lo, 0)
	hi, c := bits.Add64(a.hi, b.hi, c)
	if c != 0 {
		panic(ErrMath)
	}
	return spSum128{lo, hi}
}

func sumSubtract(a, b spSum128) spSum128 {
	lo, c := bits.Sub64(a.lo, b.lo, 0)
	hi, c := bits.Sub64(a.hi, b.hi, c)
	if c != 0 {
		panic(ErrMath)
	}
	return spSum128{lo, hi}
}

// Six radix-2^32 steps divide a 192-bit integer by a uint64. Each quotient
// digit is calculated by MulDiv plus a checked remainder and input digit.
func divide192(words [3]uint64, divisor uint64) [3]uint64 {
	if divisor == 0 {
		panic(ErrMath)
	}
	const radix uint64 = 1 << 32
	var result [3]uint64
	remainder := uint64(0)
	for i := 5; i >= 0; i-- {
		digit := (words[i/2] >> uint((i%2)*32)) & (radix - 1)
		q := mulDiv(remainder, radix, divisor)
		r := productRemainder(remainder, radix, divisor, q)
		combined, ok := addSum(r, digit)
		if !ok {
			panic(ErrMath)
		}
		q += combined / divisor
		remainder = combined % divisor
		if q >= radix {
			panic(ErrMath)
		}
		result[i/2] |= q << uint((i%2)*32)
	}
	return result
}

func weightedSum(collateral, p, total uint64) spSum128 {
	hi, lo := bits.Mul64(collateral, p)
	q := divide192([3]uint64{lo, hi, 0}, total)
	if q[2] != 0 {
		panic(ErrMath)
	}
	return spSum128{q[0], q[1]}
}

// With P >= 1e9, a 192-bit numerator contributes zero after six scales.
func sumEntitlement(deposit uint64, sum spSum128, p, scales uint64) uint64 {
	if p == 0 {
		panic(ErrMath)
	}
	if deposit == 0 || (sum.lo == 0 && sum.hi == 0) {
		return 0
	}

	hi0, lo := bits.Mul64(sum.lo, deposit)
	hi1, lo1 := bits.Mul64(sum.hi, deposit)
	middle, c := bits.Add64(hi0, lo1, 0)
	top, c := bits.Add64(hi1, 0, c)
	if c != 0 {
		panic(ErrMath)
	}
	words := divide192([3]uint64{lo, middle, top}, p)
	for i := uint64(0); i < 5 && i < scales; i++ {
		if words[1] == 0 && words[2] == 0 {
			words[0] /= spScaleFactor
		} else {
			words = divide192(words, spScaleFactor)
		}
	}
	if scales > 5 || words[2] != 0 || words[1] != 0 || words[0] > maxAmount {
		panic(ErrMath)
	}
	return words[0]
}
