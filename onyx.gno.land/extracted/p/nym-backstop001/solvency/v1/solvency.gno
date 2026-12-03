// Package solvency holds Backstop's pure math: overflow-safe mul-div,
// backing ratios, premium quotes and linear premium accrual.
//
// All amounts are int64 ugnot. Every a*b/c goes through MulDiv/MulDivUp,
// which use an exact 128-bit intermediate and panic instead of wrapping.
// See docs/SPEC.md §11.
package solvency

import "math/bits"

const (
	// BpsDenom is 100% in basis points.
	BpsDenom int64 = 10000
	// SecondsPerDay and DaysPerYear define premium time units (SPEC §10).
	SecondsPerDay int64 = 86400
	DaysPerYear   int64 = 365
	// AccrualScale is the fixed-point scale of Accrual rates (ugnot/sec * scale).
	AccrualScale int64 = 1_000_000
	maxInt64           = uint64(1<<63 - 1)
)

// MulDiv returns floor(a*b/c). It panics on negative inputs, c == 0 or a
// result that does not fit in int64.
func MulDiv(a, b, c int64) int64 {
	q, _ := muldiv(a, b, c)
	return q
}

// MulDivUp returns ceil(a*b/c) with the same rules as MulDiv.
func MulDivUp(a, b, c int64) int64 {
	q, r := muldiv(a, b, c)
	if r != 0 {
		if q == int64(maxInt64) {
			panic("solvency: overflow")
		}
		q++
	}
	return q
}

func muldiv(a, b, c int64) (int64, uint64) {
	if a < 0 || b < 0 || c <= 0 {
		panic("solvency: muldiv needs a,b >= 0 and c > 0")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(c) {
		panic("solvency: overflow")
	}
	q, r := bits.Div64(hi, lo, uint64(c))
	if q > maxInt64 {
		panic("solvency: overflow")
	}
	return int64(q), r
}

// BackingBps returns holds/owes in basis points, uncapped (12000 = 120%).
// A contract that owes nothing is fully backed by definition.
func BackingBps(holds, owes int64) int64 {
	if owes <= 0 {
		return BpsDenom
	}
	if holds <= 0 {
		return 0
	}
	return MulDiv(holds, BpsDenom, owes)
}

// CapBps clamps a ratio to [0, 10000] for display and payout math.
func CapBps(bps int64) int64 {
	if bps < 0 {
		return 0
	}
	if bps > BpsDenom {
		return BpsDenom
	}
	return bps
}

// Premium quotes the one-off premium for covering amount for days at an
// annual rate (bps). Rounded up: the pool never undercharges.
func Premium(amount, rateBpsPerYear int64, days int) int64 {
	if amount <= 0 || rateBpsPerYear <= 0 || days <= 0 {
		return 0
	}
	return MulDivUp(amount, rateBpsPerYear*int64(days), BpsDenom*DaysPerYear)
}

// LossBps is the missing share of each deposit at a given backing.
func LossBps(backingBps int64) int64 {
	return BpsDenom - CapBps(backingBps)
}

// PoolRatioBps is how much of the required payout the pool can fund.
func PoolRatioBps(available, required int64) int64 {
	if required <= 0 {
		return BpsDenom
	}
	if available <= 0 {
		return 0
	}
	if available >= required {
		return BpsDenom
	}
	return MulDiv(available, BpsDenom, required)
}

// Payout = covered * lossBps * poolRatioBps, rounded down (SPEC §7.7).
func Payout(covered, lossBps, poolRatioBps int64) int64 {
	if covered <= 0 {
		return 0
	}
	return MulDiv(MulDiv(covered, CapBps(lossBps), BpsDenom), CapBps(poolRatioBps), BpsDenom)
}
