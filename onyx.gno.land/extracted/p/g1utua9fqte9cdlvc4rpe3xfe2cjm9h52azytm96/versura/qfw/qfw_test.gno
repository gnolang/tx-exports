package qfw

import (
	"testing"

	"gno.land/p/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/qf"
)

func mustPanic(t *testing.T, name string, f func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: expected a panic", name)
		}
	}()
	f()
}

func TestFullWeightEqualsQf(t *testing.T) {
	for _, tot := range []uint64{0, 1, 7, 100_000, 1_000_000, 2_345_678, 5_000_000, 99_999_999_999} {
		if got, want := ScoreDelta(0, tot, FullBps), qf.ScoreDelta(0, tot); got != want {
			t.Fatalf("score %d: %d != %d", tot, got, want)
		}
		if got := MoneyDelta(0, tot, FullBps); got != tot {
			t.Fatalf("money %d: %d", tot, got)
		}
	}
}

func TestZeroWeightAddsNothing(t *testing.T) {
	if ScoreDelta(0, 4_000_000, 0) != 0 || MoneyDelta(0, 4_000_000, 0) != 0 {
		t.Fatal("zero weight must add nothing")
	}
}

func TestHalfWeightScalesScoreByHalfAndMoneyByQuarter(t *testing.T) {
	s, d := ScoreDelta(0, 4_000_000, 5000), MoneyDelta(0, 4_000_000, 5000)
	if s != qf.ScoreDelta(0, 4_000_000)/2 || d != 1_000_000 {
		t.Fatalf("got s=%d d=%d", s, d)
	}
}

func TestStepsAddUpToTheTotal(t *testing.T) {
	steps := []uint64{0, 300_000, 1_000_000, 1_000_001, 2_500_000, 5_000_000}
	for _, bps := range []uint64{1, 2500, 5000, 9999, 10000} {
		var s, d uint64
		for i := 1; i < len(steps); i++ {
			s += ScoreDelta(steps[i-1], steps[i], bps)
			d += MoneyDelta(steps[i-1], steps[i], bps)
		}
		if s != scoreTerm(5_000_000, bps) || d != moneyTerm(5_000_000, bps) {
			t.Fatalf("bps %d: telescoping broke (s=%d d=%d)", bps, s, d)
		}
	}
}

func TestLoneBackerEarnsNothingAtAnyWeight(t *testing.T) {
	for _, bps := range []uint64{1, 2500, 5000, 9999, 10000} {
		s, d := ScoreDelta(0, 3_000_000, bps), MoneyDelta(0, 3_000_000, bps)
		if qf.Excess(s, d) != 0 {
			t.Fatalf("bps %d: lone backer got excess", bps)
		}
	}
}

func TestTwoHalfWeightBackersAreNotZero(t *testing.T) {
	s := 2 * ScoreDelta(0, 1_000_000, 5000)
	d := 2 * MoneyDelta(0, 1_000_000, 5000)
	if qf.Excess(s, d) == 0 {
		t.Fatal("two half-weight backers must earn some excess")
	}
}

func TestRejectsBadInput(t *testing.T) {
	mustPanic(t, "weight above 10000", func() { ScoreDelta(0, 1, 10001) })
	mustPanic(t, "money weight above 10000", func() { MoneyDelta(0, 1, 10001) })
	mustPanic(t, "decreasing total", func() { ScoreDelta(5, 4, 10000) })
}
