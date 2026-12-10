package optmath

import "math"

const (
	ivLow     = 1e-4
	ivHigh    = 5.0
	ivTol     = 1e-10
	ivMaxIter = 100
)

// ImpliedVol finds the sigma at which a vanilla option is worth price. It
// searches [1e-4, 5] with Newton steps and falls back to bisection whenever a
// Newton step would leave the current bracket, so it always converges when a
// solution exists. ok is false when price is outside the attainable range or
// T <= 0.
func ImpliedVol(isCall bool, price, S, K, T float64) (sigma float64, ok bool) {
	if !(T > 0) || !(S > 0) || !(K > 0) {
		return 0, false
	}
	value := func(s float64) float64 {
		if isCall {
			return Call(S, K, s, T)
		}
		return Put(S, K, s, T)
	}
	lo, hi := ivLow, ivHigh
	fLo, fHi := value(lo)-price, value(hi)-price
	if fLo > 0 || fHi < 0 {
		return 0, false // price below the low-vol value or above the high-vol value
	}
	s := 0.5 * (lo + hi)
	for i := 0; i < ivMaxIter; i++ {
		f := value(s) - price
		if math.Abs(f) < ivTol {
			return s, true
		}
		// Option value increases with sigma, so tighten the bracket.
		if f > 0 {
			hi = s
		} else {
			lo = s
		}
		vega := commonGreeks(S, K, s, T).Vega
		next := s - f/vega
		if vega <= 0 || !(next > lo && next < hi) {
			next = 0.5 * (lo + hi)
		}
		s = next
	}
	return s, math.Abs(value(s)-price) < 1e-8
}
