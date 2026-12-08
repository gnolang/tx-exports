// Package pmamm implements the binary Gaussian prediction-market AMM.
package pmamm

import "math"

func Phi(z float64) float64 {
	return 0.5 * math.Erfc(-z/math.Sqrt2)
}

func Pdf(z float64) float64 {
	return 0.3989422804014327 * math.Exp(-0.5*z*z)
}

func ReqY(z, liquidity float64) float64 {
	return liquidity * (Pdf(z) + z*Phi(z))
}

func ReqX(z, liquidity float64) float64 {
	return ReqY(-z, liquidity)
}

func Invariant(x, y, liquidity float64) float64 {
	// Evaluate against the smaller reserve to avoid cancellation in the tails.
	if y > x {
		return ReqX((y-x)/liquidity, liquidity) - x
	}
	return ReqY((y-x)/liquidity, liquidity) - y
}

func PriceYesBps(x, y int64, liquidity float64) int64 {
	return int64(math.Round(10_000 * Phi(float64(y-x)/liquidity)))
}

func LiquidityAt(initial float64, opened, now, closes int64) float64 {
	if closes <= opened || now >= closes {
		return 0
	}
	if now <= opened {
		return initial
	}
	return initial * math.Sqrt(float64(closes-now)/float64(closes-opened))
}

func Rescale(p Pool, liquidity float64) (Pool, int64, int64) {
	if !(liquidity > 0 && liquidity <= p.L) {
		panic("invalid liquidity")
	}
	fraction := liquidity / p.L
	next := Pool{
		X: int64(math.Ceil(float64(p.X) * fraction)),
		Y: int64(math.Ceil(float64(p.Y) * fraction)),
		L: liquidity,
	}
	return next, p.X - next.X, p.Y - next.Y
}
