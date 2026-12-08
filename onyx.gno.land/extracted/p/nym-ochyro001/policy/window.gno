package policy

const maxInt64 = int64(^uint64(0) >> 1)

// safeAdd returns (a + b, true) if a + b fits in non-negative int64,
// or (maxInt64, false) on overflow. Assumes a >= 0 and b >= 0.
func safeAdd(a, b int64) (int64, bool) {
	if a < 0 || b < 0 {
		return 0, false
	}
	if a > maxInt64-b {
		return maxInt64, false
	}
	return a + b, true
}

// mul64 returns the exact 128-bit product (hi, lo) of two uint64 values using
// pure 32-bit limbs so it has zero external dependencies across all GnoVM versions.
func mul64(a, b uint64) (hi, lo uint64) {
	const mask32 = 0xffffffff
	a0, a1 := a&mask32, a>>32
	b0, b1 := b&mask32, b>>32

	p0 := a0 * b0
	p1 := a0 * b1
	p2 := a1 * b0
	p3 := a1 * b1

	mid := (p0 >> 32) + (p1 & mask32) + (p2 & mask32)
	lo = (p0 & mask32) | (mid << 32)
	hi = p3 + (p1 >> 32) + (p2 >> 32) + (mid >> 32)
	return hi, lo
}

// mulDivCeil computes ceil(a * b / d) with exact 128-bit intermediate precision
// for 0 <= a <= maxInt64, 0 <= b <= d, d > 0.
// Rounding UP is strictly fail-closed: prior-epoch spend is never under-counted.
func mulDivCeil(a, b, d int64) int64 {
	if a <= 0 || b <= 0 || d <= 0 {
		return 0
	}
	if b >= d {
		return a
	}

	ua := uint64(a)
	ub := uint64(b)
	ud := uint64(d)

	hi, lo := mul64(ua, ub)
	if hi == 0 {
		q := lo / ud
		if lo%ud != 0 {
			q++
		}
		return int64(q)
	}

	// Because b < d, hi < ud is guaranteed so quotient fits cleanly in uint64 (<= a <= maxInt64).
	var q uint64
	rem := hi
	for i := 63; i >= 0; i-- {
		bit := (lo >> uint(i)) & 1
		// Check if (rem << 1 | bit) >= ud without overflowing uint64.
		remHigh := rem >> 63
		rem = (rem << 1) | bit
		if remHigh != 0 || rem >= ud {
			rem -= ud
			q |= uint64(1) << uint(i)
		}
	}
	if rem != 0 {
		q++
	}
	return int64(q)
}

// EffectiveWindowSpend computes the conservative weighted spend inside the
// sliding window ending at currentHeight using two adjacent epochs.
//
// Why this matters:
// A naive fixed-epoch cap resets to 0 at epoch boundary E, allowing an attacker
// to spend 100% at block E*W - 1 and 100% at block E*W + 1 (200% in 2 blocks).
// Weighting the previous epoch by (W - elapsedInCurrentEpoch) / W eliminates
// that 200% boundary double-drain completely.
func EffectiveWindowSpend(p Policy, w WindowState, currentHeight int64) int64 {
	if p.WindowBlocks <= 0 || currentHeight < 0 {
		return 0
	}
	epoch := currentHeight / p.WindowBlocks
	elapsed := currentHeight % p.WindowBlocks
	prevWeight := p.WindowBlocks - elapsed // in [1, WindowBlocks]

	var curSpent, prevSpent int64
	switch {
	case w.SpendCount == 0:
		return 0
	case epoch == w.CurrentEpoch:
		curSpent = w.CurrentEpochSpent
		if w.PrevEpoch == epoch-1 {
			prevSpent = w.PrevEpochSpent
		}
	case epoch == w.CurrentEpoch+1:
		// Rolled forward by 1 epoch: old CurrentEpoch is now PrevEpoch.
		curSpent = 0
		prevSpent = w.CurrentEpochSpent
	case epoch > w.CurrentEpoch+1:
		// More than a full window has elapsed since any spend.
		return 0
	default:
		// Defensive: if currentHeight < w.CurrentEpoch*WindowBlocks (should never happen on-chain).
		return w.CurrentEpochSpent
	}

	weightedPrev := mulDivCeil(prevSpent, prevWeight, p.WindowBlocks)
	total, ok := safeAdd(curSpent, weightedPrev)
	if !ok {
		return maxInt64
	}
	return total
}

// AdvanceWindow rotates WindowState buckets to align with currentHeight
// without recording any new spend.
func AdvanceWindow(p Policy, w *WindowState, currentHeight int64) {
	if p.WindowBlocks <= 0 || currentHeight < 0 {
		return
	}
	epoch := currentHeight / p.WindowBlocks
	if w.SpendCount == 0 {
		w.CurrentEpoch = epoch
		w.CurrentEpochSpent = 0
		w.PrevEpoch = epoch - 1
		w.PrevEpochSpent = 0
		return
	}
	if epoch == w.CurrentEpoch {
		return
	}
	if epoch == w.CurrentEpoch+1 {
		w.PrevEpoch = w.CurrentEpoch
		w.PrevEpochSpent = w.CurrentEpochSpent
		w.CurrentEpoch = epoch
		w.CurrentEpochSpent = 0
		return
	}
	if epoch > w.CurrentEpoch+1 {
		w.PrevEpoch = epoch - 1
		w.PrevEpochSpent = 0
		w.CurrentEpoch = epoch
		w.CurrentEpochSpent = 0
	}
}

// ApplySpend mutates WindowState after a spend of amount at currentHeight has
// been authorized. Callers must run EvaluateSpend first and apply state BEFORE
// moving coins (Checks-Effects-Interactions).
func ApplySpend(p Policy, w *WindowState, currentHeight int64, amount int64) {
	if amount <= 0 {
		return
	}
	AdvanceWindow(p, w, currentHeight)
	w.CurrentEpochSpent, _ = safeAdd(w.CurrentEpochSpent, amount)
	w.TotalSpent, _ = safeAdd(w.TotalSpent, amount)
	w.SpendCount++
	if currentHeight > w.LastSpendHeight {
		w.LastSpendHeight = currentHeight
	}
}
