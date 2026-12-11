// Package replicator runs Axelrod's ecological simulation (The Evolution of
// Cooperation, 1984, chapter 2) in exact integer arithmetic: a population of
// programs whose shares change each generation by the discrete replicator rule
//
//	share_i' = share_i * f_i / sum_k share_k * f_k,   f_i = sum_j share_j * pay(i, j)
//
// A share is an integer out of One (2^40) and a payoff an integer out of
// PayOne (2^20); products are taken in 128 bits (math/bits), so no float is
// used anywhere and every node computes the same shares bit for bit. The
// population is any game's: the arena's ecology feeds it points per move of
// the prisoner's dilemma, the rps realm feeds it rock, paper and scissors.
package replicator

import (
	"math/bits"
	"strconv"
)

const (
	// One is a whole population: shares always sum to One.
	One uint64 = 1 << 40
	// PayOne is a payoff of 1.
	PayOne uint64 = 1 << 20
	// MaxPay is the largest payoff accepted (just under 16), so that a
	// fitness, sum_j share_j * pay(i, j), always fits in 64 bits.
	MaxPay uint64 = 1<<24 - 1
)

// Equal returns n equal shares that sum to One; the first One mod n shares
// get one unit more.
func Equal(n int) []uint64 {
	if n <= 0 {
		panic("replicator: empty population")
	}
	s := make([]uint64, n)
	q, r := One/uint64(n), One%uint64(n)
	for i := range s {
		s[i] = q
		if uint64(i) < r {
			s[i]++
		}
	}
	return s
}

// Check panics unless shares sum to One and pay is a len(shares) square
// matrix with every payoff at most MaxPay.
func Check(shares []uint64, pay [][]uint64) {
	if Sum(shares) != One {
		panic("replicator: shares do not sum to One")
	}
	if len(pay) != len(shares) {
		panic("replicator: payoff matrix does not match the population")
	}
	for _, row := range pay {
		if len(row) != len(shares) {
			panic("replicator: payoff matrix is not square")
		}
		for _, p := range row {
			if p > MaxPay {
				panic("replicator: payoff above MaxPay")
			}
		}
	}
}

// Sum returns the sum of shares (it panics on overflow).
func Sum(shares []uint64) uint64 {
	var t, c uint64
	for _, s := range shares {
		t, c = bits.Add64(t, s, 0)
		if c != 0 {
			panic("replicator: share overflow")
		}
	}
	return t
}

// Fitness returns f_i = sum_j shares[j] * pay[i][j] for every i, in units of
// One * PayOne. With shares summing to One and payoffs at most MaxPay it
// cannot overflow.
func Fitness(shares []uint64, pay [][]uint64) []uint64 {
	f := make([]uint64, len(shares))
	for i, row := range pay {
		var x uint64
		for j, s := range shares {
			if s != 0 {
				x += s * row[j]
			}
		}
		f[i] = x
	}
	return f
}

// Step replaces shares with the next generation's. Each new share is
// floor(share_i * f_i / F), where F = floor(sum_k share_k * f_k / One) is the
// population's mean fitness. The units the rounding loses or gains (fewer
// than len(shares)) go to the largest share (the lowest index on a tie), so
// the shares still sum to One. If the mean fitness is 0, nothing changes.
// Shares and pay must pass Check; Step does not re-check them.
func Step(shares []uint64, pay [][]uint64) {
	f := Fitness(shares, pay)
	var whi, wlo uint64
	for i, s := range shares {
		hi, lo := bits.Mul64(s, f[i])
		var c uint64
		wlo, c = bits.Add64(wlo, lo, 0)
		whi += hi + c
	}
	mean := whi<<24 | wlo>>40 // (sum_k share_k f_k) / One, below 2^64
	if mean == 0 {
		return
	}
	for i, s := range shares {
		hi, lo := bits.Mul64(s, f[i])
		q, _ := bits.Div64(hi, lo, mean)
		shares[i] = q
	}
	settle(shares)
}

// Run advances shares by gens generations.
func Run(shares []uint64, pay [][]uint64, gens int) {
	for g := 0; g < gens; g++ {
		Step(shares, pay)
	}
}

// Admit returns shares with a newcomer appended at share e (0 < e < One):
// every other share is scaled by (One - e) / One, rounded down, and the
// rounding units go to the largest of them.
func Admit(shares []uint64, e uint64) []uint64 {
	if e == 0 || e >= One {
		panic("replicator: a newcomer's share must be between 0 and One")
	}
	out := make([]uint64, len(shares)+1)
	for i, s := range shares {
		hi, lo := bits.Mul64(s, One-e)
		out[i] = hi<<24 | lo>>40
	}
	out[len(shares)] = e
	var t uint64
	for _, s := range out {
		t += s
	}
	if t != One && len(shares) > 0 {
		k := Largest(shares)
		out[k] += One - t
	}
	return out
}

// Drop sets shares[k] to 0 and scales the others up so they sum to One
// again. It panics if k held the whole population.
func Drop(shares []uint64, k int) {
	rest := One - shares[k]
	if rest == 0 {
		panic("replicator: cannot drop the whole population")
	}
	shares[k] = 0
	for i, s := range shares {
		hi, lo := bits.Mul64(s, One)
		q, _ := bits.Div64(hi, lo, rest)
		shares[i] = q
	}
	settle(shares)
}

// settle gives the difference between One and the sum of shares to the
// largest share (lowest index on a tie).
func settle(shares []uint64) {
	var t uint64
	for _, s := range shares {
		t += s
	}
	if t == One {
		return
	}
	k := Largest(shares)
	if t < One {
		shares[k] += One - t
	} else {
		shares[k] -= t - One
	}
}

// Largest returns the index of the largest share, the lowest on a tie.
func Largest(shares []uint64) int {
	k := 0
	for i, s := range shares {
		if s > shares[k] {
			k = i
		}
	}
	return k
}

// PerMove returns points / moves as a payoff, rounded down: the prisoner's
// dilemma payoff per move of one program against another.
func PerMove(points, moves int64) uint64 {
	if points < 0 || moves <= 0 {
		panic("replicator: bad points or moves")
	}
	hi, lo := bits.Mul64(uint64(points), PayOne)
	if hi >= uint64(moves) {
		panic("replicator: payoff too large")
	}
	q, _ := bits.Div64(hi, lo, uint64(moves))
	if q > MaxPay {
		panic("replicator: payoff above MaxPay")
	}
	return q
}

// Fixed formats a share as a decimal fraction of One with the given number
// of digits after the point, rounded half up: Fixed(One/4, 3) is "0.250".
func Fixed(share uint64, digits int) string {
	if share > One {
		panic("replicator: share above One")
	}
	scale := uint64(1)
	for d := 0; d < digits; d++ {
		scale *= 10
	}
	hi, lo := bits.Mul64(share, scale)
	var c uint64
	lo, c = bits.Add64(lo, One/2, 0)
	hi += c
	x := hi<<24 | lo>>40
	s := strconv.FormatUint(x%scale, 10)
	for len(s) < digits {
		s = "0" + s
	}
	if digits == 0 {
		return strconv.FormatUint(x, 10)
	}
	return strconv.FormatUint(x/scale, 10) + "." + s
}

// Percent formats a share as a percentage with the given digits after the
// point: Percent(One/8, 1) is "12.5%".
func Percent(share uint64, digits int) string {
	if share > One {
		panic("replicator: share above One")
	}
	scale := uint64(100)
	for d := 0; d < digits; d++ {
		scale *= 10
	}
	hi, lo := bits.Mul64(share, scale)
	var c uint64
	lo, c = bits.Add64(lo, One/2, 0)
	hi += c
	x := hi<<24 | lo>>40
	if digits == 0 {
		return strconv.FormatUint(x, 10) + "%"
	}
	div := scale / 100
	s := strconv.FormatUint(x%div, 10)
	for len(s) < digits {
		s = "0" + s
	}
	return strconv.FormatUint(x/div, 10) + "." + s + "%"
}
