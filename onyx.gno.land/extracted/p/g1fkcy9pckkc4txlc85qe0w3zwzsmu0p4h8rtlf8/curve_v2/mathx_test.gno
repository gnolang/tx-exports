package curve_v2

import "testing"

func TestMulDivFloor(t *testing.T) {
	cases := []struct {
		a, b, d, want uint64
		ok            bool
	}{
		{10, 10, 3, 33, true},
		{0, 5, 7, 0, true},
		{maxUint64, maxUint64, maxUint64, maxUint64, true},
		{maxUint64, 2, 4, maxUint64 / 2, true},
		{1 << 40, 1 << 40, 1 << 20, 1 << 60, true},
		{1_073_000_000_000_000, 10_240_000, 2_730_000_000_000_00, 40247326, true},
		{maxUint64, maxUint64, 1, 0, false}, // quotient does not fit
		{1 << 63, 4, 2, 0, false},           // 2^65/2 = 2^64 does not fit
		{5, 5, 0, 0, false},                 // zero divisor
	}
	for i, c := range cases {
		got, ok := mulDivFloor(c.a, c.b, c.d)
		if ok != c.ok || (ok && got != c.want) {
			t.Fatalf("case %d: got (%d,%v) want (%d,%v)", i, got, ok, c.want, c.ok)
		}
	}
}

func TestMulDivCeil(t *testing.T) {
	if got, ok := mulDivCeil(10, 10, 3); !ok || got != 34 {
		t.Fatalf("ceil(100/3): %d %v", got, ok)
	}
	if got, ok := mulDivCeil(10, 10, 4); !ok || got != 25 {
		t.Fatalf("exact division must not round up: %d %v", got, ok)
	}
	// Rounding up past the top of the range must report overflow.
	if _, ok := mulDivCeil(maxUint64, maxUint64, maxUint64-1); ok {
		t.Fatalf("expected overflow")
	}
	if _, ok := mulDivCeil(1, 1, 0); ok {
		t.Fatalf("zero divisor must fail")
	}
}

func TestFeeCeil(t *testing.T) {
	cases := []struct{ amount, bps, want uint64 }{
		{0, 100, 0},
		{1, 100, 1}, // rounds up
		{100, 100, 1},
		{101, 100, 2},
		{10_000, 100, 100},
		{1_000_000, 30, 3_000},
		{1_000_001, 30, 3_001},
		{5, 0, 0},
		{5, 10_000, 5},
		{5, 99_999, 5}, // clamped
		{maxUint64, 10_000, maxUint64},
		{maxUint64, 1_000, maxUint64/10 + 1},
	}
	for i, c := range cases {
		if got := FeeCeil(c.amount, c.bps); got != c.want {
			t.Fatalf("case %d FeeCeil(%d,%d)=%d want %d", i, c.amount, c.bps, got, c.want)
		}
	}
}

func TestAdd(t *testing.T) {
	if s, ok := add(1, 2); !ok || s != 3 {
		t.Fatalf("add small")
	}
	if _, ok := add(maxUint64, 1); ok {
		t.Fatalf("add must report overflow")
	}
}
