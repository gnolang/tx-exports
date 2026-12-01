package payments

import "testing"

func TestSplitConservesTotalAndRounding(t *testing.T) {
	shares, ok := Split(10, []int64{3, 1, 1})
	if !ok || shares[0] != 6 || shares[1] != 2 || shares[2] != 2 {
		t.Fatal("unexpected split")
	}
	shares, ok = Split(5, []int64{1, 1, 1})
	if !ok || shares[0] != 2 || shares[1] != 2 || shares[2] != 1 {
		t.Fatal("leftover units should follow input order")
	}
	const largest int64 = 1<<63 - 1
	shares, ok = Split(largest, []int64{10000, 9999, 500})
	if !ok || shares[0]+shares[1]+shares[2] != largest {
		t.Fatal("allocation should conserve even the largest input")
	}
	if _, ok := Split(10, []int64{1, 0}); ok {
		t.Fatal("zero weight is invalid")
	}
}
