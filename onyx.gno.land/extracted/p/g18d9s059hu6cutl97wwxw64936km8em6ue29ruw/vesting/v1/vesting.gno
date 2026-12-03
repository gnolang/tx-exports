// Package vesting — pure linear-vesting math, importable by any realm.
// No state, no coins: deterministic functions only.
package vesting

// Vested returns how much of a linear stream has vested by height h.
// ratePerBlock: ugnot accrued per block. start/end: stream window (inclusive start).
func Vested(ratePerBlock, start, end, h int64) int64 {
	if h < start {
		return 0
	}
	elapsed := h - start
	total := end - start
	if elapsed > total {
		elapsed = total
	}
	if elapsed < 0 {
		elapsed = 0
	}
	return ratePerBlock * elapsed
}

// Unvested returns the portion still locked for the sender at height h.
func Unvested(ratePerBlock, start, end, h int64) int64 {
	total := ratePerBlock * (end - start)
	v := Vested(ratePerBlock, start, end, h)
	if v > total {
		v = total
	}
	return total - v
}

// VestedAt is the same as Vested but clamps the result to amount (safety for rounding callers).
func VestedAt(amount, ratePerBlock, start, end, h int64) int64 {
	v := Vested(ratePerBlock, start, end, h)
	if v > amount {
		v = amount
	}
	return v
}
