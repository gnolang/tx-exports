// Package raidmath provides overflow-safe 128-bit integer arithmetic,
// proportional bounty distribution, and GNOT formatting utilities for Gno realms.
package raidmath_v5

import "strconv"

const (
	MaxInt64       int64 = 1<<63 - 1
	UgnotPerGnot   int64 = 1000000
	BPSDenominator int64 = 10000
)

func mul64(a, b uint64) (hi, lo uint64) {
	const mask32 = 0xffffffff
	a0, a1 := a&mask32, a>>32
	b0, b1 := b&mask32, b>>32

	p00 := a0 * b0
	p01 := a0 * b1
	p10 := a1 * b0
	p11 := a1 * b1

	mid := (p00 >> 32) + (p01 & mask32) + (p10 & mask32)
	lo = (p00 & mask32) | (mid << 32)
	hi = p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32)
	return hi, lo
}

func div128(hi, lo, den uint64) (q, r uint64) {
	if den == 0 {
		panic("raidmath: division by zero")
	}
	if hi >= den {
		panic("raidmath: quotient overflow")
	}
	r = hi
	for i := 63; i >= 0; i-- {
		carry := r >> 63
		r = (r << 1) | ((lo >> uint(i)) & 1)
		if carry != 0 || r >= den {
			r -= den
			q |= uint64(1) << uint(i)
		}
	}
	return q, r
}

// MulDiv computes floor((amount * num) / den) using exact 128-bit intermediate math.
// Returns 0 when any input is non-positive, and panics if the quotient exceeds MaxInt64.
func MulDiv(amount, num, den int64) int64 {
	if amount <= 0 || num <= 0 || den <= 0 {
		return 0
	}
	hi, lo := mul64(uint64(amount), uint64(num))
	if hi >= uint64(den) {
		panic("raidmath: MulDiv overflow")
	}
	q, _ := div128(hi, lo, uint64(den))
	if q > uint64(MaxInt64) {
		panic("raidmath: MulDiv overflow")
	}
	return int64(q)
}

// BasisPoints computes floor((amount * bps) / 10000) safely.
func BasisPoints(amount, bps int64) int64 {
	return MulDiv(amount, bps, BPSDenominator)
}

// PercentFloor computes floor((part * 100) / total), clamped to [0, 100].
func PercentFloor(part, total int64) int {
	if part <= 0 || total <= 0 {
		return 0
	}
	if part >= total {
		return 100
	}
	return int(MulDiv(part, 100, total))
}

// ClampInt64 clamps v into [lo, hi].
func ClampInt64(v, lo, hi int64) int64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// ClampInt clamps v into [lo, hi].
func ClampInt(v, lo, hi int) int {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// SplitProportional distributes sharePct% of pool proportionally across positive weights
// and returns (shares, remainder) such that sum(shares) + remainder == pool.
func SplitProportional(pool int64, sharePct int64, weights []int64) ([]int64, int64) {
	shares := make([]int64, len(weights))
	if pool <= 0 {
		return shares, 0
	}

	pct := ClampInt64(sharePct, 0, 100)
	distPool := MulDiv(pool, pct, 100)

	var totalWeight uint64
	for _, w := range weights {
		if w > 0 {
			totalWeight += uint64(w)
		}
	}
	if totalWeight == 0 || distPool == 0 {
		return shares, pool
	}

	var allocated int64
	for i, w := range weights {
		if w <= 0 {
			continue
		}
		hi, lo := mul64(uint64(distPool), uint64(w))
		q, _ := div128(hi, lo, totalWeight)
		shares[i] = int64(q)
		allocated += shares[i]
	}

	return shares, pool - allocated
}

// SplitBPS splits pool across basis-point weights summing to <= 10000,
// returning (shares, remainder) such that sum(shares) + remainder == pool.
func SplitBPS(pool int64, bpsWeights []int64) ([]int64, int64) {
	var totalBps int64
	for _, bps := range bpsWeights {
		if bps < 0 {
			panic("raidmath: negative bps weight")
		}
		totalBps += bps
	}
	if totalBps > BPSDenominator {
		panic("raidmath: total bps exceeds 10000")
	}

	shares := make([]int64, len(bpsWeights))
	if pool <= 0 {
		return shares, 0
	}

	var allocated int64
	for i, bps := range bpsWeights {
		if bps == 0 {
			continue
		}
		shares[i] = BasisPoints(pool, bps)
		allocated += shares[i]
	}
	return shares, pool - allocated
}

func padLeftZeros(s string, width int) string {
	for len(s) < width {
		s = "0" + s
	}
	return s
}

func absUgnot(ugnot int64) (neg bool, abs uint64) {
	if ugnot < 0 {
		return true, uint64(-(ugnot + 1)) + 1
	}
	return false, uint64(ugnot)
}

// FormatGNOT formats ugnot truncated to 2 decimal places (e.g. "1.05 GNOT", "-0.50 GNOT").
func FormatGNOT(ugnot int64) string {
	neg, abs := absUgnot(ugnot)
	whole := abs / uint64(UgnotPerGnot)
	frac := (abs % uint64(UgnotPerGnot)) / 10000
	prefix := ""
	if neg {
		prefix = "-"
	}
	return prefix + strconv.FormatUint(whole, 10) + "." + padLeftZeros(strconv.FormatUint(frac, 10), 2) + " GNOT"
}

// FormatGNOTExact formats ugnot with full 6-decimal precision (e.g. "1.000005 GNOT").
func FormatGNOTExact(ugnot int64) string {
	neg, abs := absUgnot(ugnot)
	whole := abs / uint64(UgnotPerGnot)
	frac := abs % uint64(UgnotPerGnot)
	prefix := ""
	if neg {
		prefix = "-"
	}
	return prefix + strconv.FormatUint(whole, 10) + "." + padLeftZeros(strconv.FormatUint(frac, 10), 6) + " GNOT"
}
