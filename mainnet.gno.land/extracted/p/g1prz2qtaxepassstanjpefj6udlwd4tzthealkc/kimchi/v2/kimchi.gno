// Package kimchi is the integer math behind Kimchi Board: fixed-point
// prices, medians, deviation checks, and the premium of a won price over a
// dollar price converted at a USD/KRW rate.
//
// It keeps no state and imports only the standard library, so any realm can
// import it, with or without reading Kimchi Board itself.
//
// Units. Every price is an int64 with a fixed scale, never a float:
//
//	KRW prices     hundredths of a won           (KRWScale = 100)
//	USD prices     millionths of a dollar        (USDScale = 1_000_000)
//	USD/KRW rates  ten-thousandths of a won      (FXScale  = 10_000)
//	premiums       parts per million, 10_000 = 1% (PPM     = 1_000_000)
package kimchi

import (
	"errors"
	"math/bits"
)

const (
	KRWScale int64 = 100
	USDScale int64 = 1_000_000
	FXScale  int64 = 10_000
	PPM      int64 = 1_000_000

	maxInt64 = 1<<63 - 1
)

var (
	ErrNonPositive = errors.New("kimchi: prices and rates must be positive")
	ErrOverflow    = errors.New("kimchi: result does not fit in int64")
)

// MulDiv returns a*b/c rounded down. The product is held in 128 bits, so it
// cannot overflow. ok is false when c is 0 or the quotient needs more than
// 64 bits.
func MulDiv(a, b, c uint64) (q uint64, ok bool) {
	if c == 0 {
		return 0, false
	}
	hi, lo := bits.Mul64(a, b)
	if hi >= c {
		return 0, false
	}
	q, _ = bits.Div64(hi, lo, c)
	return q, true
}

// ImpliedKRW converts a dollar price (USDScale) at a USD/KRW rate (FXScale)
// into a won price (KRWScale). USDScale*FXScale is 1e10 and KRWScale is 1e2,
// so the product is divided by 1e8.
func ImpliedKRW(usdE6, fxE4 int64) (int64, error) {
	if usdE6 <= 0 || fxE4 <= 0 {
		return 0, ErrNonPositive
	}
	q, ok := MulDiv(uint64(usdE6), uint64(fxE4), 100_000_000)
	if !ok || q > maxInt64 {
		return 0, ErrOverflow
	}
	if q == 0 {
		return 0, ErrNonPositive
	}
	return int64(q), nil
}

// PremiumPPM returns how far price sits above (positive) or below
// (negative) ref, in parts per million of ref, rounded toward zero.
// Both must be in the same unit.
func PremiumPPM(price, ref int64) (int64, error) {
	if price <= 0 || ref <= 0 {
		return 0, ErrNonPositive
	}
	diff := price - ref // both positive, cannot overflow
	neg := diff < 0
	if neg {
		diff = -diff
	}
	q, ok := MulDiv(uint64(diff), uint64(PPM), uint64(ref))
	if !ok || q > maxInt64 {
		return 0, ErrOverflow
	}
	if neg {
		return -int64(q), nil
	}
	return int64(q), nil
}

// KimchiPPM is the kimchi premium: the won price of an asset against its
// dollar price converted at a USD/KRW rate, in ppm.
func KimchiPPM(krwE2, usdE6, fxE4 int64) (int64, error) {
	ref, err := ImpliedKRW(usdE6, fxE4)
	if err != nil {
		return 0, err
	}
	return PremiumPPM(krwE2, ref)
}

// DeviationPPM returns |v-ref| in ppm of ref. ok is false when ref is not
// positive or the result overflows.
func DeviationPPM(v, ref int64) (int64, bool) {
	if ref <= 0 || v < 0 {
		return 0, false
	}
	if v == 0 {
		return PPM, true // v is 100% below ref
	}
	p, err := PremiumPPM(v, ref)
	if err != nil {
		return 0, false
	}
	if p < 0 {
		p = -p
	}
	return p, true
}

// Median returns the median of vals without changing vals. With an even
// count it returns the midpoint of the two middle values, rounded down.
// ok is false for an empty slice.
func Median(vals []int64) (int64, bool) {
	n := len(vals)
	if n == 0 {
		return 0, false
	}
	s := make([]int64, n)
	copy(s, vals)
	// insertion sort: report sets are small (a handful of reporters)
	for i := 1; i < n; i++ {
		v := s[i]
		j := i - 1
		for j >= 0 && s[j] > v {
			s[j+1] = s[j]
			j--
		}
		s[j+1] = v
	}
	if n%2 == 1 {
		return s[n/2], true
	}
	a, b := s[n/2-1], s[n/2]
	// a <= b, so the unsigned distance is exact and a+d/2 stays in [a, b]:
	// floor((a+b)/2) without ever forming a+b
	d := uint64(b) - uint64(a)
	return a + int64(d/2), true
}

// Fresh reports whether an observation stamped obsUnix is usable at nowUnix:
// no older than maxAgeSec, and no more than maxAgeSec in the future (clocks
// of reporters and block time drift a little).
func Fresh(obsUnix, nowUnix, maxAgeSec int64) bool {
	if maxAgeSec < 0 {
		return false
	}
	// unsigned distance: exact for any two int64s, so an extreme stamp
	// cannot wrap around and pass
	var d uint64
	if nowUnix >= obsUnix {
		d = uint64(nowUnix) - uint64(obsUnix)
	} else {
		d = uint64(obsUnix) - uint64(nowUnix)
	}
	return d <= uint64(maxAgeSec)
}
