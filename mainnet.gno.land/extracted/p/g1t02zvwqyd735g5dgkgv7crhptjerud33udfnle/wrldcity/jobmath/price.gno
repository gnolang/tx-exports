package jobmath

// Rate returns the pay per run of a job for one epoch:
//
//	clamp(base * sqrt(typical / actual), floor, ceiling)
//
// where actual is the number of unique wallets that worked the job in the
// previous epoch. Crowded job: lower pay. Empty job (actual <= 0): ceiling.
//
// Integers only: sqrt(typical/actual) is computed with 3 decimals as
// isqrt(typical * 1_000_000 / actual) / 1000, every division rounding down.
func Rate(base, typical, actual, floor, ceiling int64) int64 {
	if actual <= 0 {
		return ceiling
	}
	rate := base * Isqrt(typical*1_000_000/actual) / 1000
	if rate < floor {
		return floor
	}
	if rate > ceiling {
		return ceiling
	}
	return rate
}

// Isqrt returns the integer square root of n, rounded down (0 for n <= 0).
// Newton's method; the starting value is always >= the root.
func Isqrt(n int64) int64 {
	if n <= 0 {
		return 0
	}
	x := n
	y := (x + 1) / 2
	for y < x {
		x = y
		y = (x + n/x) / 2
	}
	return x
}
