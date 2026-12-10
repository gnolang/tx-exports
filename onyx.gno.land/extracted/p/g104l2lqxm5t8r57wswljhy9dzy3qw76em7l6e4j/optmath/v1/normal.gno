package optmath

import "math"

// invSqrt2Pi is 1/√(2π), the peak of the standard normal density.
const invSqrt2Pi = 0.3989422804014327

// NormPDF is the standard normal probability density φ(x).
func NormPDF(x float64) float64 {
	return invSqrt2Pi * math.Exp(-0.5*x*x)
}

// NormCDF is the standard normal cumulative distribution N(x).
func NormCDF(x float64) float64 {
	return 0.5 * (1 + math.Erf(x/math.Sqrt2))
}

// NormInv is the inverse of NormCDF. It panics unless 0 < p < 1.
func NormInv(p float64) float64 {
	if !(p > 0 && p < 1) {
		panic("optmath: NormInv needs 0 < p < 1")
	}
	return math.Sqrt2 * math.Erfinv(2*p-1)
}
