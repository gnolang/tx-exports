// Package optmath prices European options with the Black-Scholes model.
//
// It is a pure, dependency-free package (standard library only) so any realm
// can import it. Gno's float64 is software-emulated, which makes every result
// below bit-for-bit deterministic across validators.
//
// Conventions: the interest rate is zero, T is measured in any time unit
// (ticks, days, years) and sigma is the volatility per square root of that
// same unit. With r = 0:
//
//	d1 = (ln(S/K) + sigma²T/2) / (sigma√T)
//	d2 = d1 − sigma√T
//	Call = S·N(d1) − K·N(d2)
//	Put  = K·N(−d2) − S·N(−d1)
//
// Greeks (per unit of time and per 1.00 of sigma):
//
//	Delta_call = N(d1), Delta_put = N(d1) − 1
//	Gamma      = φ(d1) / (S·sigma·√T)
//	Vega       = S·φ(d1)·√T
//	Theta      = −S·φ(d1)·sigma / (2√T)        (same for calls and puts when r = 0)
//
// A vertical spread is the difference of two vanillas: a call spread K/L
// (K < L) pays min(max(S_T − K, 0), L − K) and a put spread K/L (K > L) pays
// min(max(K − S_T, 0), K − L).
//
// The package also turns a 32-byte hash into a standard normal draw
// (UniformFromHash, ZFromHash) and applies one risk-neutral geometric
// Brownian motion step (GBMStep), which is how a hash-chain beacon becomes a
// verifiable price path.
//
// Example:
//
//	import "gno.land/p/g104l2lqxm5t8r57wswljhy9dzy3qw76em7l6e4j/optmath/v1"
//
//	price := optmath.Call(100, 105, 0.02, 12)     // 1.0067624341
//	g := optmath.CallGreeks(100, 105, 0.02, 12)    // g.Delta == 0.2515613985
//	iv, ok := optmath.ImpliedVol(true, 1.5871562817, 100, 105, 12) // 0.025, true
package optmath
