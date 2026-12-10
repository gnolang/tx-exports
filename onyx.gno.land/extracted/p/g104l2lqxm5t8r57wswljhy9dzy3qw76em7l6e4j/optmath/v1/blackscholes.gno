package optmath

import "math"

// Greeks are the sensitivities of an option price. Theta is per unit of time
// (negative for a long vanilla) and Vega is per 1.00 of sigma.
type Greeks struct {
	Delta, Gamma, Vega, Theta float64
}

func checkInputs(S, K, sigma float64) {
	if !(S > 0) || !(K > 0) {
		panic("optmath: S and K must be positive")
	}
	if !(sigma > 0) {
		panic("optmath: sigma must be positive")
	}
}

// D1D2 returns the Black-Scholes d1 and d2 for r = 0. T must be positive.
func D1D2(S, K, sigma, T float64) (d1, d2 float64) {
	checkInputs(S, K, sigma)
	if !(T > 0) {
		panic("optmath: D1D2 needs T > 0")
	}
	v := sigma * math.Sqrt(T)
	d1 = (math.Log(S/K) + 0.5*v*v) / v
	return d1, d1 - v
}

// Call is the Black-Scholes price of a European call. For T <= 0 it returns
// the intrinsic value max(S − K, 0).
func Call(S, K, sigma, T float64) float64 {
	checkInputs(S, K, sigma)
	if T <= 0 {
		return math.Max(S-K, 0)
	}
	d1, d2 := D1D2(S, K, sigma, T)
	return S*NormCDF(d1) - K*NormCDF(d2)
}

// Put is the Black-Scholes price of a European put. For T <= 0 it returns the
// intrinsic value max(K − S, 0).
func Put(S, K, sigma, T float64) float64 {
	checkInputs(S, K, sigma)
	if T <= 0 {
		return math.Max(K-S, 0)
	}
	d1, d2 := D1D2(S, K, sigma, T)
	return K*NormCDF(-d2) - S*NormCDF(-d1)
}

// CallGreeks returns the Greeks of a European call. For T <= 0 only Delta is
// set (1 in the money, 0 otherwise).
func CallGreeks(S, K, sigma, T float64) Greeks {
	checkInputs(S, K, sigma)
	if T <= 0 {
		if S > K {
			return Greeks{Delta: 1}
		}
		return Greeks{}
	}
	g := commonGreeks(S, K, sigma, T)
	d1, _ := D1D2(S, K, sigma, T)
	g.Delta = NormCDF(d1)
	return g
}

// PutGreeks returns the Greeks of a European put. For T <= 0 only Delta is
// set (−1 in the money, 0 otherwise).
func PutGreeks(S, K, sigma, T float64) Greeks {
	checkInputs(S, K, sigma)
	if T <= 0 {
		if S < K {
			return Greeks{Delta: -1}
		}
		return Greeks{}
	}
	g := commonGreeks(S, K, sigma, T)
	d1, _ := D1D2(S, K, sigma, T)
	g.Delta = NormCDF(d1) - 1
	return g
}

// commonGreeks fills Gamma, Vega and Theta, which are equal for calls and
// puts when r = 0.
func commonGreeks(S, K, sigma, T float64) Greeks {
	d1, _ := D1D2(S, K, sigma, T)
	sqrtT := math.Sqrt(T)
	pdf := NormPDF(d1)
	return Greeks{
		Gamma: pdf / (S * sigma * sqrtT),
		Vega:  S * pdf * sqrtT,
		Theta: -S * pdf * sigma / (2 * sqrtT),
	}
}

// CallSpread prices a long K call and a short L call (K < L). Its value is
// always between 0 and L − K.
func CallSpread(S, K, L, sigma, T float64) float64 {
	if !(K < L) {
		panic("optmath: CallSpread needs K < L")
	}
	return Call(S, K, sigma, T) - Call(S, L, sigma, T)
}

// PutSpread prices a long K put and a short L put (K > L). Its value is always
// between 0 and K − L.
func PutSpread(S, K, L, sigma, T float64) float64 {
	if !(K > L) {
		panic("optmath: PutSpread needs K > L")
	}
	return Put(S, K, sigma, T) - Put(S, L, sigma, T)
}

// SpreadGreeks returns the Greeks of a call spread (isCall, K < L) or a put
// spread (K > L): the long leg's Greeks minus the short leg's.
func SpreadGreeks(isCall bool, S, K, L, sigma, T float64) Greeks {
	var a, b Greeks
	if isCall {
		if !(K < L) {
			panic("optmath: call spread needs K < L")
		}
		a, b = CallGreeks(S, K, sigma, T), CallGreeks(S, L, sigma, T)
	} else {
		if !(K > L) {
			panic("optmath: put spread needs K > L")
		}
		a, b = PutGreeks(S, K, sigma, T), PutGreeks(S, L, sigma, T)
	}
	return Greeks{
		Delta: a.Delta - b.Delta,
		Gamma: a.Gamma - b.Gamma,
		Vega:  a.Vega - b.Vega,
		Theta: a.Theta - b.Theta,
	}
}
