package qf

import (
	"testing"

	"gno.land/p/onbloc/uint256/v0"
)

const gnot = uint64(1_000_000)

// project builds S and D for a project from its donors' totals.
func project(donors ...uint64) (s, d uint64) {
	for _, amt := range donors {
		s += ScoreDelta(0, amt)
		d += amt
	}
	return
}

func repeat(amt uint64, n int) []uint64 {
	out := make([]uint64, n)
	for i := range out {
		out[i] = amt
	}
	return out
}

func excessOf(donors ...uint64) uint64 {
	s, d := project(donors...)
	return Excess(s, d)
}

func eq(t *testing.T, name string, got, want uint64) {
	t.Helper()
	if got != want {
		t.Fatalf("%s: got %d, want %d", name, got, want)
	}
}

func TestISqrt(t *testing.T) {
	cases := []struct{ n, want string }{
		{"0", "0"}, {"1", "1"}, {"2", "1"}, {"3", "1"}, {"4", "2"},
		{"15", "3"}, {"16", "4"}, {"17", "4"},
		{"1000000000000", "1000000"},
		{"999999999999", "999999"},
		{"1000000000001", "1000000"},
		// 10^24 scale and above 64 bits
		{"1000000000000000000000000", "1000000000000"},
		{"999999999999999999999999", "999999999999"},
		{"1000000000000000000000001", "1000000000000"},
		{"340282366920938463463374607431768211456", "18446744073709551616"}, // 2^128 -> 2^64
		{"340282366920938463463374607431768211455", "18446744073709551615"}, // 2^128-1
	}
	for _, c := range cases {
		n := uint256.MustFromDecimal(c.n)
		got := ISqrt(n).Dec()
		if got != c.want {
			t.Fatalf("ISqrt(%s) = %s, want %s", c.n, got, c.want)
		}
	}
}

// Every k in a range: ISqrt(k*k) == k, ISqrt(k*k-1) == k-1, ISqrt(k*k+1) == k.
func TestISqrtNeighbours(t *testing.T) {
	for k := uint64(1); k < 3000; k += 7 {
		sq := uint256.NewUint(k)
		sq.Mul(sq, sq)
		eq(t, "perfect", ISqrt(sq).Uint64(), k)
		below := new(uint256.Uint).Sub(sq, uint256.NewUint(1))
		eq(t, "below", ISqrt(below).Uint64(), k-1)
		above := new(uint256.Uint).Add(sq, uint256.NewUint(1))
		eq(t, "above", ISqrt(above).Uint64(), k)
	}
}

// Vector 1: pool 100; A = 10x1, B = 1x10 -> A 100, B 0.
func TestVector1(t *testing.T) {
	eA := excessOf(repeat(1*gnot, 10)...)
	eB := excessOf(10 * gnot)
	eq(t, "E_A", eA, 90*gnot)
	eq(t, "E_B", eB, 0)
	m, refund := Allocate(100*gnot, []uint64{eA, eB}, 0)
	eq(t, "match A", m[0], 100*gnot)
	eq(t, "match B", m[1], 0)
	eq(t, "refund", refund, 0)
	// payouts: A 110, B 10
	eq(t, "payout A", 10*gnot+m[0], 110*gnot)
	eq(t, "payout B", 10*gnot+m[1], 10*gnot)
}

// Vector 2: pool 84; A = 4x1, C = 9x1 -> E 12 and 72, matches 12 and 72.
func TestVector2(t *testing.T) {
	eA := excessOf(repeat(1*gnot, 4)...)
	eC := excessOf(repeat(1*gnot, 9)...)
	eq(t, "E_A", eA, 12*gnot)
	eq(t, "E_C", eC, 72*gnot)
	m, refund := Allocate(84*gnot, []uint64{eA, eC}, 0)
	eq(t, "match A", m[0], 12*gnot)
	eq(t, "match C", m[1], 72*gnot)
	eq(t, "refund", refund, 0)
}

// Vector 3: as 2 with maxBps 5000 -> cap 42; A 12, C 42, refund 30.
func TestVector3(t *testing.T) {
	eA := excessOf(repeat(1*gnot, 4)...)
	eC := excessOf(repeat(1*gnot, 9)...)
	m, refund := Allocate(84*gnot, []uint64{eA, eC}, 5000)
	eq(t, "match A", m[0], 12*gnot)
	eq(t, "match C", m[1], 42*gnot)
	eq(t, "refund", refund, 30*gnot)
}

// Vector 4: two 1 GNOT gifts by one donor equal one 2 GNOT gift.
func TestVector4(t *testing.T) {
	eq(t, "isqrt(2e18)", ISqrt(uint256.MustFromDecimal("2000000000000000000")).Uint64(), 1414213562)
	// incremental: 0 -> 1 -> 2 GNOT
	inc := ScoreDelta(0, 1*gnot) + ScoreDelta(1*gnot, 2*gnot)
	eq(t, "incremental S", inc, SqrtScaled(2*gnot))
	eq(t, "S for 2 GNOT", SqrtScaled(2*gnot), 1414213562)
}

// Vector 5: no donations -> all matches 0, whole pool refundable.
func TestVector5(t *testing.T) {
	m, refund := Allocate(50*gnot, []uint64{0, 0, 0}, 0)
	for _, v := range m {
		eq(t, "match", v, 0)
	}
	eq(t, "refund", refund, 50*gnot)
	m, refund = Allocate(50*gnot, nil, 0)
	eq(t, "no projects refund", refund, 50*gnot)
}

// Vector 6 (cap on a donor's total) is enforced by the realm; see its filetests.

func TestSingleDonorNeverPositive(t *testing.T) {
	for _, amt := range []uint64{1, 2, 3, 7, 999999, 1 * gnot, 3 * gnot, 7 * gnot, 123456789, 1000 * gnot} {
		eq(t, "single donor excess", excessOf(amt), 0)
	}
}

func TestSumNeverExceedsPool(t *testing.T) {
	pools := []uint64{1, 7, 999, 100 * gnot, 84*gnot + 13}
	sets := [][]uint64{
		{12 * gnot, 72 * gnot},
		{1, 1, 1},
		{5, 0, 9, 3},
		{333333, 666667, 1},
		{90 * gnot, 0, 17},
	}
	for _, p := range pools {
		for _, e := range sets {
			for _, bps := range []uint64{0, 1, 3333, 5000, 10000} {
				m, refund := Allocate(p, e, bps)
				var sum uint64
				for _, v := range m {
					sum += v
				}
				if sum > p {
					t.Fatalf("sum %d exceeds pool %d", sum, p)
				}
				eq(t, "matches + refund = pool", sum+refund, p)
			}
		}
	}
}

// A new distinct donor never lowers a project's weight.
func TestNewDonorNeverLowersWeight(t *testing.T) {
	donors := []uint64{}
	prev := uint64(0)
	for i := 0; i < 40; i++ {
		donors = append(donors, uint64(1+(i*37)%11)*gnot)
		e := excessOf(donors...)
		if e < prev {
			t.Fatalf("weight fell from %d to %d at donor %d", prev, e, i)
		}
		prev = e
	}
}

// Incremental S/D updates equal recomputing from scratch.
func TestIncrementalMatchesRecompute(t *testing.T) {
	gifts := []uint64{1 * gnot, 250000, 3 * gnot, 1, 999999, 4 * gnot}
	var s, d, total uint64
	for _, g := range gifts {
		a := total
		total += g
		s += ScoreDelta(a, total)
		d += g
	}
	eq(t, "S", s, SqrtScaled(total))
	eq(t, "D", d, total)
}

// Splitting one gift across names raises the weight: the known weakness.
func TestSplittingAcrossNamesRaisesWeight(t *testing.T) {
	one := excessOf(10 * gnot)
	five := excessOf(repeat(2*gnot, 5)...)
	if five <= one {
		t.Fatalf("expected split to raise weight: %d vs %d", five, one)
	}
}
