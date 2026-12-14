package kimchi

import "testing"

func TestMulDiv(t *testing.T) {
	cases := []struct {
		a, b, c uint64
		want    uint64
		ok      bool
	}{
		{10, 20, 3, 66, true},
		{0, 5, 7, 0, true},
		{5, 5, 0, 0, false},
		// the product needs 128 bits, the quotient fits
		{1 << 62, 1 << 10, 1 << 20, 1 << 52, true},
		// the quotient itself needs more than 64 bits
		{1 << 63, 1 << 63, 1, 0, false},
	}
	for _, c := range cases {
		got, ok := MulDiv(c.a, c.b, c.c)
		if ok != c.ok || got != c.want {
			t.Errorf("MulDiv(%d,%d,%d) = %d,%v want %d,%v", c.a, c.b, c.c, got, ok, c.want, c.ok)
		}
	}
}

func TestImpliedKRW(t *testing.T) {
	// 100,000 USD at 1,400.0000 KRW/USD is 140,000,000 KRW, i.e. 14,000,000,000 in e2
	got, err := ImpliedKRW(100_000*USDScale, 1_400*FXScale)
	if err != nil || got != 14_000_000_000 {
		t.Fatalf("got %d, %v", got, err)
	}
	// 0.25 USD at 1,412.3456 is 353.0864 KRW, rounded down to 353.08
	got, err = ImpliedKRW(250_000, 14_123_456)
	if err != nil || got != 35_308 {
		t.Fatalf("got %d, %v", got, err)
	}
	// a plain int64 product overflows above about 650,000 USD per coin at
	// 1,400 KRW; MulDiv keeps it exact: 1,000,000 USD at 1,500 KRW
	// (1e12 x 1.5e7 = 1.5e19 > 9.2e18) is 1,500,000,000 KRW
	got, err = ImpliedKRW(1_000_000*USDScale, 1_500*FXScale)
	if err != nil || got != 150_000_000_000 {
		t.Fatalf("got %d, %v", got, err)
	}
	if _, err := ImpliedKRW(0, 1); err != ErrNonPositive {
		t.Fatalf("want ErrNonPositive, got %v", err)
	}
	if _, err := ImpliedKRW(1, 1); err != ErrNonPositive {
		t.Fatalf("a result that rounds to 0 must be rejected, got %v", err)
	}
}

func TestPremiumPPM(t *testing.T) {
	cases := []struct {
		price, ref, want int64
	}{
		{101, 100, 10_000},  // +1%
		{99, 100, -10_000},  // -1%
		{100, 100, 0},       // flat
		{1, 3, -666_666},    // rounded toward zero
		{2, 3, -333_333},    // rounded toward zero
		{4, 3, 333_333},     // rounded toward zero
		{300, 100, 2 * PPM}, // +200%
	}
	for _, c := range cases {
		got, err := PremiumPPM(c.price, c.ref)
		if err != nil || got != c.want {
			t.Errorf("PremiumPPM(%d,%d) = %d,%v want %d", c.price, c.ref, got, err, c.want)
		}
	}
	if _, err := PremiumPPM(-1, 100); err != ErrNonPositive {
		t.Errorf("negative price must fail")
	}
}

func TestKimchiPPM(t *testing.T) {
	// BTC: Upbit 142,800,000 KRW, global 100,000 USD, rate 1,400 -> +2.00%
	got, err := KimchiPPM(142_800_000*KRWScale, 100_000*USDScale, 1_400*FXScale)
	if err != nil || got != 20_000 {
		t.Fatalf("got %d, %v", got, err)
	}
	// discount: 137,200,000 KRW -> -2.00%
	got, err = KimchiPPM(137_200_000*KRWScale, 100_000*USDScale, 1_400*FXScale)
	if err != nil || got != -20_000 {
		t.Fatalf("got %d, %v", got, err)
	}
}

func TestDeviationPPM(t *testing.T) {
	if d, ok := DeviationPPM(98, 100); !ok || d != 20_000 {
		t.Errorf("got %d %v", d, ok)
	}
	if d, ok := DeviationPPM(102, 100); !ok || d != 20_000 {
		t.Errorf("got %d %v", d, ok)
	}
	if d, ok := DeviationPPM(0, 100); !ok || d != PPM {
		t.Errorf("zero must be a 100%% deviation, got %d %v", d, ok)
	}
	if _, ok := DeviationPPM(5, 0); ok {
		t.Errorf("ref 0 must fail")
	}
}

func TestMedian(t *testing.T) {
	cases := []struct {
		in   []int64
		want int64
	}{
		{[]int64{5}, 5},
		{[]int64{3, 1, 2}, 2},
		{[]int64{4, 1, 3, 2}, 2}, // midpoint of 2 and 3 rounded down
		{[]int64{10, -10}, 0},
		{[]int64{-3, -4}, -4}, // floor(-3.5)
		{[]int64{1<<62 + 1, 1<<62 + 3}, 1<<62 + 2},
		{[]int64{-(1 << 62), 1 << 62}, 0},
	}
	for _, c := range cases {
		orig := make([]int64, len(c.in))
		copy(orig, c.in)
		got, ok := Median(c.in)
		if !ok || got != c.want {
			t.Errorf("Median(%v) = %d want %d", orig, got, c.want)
		}
		for i := range orig {
			if orig[i] != c.in[i] {
				t.Errorf("Median changed its input")
			}
		}
	}
	if _, ok := Median(nil); ok {
		t.Errorf("empty median must not be ok")
	}
	// one wild reporter cannot move the median of three
	if m, _ := Median([]int64{20_000, 21_000, 900_000}); m != 21_000 {
		t.Errorf("outlier moved the median: %d", m)
	}
}

func TestFresh(t *testing.T) {
	if !Fresh(1000, 1090, 120) {
		t.Errorf("90s old must be fresh")
	}
	if Fresh(1000, 1121, 120) {
		t.Errorf("121s old must be stale")
	}
	if !Fresh(1100, 1000, 120) || Fresh(1200, 1000, 120) {
		t.Errorf("future stamps are allowed only within maxAge")
	}
	// a stamp 2^63 seconds away must not wrap around and pass
	if Fresh(1000-(1<<62)-(1<<62), 1000, 120) || Fresh(-9223372036854775807-1, 9223372036854775807, 120) {
		t.Errorf("extreme stamps must be stale")
	}
	if Fresh(1000, 1000, -1) {
		t.Errorf("negative maxAge must fail")
	}
}
