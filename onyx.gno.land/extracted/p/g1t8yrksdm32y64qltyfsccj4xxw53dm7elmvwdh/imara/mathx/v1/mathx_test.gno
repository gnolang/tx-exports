package mathx

import "testing"

func TestMulDiv_matches_plain_maths_when_no_overflow(t *testing.T) {
	cases := [][3]uint64{
		{0, 5, 7}, {7, 0, 3}, {10, 10, 3}, {1_000_000, 120_000_000, PriceScale},
		{123_456_789, 987_654, 1_000}, {MaxUint64, 1, 1}, {1 << 32, 1 << 31, 1 << 20},
	}
	for _, c := range cases {
		got, ok := MulDiv(c[0], c[1], c[2])
		if !ok {
			t.Fatalf("MulDiv(%d,%d,%d) not ok", c[0], c[1], c[2])
		}
		if c[0] <= 1<<32 && c[1] <= 1<<32 {
			if want := c[0] * c[1] / c[2]; got != want {
				t.Fatalf("MulDiv(%d,%d,%d)=%d want %d", c[0], c[1], c[2], got, want)
			}
		}
	}
}

func TestMulDiv_handles_products_beyond_64_bits(t *testing.T) {
	// whole GNOT supply (1.333e15 ugnot) at $1,000 per GNOT:
	// the product is ~1.3e26 (beyond 64 bits) but the result fits.
	coll := uint64(1_333_000_000_000_000)
	price := uint64(1_000) * PriceScale
	got, ok := MulDiv(coll, price, PriceScale)
	if !ok || got != coll*1_000 {
		t.Fatalf("got %d ok=%v", got, ok)
	}
	// and a result that cannot fit must be refused, not wrapped
	if _, ok := MulDiv(coll, uint64(1_000_000)*PriceScale, PriceScale); ok {
		t.Fatal("overflowing result must not be ok")
	}
}

func TestMulDiv_refuses_division_by_zero_and_overflowing_results(t *testing.T) {
	if _, ok := MulDiv(1, 1, 0); ok {
		t.Fatal("division by zero must not be ok")
	}
	if _, ok := MulDiv(MaxUint64, MaxUint64, 1); ok {
		t.Fatal("overflowing quotient must not be ok")
	}
}

func TestMulDivUp_rounds_up_only_when_there_is_a_remainder(t *testing.T) {
	if r, _ := MulDivUp(10, 10, 5); r != 20 {
		t.Fatalf("exact division rounded: %d", r)
	}
	if r, _ := MulDivUp(10, 10, 3); r != 34 {
		t.Fatalf("want 34 got %d", r)
	}
	down, _ := MulDiv(7, 13, 5)
	up, _ := MulDivUp(7, 13, 5)
	if up != down+1 {
		t.Fatalf("up=%d down=%d", up, down)
	}
}

func TestICRBps_example_from_PRD(t *testing.T) {
	// 1,000 GNOT at $0.06 = $60 of collateral; 40 IMD of debt -> 150%
	icr, ok := ICRBps(1_000_000_000, 40_000_000, 6_000_000)
	if !ok || icr != 15_000 {
		t.Fatalf("icr=%d ok=%v", icr, ok)
	}
	if icr, _ := ICRBps(1, 0, 1); icr != MaxUint64 {
		t.Fatal("no debt must be infinite ICR")
	}
}

func TestNICR_does_not_depend_on_price(t *testing.T) {
	a, _ := NICR(2_000_000, 1_000_000)
	b, _ := NICR(4_000_000, 2_000_000)
	if a != b || a != 2*NICRScale {
		t.Fatalf("a=%d b=%d", a, b)
	}
}

func TestGnotForUsd_never_pays_more_than_a_dollar_per_IMD(t *testing.T) {
	// $1 at $0.03 per GNOT, rounding down
	g, ok := GnotForUsd(1_000_000, 3_000_000)
	if !ok || g != 33_333_333 {
		t.Fatalf("g=%d", g)
	}
	v, _ := CollValue(g, 3_000_000)
	if v > 1_000_000 {
		t.Fatalf("redeemer would get %d micro-USD for 1 IMD", v)
	}
}

func TestCheckedAddSub(t *testing.T) {
	if _, ok := AddChecked(MaxUint64, 1); ok {
		t.Fatal("overflow not caught")
	}
	if _, ok := SubChecked(1, 2); ok {
		t.Fatal("underflow not caught")
	}
}
