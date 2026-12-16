// Package odds holds the pure, stateless math behind Clarity markets.
// It has no storage and no side effects, so it can be audited and tested alone.
//
// Pricing model: pool-share (parimutuel). Every Yes/No stake goes into a pool.
//
//	implied Yes probability = YesPool / (YesPool + NoPool)
//	winner payout           = stake * TotalPool / WinningPool
//
// Payouts across all winners sum to at most TotalPool, so the realm can never
// owe more than it holds.
package odds

import "math/bits"

// BPS is the basis-point denominator (10_000 = 100%).
const BPS uint64 = 10_000

// YesBps returns the implied probability of Yes in basis points.
// An empty market is 50/50.
func YesBps(yes, no uint64) uint64 {
	total := yes + no
	if total == 0 {
		return BPS / 2
	}
	hi, lo := bits.Mul64(yes, BPS)
	q, _ := bits.Div64(hi, lo, total)
	return q
}

// Payout returns stake * totalPool / winPool, rounded down, using 128-bit
// intermediate math so large pools cannot overflow.
// Requires stake <= winPool <= totalPool and winPool > 0.
func Payout(stake, winPool, totalPool uint64) uint64 {
	if winPool == 0 {
		panic("odds: empty winning pool")
	}
	if stake > winPool || winPool > totalPool {
		panic("odds: invalid pool state")
	}
	hi, lo := bits.Mul64(stake, totalPool)
	q, _ := bits.Div64(hi, lo, winPool)
	return q
}
