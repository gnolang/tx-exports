// Package qf is the pure math behind Versura's quadratic funding.
//
// It holds no state and moves no coins. All arithmetic is integer-only:
// amounts are in ugnot (1 GNOT = 1,000,000 ugnot) and intermediate values
// use 256-bit integers, because squared scores overflow 64 bits.
//
// For one project, with donor totals d_i:
//
//	S = sum_i isqrt(d_i * K^2)        (K = 1e6, so S ~ K * sum sqrt(d_i))
//	D = sum_i d_i
//	E = max(0, S^2/K^2 - D)           (the "excess" that broad support earns)
//
// A project's match is pool * E / sum(E), floored. The sum of all matches
// never exceeds the pool; the remainder is refundable to the organizer.
package qf

import (
	"gno.land/p/onbloc/uint256/v0"
)

// K is the fixed-point scale applied before taking square roots.
const K uint64 = 1_000_000

// ISqrt returns floor(sqrt(n)) exactly, using Newton's method.
func ISqrt(n *uint256.Uint) *uint256.Uint {
	if n.IsZero() {
		return uint256.NewUint(0)
	}
	one := uint256.NewUint(1)
	// Start above the root: 2^ceil(bitlen/2) >= sqrt(n).
	x := new(uint256.Uint).Lsh(one, uint((n.BitLen()+1)/2))
	for {
		// y = (x + n/x) / 2
		y := new(uint256.Uint).Div(n, x)
		y.Add(y, x)
		y.Rsh(y, 1)
		if !y.Lt(x) {
			return x
		}
		x = y
	}
}

// SqrtScaled returns isqrt(amount * K^2) = floor(K * sqrt(amount)).
func SqrtScaled(amount uint64) uint64 {
	n := uint256.NewUint(amount)
	n.Mul(n, uint256.NewUint(K))
	n.Mul(n, uint256.NewUint(K))
	return ISqrt(n).Uint64()
}

// ScoreDelta is the change to S when a donor's total to a project goes
// from a to b (b >= a). Always sum a donor's gifts before calling this.
func ScoreDelta(a, b uint64) uint64 {
	if b < a {
		panic("qf: total cannot decrease")
	}
	return SqrtScaled(b) - SqrtScaled(a)
}

// Excess returns max(0, S^2/K^2 - D), floored. It is the project's weight
// in the matching split. Flooring can push a single-donor project a hair
// below zero, so the result is clamped at 0.
func Excess(s, d uint64) uint64 {
	sq := uint256.NewUint(s)
	sq.Mul(sq, sq)
	kk := uint256.NewUint(K)
	kk.Mul(kk, kk)
	sq.Div(sq, kk)
	dd := uint256.NewUint(d)
	if !sq.Gt(dd) {
		return 0
	}
	return sq.Sub(sq, dd).Uint64()
}

// Allocate splits pool across projects in proportion to excess, flooring
// every division. If maxBps > 0, each match is capped at pool*maxBps/10000
// once, with no redistribution. It returns each match and the refund
// (pool minus everything allocated: cap excess plus rounding dust).
// If every excess is 0 nothing is allocated and the whole pool is refunded.
func Allocate(pool uint64, excess []uint64, maxBps uint64) (matches []uint64, refund uint64) {
	if maxBps > 10000 {
		panic("qf: maxBps above 10000")
	}
	matches = make([]uint64, len(excess))
	total := uint256.NewUint(0)
	for _, e := range excess {
		total.Add(total, uint256.NewUint(e))
	}
	if total.IsZero() {
		return matches, pool
	}
	var capAmt uint64
	if maxBps > 0 {
		c := uint256.NewUint(pool)
		c.Mul(c, uint256.NewUint(maxBps))
		c.Div(c, uint256.NewUint(10000))
		capAmt = c.Uint64()
	}
	var allocated uint64
	for i, e := range excess {
		m := uint256.NewUint(pool)
		m.Mul(m, uint256.NewUint(e))
		m.Div(m, total)
		v := m.Uint64()
		if maxBps > 0 && v > capAmt {
			v = capAmt
		}
		matches[i] = v
		allocated += v
	}
	return matches, pool - allocated
}
