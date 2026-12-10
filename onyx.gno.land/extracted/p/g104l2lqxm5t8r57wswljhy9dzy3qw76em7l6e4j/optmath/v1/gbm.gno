package optmath

import (
	"encoding/binary"
	"math"
)

// twoPow53 is 2^53, the number of distinct uniforms a float64 mantissa holds.
const twoPow53 = 9007199254740992.0

// maxUniform is the largest float64 below 1 (1 − 2^-53).
const maxUniform = 1 - 1/twoPow53

// UniformFromHash maps a hash to a uniform draw strictly inside (0, 1): it
// keeps the top 53 bits of the first 8 bytes and centers them in their bin.
//
// For the very last bin, (2^53 − 0.5) / 2^53 rounds up to exactly 1.0 in
// float64, which NormInv rejects. That single value is clamped to the largest
// float64 below 1 so that every possible hash yields a valid draw.
func UniformFromHash(h [32]byte) float64 {
	x := binary.BigEndian.Uint64(h[:8]) >> 11
	u := (float64(x) + 0.5) / twoPow53
	if u >= 1 {
		u = maxUniform
	}
	return u
}

// ZFromHash maps a hash to a standard normal draw.
func ZFromHash(h [32]byte) float64 {
	return NormInv(UniformFromHash(h))
}

// GBMStep moves a price by one risk-neutral geometric Brownian motion step
// with r = 0: S · exp(−sigma²/2 + sigma·z). The −sigma²/2 drift keeps the
// expected price equal to S, so Black-Scholes is the exact fair value.
func GBMStep(S, sigma, z float64) float64 {
	return S * math.Exp(-0.5*sigma*sigma+sigma*z)
}
