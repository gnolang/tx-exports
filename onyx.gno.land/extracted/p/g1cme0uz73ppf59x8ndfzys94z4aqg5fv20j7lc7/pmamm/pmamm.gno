// Package pmamm is the maths of the pm-AMM, the market maker for YES/NO outcome
// tickets described by Moallemi and Robinson (Paradigm, 2024).
//
// A pool holds x YES tickets and y NO tickets. With u = (y − x) / L the pool sits on
//
//	x = L·H(u),  y = L·G(u),  G(u) = u·Φ(u) + φ(u),  H(u) = G(u) − u = G(−u)
//
// and the price of a YES ticket is Φ(u). Φ is the standard normal distribution, so a
// pool behaves like a digital option: the same formula that prices "ends above the
// level" prices the pool. L is the liquidity. In the dynamic pm-AMM it shrinks as
// L = L0·√(T − t), so the pool's expected loss to traders is spread evenly over time.
//
// Every function here is pure and works in float64 (Gno floats are deterministic
// software floats). Callers round token amounts in the pool's favour.
package pmamm

import "math"

// ZClamp bounds u on the sell side, as the reference pm-AMM program does (±5.9).
const ZClamp = 5.9

// Phi is the standard normal cumulative distribution.
func Phi(z float64) float64 { return 0.5 * math.Erfc(-z/math.Sqrt2) }

// Pdf is the standard normal density.
func Pdf(z float64) float64 { return math.Exp(-0.5*z*z) / math.Sqrt(2*math.Pi) }

// PhiInv is the inverse of Phi, for 0 < p < 1.
func PhiInv(p float64) float64 {
	if !(p > 0 && p < 1) {
		panic("pmamm: PhiInv needs 0 < p < 1")
	}
	return math.Sqrt2 * math.Erfinv(2*p-1)
}

// G is y/L on the curve: u·Φ(u) + φ(u). It is convex and increasing, with G' = Φ.
func G(u float64) float64 { return u*Phi(u) + Pdf(u) }

// H is x/L on the curve: G(u) − u, which equals G(−u). It is decreasing.
func H(u float64) float64 { return G(u) - u }

// Price of a YES ticket for a pool (x, y) with liquidity l.
func Price(x, y, l float64) float64 {
	if l <= 0 {
		return 0.5
	}
	return Phi((y - x) / l)
}

// Reserves on the curve for a YES price and liquidity.
func Reserves(price, l float64) (x, y float64) {
	u := PhiInv(price)
	return l * H(u), l * G(u)
}

// LiquidityFor is the largest liquidity a deposit of `deposit` complete sets can back
// at `price`: the bigger of the two reserves uses the whole deposit.
func LiquidityFor(price, deposit float64) float64 {
	u := PhiInv(price)
	return deposit / math.Max(H(u), G(u))
}

// SolveG returns u with G(u) = t, for t > 0.
// Newton's method (G' = Φ) inside a bisection bracket, so it always converges.
func SolveG(t float64) float64 {
	if !(t > 0) {
		panic("pmamm: SolveG needs t > 0")
	}
	// G(u) ≥ max(u, 0) and G(u) ≤ max(u, 0) + φ(0), so u lies in [t − 0.4, t] when t > 0.4.
	lo, hi := -40.0, t
	if t > 0.4 {
		lo = t - 0.4
	}
	u := hi - 0.2
	if u < lo {
		u = (lo + hi) / 2
	}
	for i := 0; i < 100; i++ {
		p := Phi(u) // G' = Φ, so one Φ serves both G and its slope
		f := u*p + Pdf(u) - t
		if f > 0 {
			hi = u
		} else {
			lo = u
		}
		next := u - f/p
		if !(next > lo && next < hi) {
			next = (lo + hi) / 2
		}
		if math.Abs(next-u) <= 1e-13*math.Max(1, math.Abs(u)) {
			return next
		}
		u = next
	}
	return u
}

// SolveH returns u with H(u) = t, for t > 0. Since H(u) = G(−u), it is −SolveG(t).
func SolveH(t float64) float64 { return -SolveG(t) }

func clampZ(z float64) float64 {
	if z > ZClamp {
		return ZClamp
	}
	if z < -ZClamp {
		return -ZClamp
	}
	return z
}

// YesOut is how many YES tickets leave the pool when dy NO tickets are added.
// Buying YES with d dollars mints d YES + d NO; the NO go into the pool and the buyer
// gets d + YesOut(x, y, l, d) YES.
func YesOut(x, y, l, dy float64) float64 {
	u := SolveG((y + dy) / l)
	return x - l*H(u)
}

// NoOut is how many NO tickets leave the pool when dx YES tickets are added.
func NoOut(x, y, l, dx float64) float64 {
	u := SolveH((x + dx) / l)
	return y - l*G(u)
}

// CashForYes is how many dollars selling a YES tickets returns, before fees.
// The pool takes the a YES, hands back c NO, and c YES + c NO are burned for c dollars.
func CashForYes(x, y, l, a float64) float64 {
	z := clampZ((y - x - a) / l)
	return y - l*G(z)
}

// CashForNo is how many dollars selling a NO tickets returns, before fees.
func CashForNo(x, y, l, a float64) float64 {
	z := clampZ((y - x + a) / l)
	return x - l*H(z)
}

// DecayedLiquidity is L0·√(secondsLeft), with at least one second left.
func DecayedLiquidity(l0 float64, secondsLeft int64) float64 {
	if secondsLeft < 1 {
		secondsLeft = 1
	}
	return l0 * math.Sqrt(float64(secondsLeft))
}

// ---- pricing models used to open markets and to show a fair price ----

// SecsPerYear is 365.25 days.
const SecsPerYear = 365.25 * 24 * 3600

// ChanceAbove is the lognormal chance that a price now at `price` ends at or above
// `level` after `years`, with yearly volatility `sigma`: N(d2) with no interest rate.
func ChanceAbove(price, level, sigma, years float64) float64 {
	if !(years > 0) || !(sigma > 0) {
		if price >= level {
			return 1
		}
		return 0
	}
	v := sigma * math.Sqrt(years)
	return Phi((math.Log(price/level) - v*v/2) / v)
}

// ChanceVolAbove is the chance that realized volatility ends at or above `strike`,
// when log(realized/expected) is normal with standard deviation `nu` and mean −nu²/2
// (so the expected realized volatility is `expected`).
func ChanceVolAbove(expected, strike, nu float64) float64 {
	if !(nu > 0) || !(expected > 0) || !(strike > 0) {
		if expected >= strike {
			return 1
		}
		return 0
	}
	return Phi((math.Log(expected/strike) - nu*nu/2) / nu)
}
