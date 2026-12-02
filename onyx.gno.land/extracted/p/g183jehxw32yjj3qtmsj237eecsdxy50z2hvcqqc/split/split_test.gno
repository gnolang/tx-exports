package split

import "testing"

func expectShares(t *testing.T, got, want []int64) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("len = %d, want %d", len(got), len(want))
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("share[%d] = %d, want %d (got %v)", i, got[i], want[i], got)
		}
	}
}

func TestEqualSharesExact(t *testing.T) {
	expectShares(t, EqualShares(90, 3), []int64{30, 30, 30})
}

func TestEqualSharesRemainder(t *testing.T) {
	// 100 / 3 = 33 remainder 1: the first share absorbs the extra unit.
	expectShares(t, EqualShares(100, 3), []int64{34, 33, 33})
	// 10 / 4 = 2 remainder 2.
	expectShares(t, EqualShares(10, 4), []int64{3, 3, 2, 2})
}

func TestEqualSharesSingleAndZero(t *testing.T) {
	expectShares(t, EqualShares(7, 1), []int64{7})
	expectShares(t, EqualShares(0, 3), []int64{0, 0, 0})
}

func TestWeightedShares(t *testing.T) {
	expectShares(t, WeightedShares(100, []int64{2, 1, 1}), []int64{50, 25, 25})
	// Largest remainder: 100 * [1,1,1]/3 -> 34,33,33 (tie -> lowest index).
	expectShares(t, WeightedShares(100, []int64{1, 1, 1}), []int64{34, 33, 33})
	// Zero weight receives zero.
	expectShares(t, WeightedShares(50, []int64{1, 0, 1}), []int64{25, 0, 25})
}

func TestConservation(t *testing.T) {
	for _, total := range []int64{0, 1, 2, 3, 17, 100, 99991, 1000000000000} {
		for n := 1; n <= 9; n++ {
			if s := Sum(EqualShares(total, n)); s != total {
				t.Fatalf("EqualShares(%d, %d) sums to %d", total, n, s)
			}
		}
		if s := Sum(WeightedShares(total, []int64{3, 5, 7, 11})); s != total {
			t.Fatalf("WeightedShares(%d, [3 5 7 11]) sums to %d", total, s)
		}
	}
}
