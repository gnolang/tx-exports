package hireling

import (
	"math"
	"testing"
)

func TestISqrtTable(t *testing.T) {
	cases := []struct{ in, want int64 }{
		{0, 0}, {1, 1}, {2, 1}, {3, 1}, {4, 2}, {15, 3}, {16, 4},
		{24_000_000, 4898}, {1_000_000_000, 31622},
		{math.MaxInt64, 3037000499},
	}
	for _, c := range cases {
		if got := ISqrt(c.in); got != c.want {
			t.Errorf("ISqrt(%d) = %d, want %d", c.in, got, c.want)
		}
	}
}

func abortMsg(fn func()) (msg string) {
	defer func() {
		if r := recover(); r != nil {
			if s, ok := r.(string); ok {
				msg = s
			} else {
				msg = "non-string panic"
			}
		}
	}()
	fn()
	return ""
}

func TestISqrtNegativePanics(t *testing.T) {
	for _, x := range []int64{-1, math.MinInt64} {
		x := x
		if m := abortMsg(func() { ISqrt(x) }); m != "hireling: negative input" {
			t.Errorf("ISqrt(%d) panic = %q", x, m)
		}
	}
}

func checkISqrt(t *testing.T, x int64) {
	r := ISqrt(x)
	if r < 0 {
		t.Fatalf("ISqrt(%d) negative", x)
	}
	if r > 0 && r > x/r {
		t.Fatalf("ISqrt(%d) = %d too big", x, r)
	}
	if r+1 <= x/(r+1) {
		t.Fatalf("ISqrt(%d) = %d too small", x, r)
	}
}

func TestISqrtProperty(t *testing.T) {
	for x := int64(0); x < 5000; x++ {
		checkISqrt(t, x)
	}
	for s := uint(0); s < 63; s++ {
		p := int64(1) << s
		for d := int64(-2); d <= 2; d++ {
			if p+d >= 0 && p+d <= math.MaxInt64 && !(p+d < p && d > 0) {
				checkISqrt(t, p+d)
			}
		}
	}
	// squares and neighbours
	for r := int64(1); r < 3037000499; r = r*3 + 1 {
		checkISqrt(t, r*r-1)
		checkISqrt(t, r*r)
		checkISqrt(t, r*r+1)
	}
}
