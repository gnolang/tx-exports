package ringstat

import (
	"testing"
)

const (
	testMaxInt64 int64 = 1<<63 - 1
	testMinInt64 int64 = -1 << 63
)

func TestEmptyBuffer(t *testing.T) {
	b := New(5)
	if b.Cap() != 5 {
		t.Fatalf("Cap() = %d, want 5", b.Cap())
	}
	if b.Count() != 0 {
		t.Fatalf("Count() = %d, want 0", b.Count())
	}
	if b.TotalCount() != 0 {
		t.Fatalf("TotalCount() = %d, want 0", b.TotalCount())
	}
	if _, ok := b.Latest(); ok {
		t.Fatalf("Latest() on empty buffer should return ok=false")
	}
	if _, ok := b.Min(); ok {
		t.Fatalf("Min() on empty buffer should return ok=false")
	}
	if _, ok := b.Max(); ok {
		t.Fatalf("Max() on empty buffer should return ok=false")
	}
	if _, ok := b.Mean(); ok {
		t.Fatalf("Mean() on empty buffer should return ok=false")
	}
	if _, ok := b.EWMA(); ok {
		t.Fatalf("EWMA() on empty buffer should return ok=false")
	}
	if got := b.Slice(10); len(got) != 0 {
		t.Fatalf("Slice(10) on empty buffer = %v, want empty", got)
	}
	if got := b.Sparkline(10); got != "" {
		t.Fatalf("Sparkline(10) on empty buffer = %q, want empty", got)
	}
}

func TestInvalidConstructorPanics(t *testing.T) {
	cases := []struct {
		name string
		fn   func()
	}{
		{"zero capacity", func() { New(0) }},
		{"negative capacity", func() { New(-3) }},
		{"zero alphaDen", func() { NewWithAlpha(4, 1, 0) }},
		{"excess alphaDen", func() { NewWithAlpha(4, 1, 10001) }},
		{"zero alphaNum", func() { NewWithAlpha(4, 0, 4) }},
		{"alphaNum > alphaDen", func() { NewWithAlpha(4, 5, 4) }},
	}
	for _, tc := range cases {
		didPanic := false
		func() {
			defer func() {
				if r := recover(); r != nil {
					didPanic = true
				}
			}()
			tc.fn()
		}()
		if !didPanic {
			t.Errorf("%s: expected panic, did not panic", tc.name)
		}
	}
}

func TestSingleSample(t *testing.T) {
	b := New(4)
	b.Push(23450, 1000)

	if b.Count() != 1 || b.TotalCount() != 1 {
		t.Fatalf("Count=%d TotalCount=%d, want 1, 1", b.Count(), b.TotalCount())
	}
	latest, ok := b.Latest()
	if !ok || latest.Value != 23450 || latest.Timestamp != 1000 {
		t.Fatalf("Latest() = (%+v, %t), want (23450, 1000, true)", latest, ok)
	}
	if v, ok := b.Min(); !ok || v != 23450 {
		t.Fatalf("Min() = (%d, %t), want (23450, true)", v, ok)
	}
	if v, ok := b.Max(); !ok || v != 23450 {
		t.Fatalf("Max() = (%d, %t), want (23450, true)", v, ok)
	}
	if v, ok := b.Mean(); !ok || v != 23450 {
		t.Fatalf("Mean() = (%d, %t), want (23450, true)", v, ok)
	}
	if v, ok := b.EWMA(); !ok || v != 23450 {
		t.Fatalf("EWMA() = (%d, %t), want (23450, true)", v, ok)
	}
	if got := b.Sparkline(5); got != "▄" {
		t.Fatalf("Sparkline(5) = %q, want %q", got, "▄")
	}
}

func TestWraparoundAndSliceOrder(t *testing.T) {
	b := New(4)
	// Push 7 samples into capacity 4: window should retain [40, 50, 60, 70].
	for i := int64(1); i <= 7; i++ {
		b.Push(i*10, 1000+i)
	}

	if b.Count() != 4 {
		t.Fatalf("Count() = %d, want 4", b.Count())
	}
	if b.TotalCount() != 7 {
		t.Fatalf("TotalCount() = %d, want 7", b.TotalCount())
	}
	latest, ok := b.Latest()
	if !ok || latest.Value != 70 || latest.Timestamp != 1007 {
		t.Fatalf("Latest() = (%+v, %t), want (70, 1007, true)", latest, ok)
	}
	if minV, _ := b.Min(); minV != 40 {
		t.Fatalf("Min() after wraparound = %d, want 40", minV)
	}
	if maxV, _ := b.Max(); maxV != 70 {
		t.Fatalf("Max() after wraparound = %d, want 70", maxV)
	}
	if meanV, _ := b.Mean(); meanV != 55 {
		t.Fatalf("Mean() after wraparound = %d, want 55", meanV)
	}

	all := b.Slice(10)
	if len(all) != 4 {
		t.Fatalf("len(Slice(10)) = %d, want 4", len(all))
	}
	wantVals := []int64{40, 50, 60, 70}
	for i, w := range wantVals {
		if all[i].Value != w || all[i].Timestamp != 1004+int64(i) {
			t.Fatalf("Slice(10)[%d] = %+v, want Value=%d Ts=%d", i, all[i], w, 1004+int64(i))
		}
	}

	last2 := b.Slice(2)
	if len(last2) != 2 || last2[0].Value != 60 || last2[1].Value != 70 {
		t.Fatalf("Slice(2) = %+v, want [60, 70]", last2)
	}

	// Mutating returned slice must not mutate buffer internals.
	last2[0].Value = -9999
	check := b.Slice(2)
	if check[0].Value != 60 {
		t.Fatalf("Slice mutation leaked into buffer: got %d, want 60", check[0].Value)
	}

	if got := b.Slice(0); got != nil {
		t.Fatalf("Slice(0) = %v, want nil", got)
	}
	if got := b.Slice(-5); got != nil {
		t.Fatalf("Slice(-5) = %v, want nil", got)
	}
}

func TestCapacityOneWraparound(t *testing.T) {
	b := New(1)
	b.Push(100, 1)
	b.Push(200, 2)
	b.Push(300, 3)

	if b.Count() != 1 || b.TotalCount() != 3 {
		t.Fatalf("Count=%d Total=%d, want 1, 3", b.Count(), b.TotalCount())
	}
	latest, ok := b.Latest()
	if !ok || latest.Value != 300 || latest.Timestamp != 3 {
		t.Fatalf("Latest() = %+v, want 300@3", latest)
	}
	if minV, _ := b.Min(); minV != 300 {
		t.Fatalf("Min() = %d, want 300", minV)
	}
	if maxV, _ := b.Max(); maxV != 300 {
		t.Fatalf("Max() = %d, want 300", maxV)
	}
}

func TestAllEqualValuesAndSparkline(t *testing.T) {
	b := New(8)
	for i := int64(0); i < 5; i++ {
		b.Push(21500, 100+i)
	}
	if minV, _ := b.Min(); minV != 21500 {
		t.Fatalf("Min() = %d, want 21500", minV)
	}
	if maxV, _ := b.Max(); maxV != 21500 {
		t.Fatalf("Max() = %d, want 21500", maxV)
	}
	if meanV, _ := b.Mean(); meanV != 21500 {
		t.Fatalf("Mean() = %d, want 21500", meanV)
	}
	if ewmaV, _ := b.EWMA(); ewmaV != 21500 {
		t.Fatalf("EWMA() = %d, want 21500", ewmaV)
	}
	if got := b.Sparkline(5); got != "▄▄▄▄▄" {
		t.Fatalf("Sparkline(5) for equal values = %q, want %q", got, "▄▄▄▄▄")
	}
}

func TestNegativeValues(t *testing.T) {
	b := New(6)
	vals := []int64{-40000, -30000, -20000, -10000, 0}
	for i, v := range vals {
		b.Push(v, int64(i+1))
	}
	if minV, _ := b.Min(); minV != -40000 {
		t.Fatalf("Min() = %d, want -40000", minV)
	}
	if maxV, _ := b.Max(); maxV != 0 {
		t.Fatalf("Max() = %d, want 0", maxV)
	}
	if meanV, _ := b.Mean(); meanV != -20000 {
		t.Fatalf("Mean() = %d, want -20000", meanV)
	}

	spark := b.Sparkline(5)
	runes := []rune(spark)
	if len(runes) != 5 {
		t.Fatalf("Sparkline rune len = %d, want 5", len(runes))
	}
	if runes[0] != '▁' || runes[4] != '█' {
		t.Fatalf("Sparkline endpoints = %q, want start '▁' and end '█'", spark)
	}
	for i := 1; i < len(runes); i++ {
		if runes[i] < runes[i-1] {
			t.Fatalf("Sparkline not monotonic for ascending values: %q", spark)
		}
	}
}

func TestMeanTruncatesTowardZeroAndNoOverflow(t *testing.T) {
	// Mixed signs with remainder sign flipping.
	cases := []struct {
		vals []int64
		want int64
	}{
		{[]int64{-1, 2}, 0},
		{[]int64{-2, 1}, 0},
		{[]int64{-3, 1}, -1},
		{[]int64{-3, 2}, 0},
		{[]int64{3, -2}, 0},
		{[]int64{5, -2}, 1},
		{[]int64{-5, 2}, -1},
		{[]int64{testMaxInt64, testMaxInt64, testMaxInt64}, testMaxInt64},
		{[]int64{testMinInt64, testMinInt64, testMinInt64}, testMinInt64},
		{[]int64{testMaxInt64, testMinInt64}, 0}, // sum = -1, -1/2 = 0
		{[]int64{testMaxInt64, testMaxInt64 - 2}, testMaxInt64 - 1},
	}
	for idx, tc := range cases {
		b := New(len(tc.vals))
		for i, v := range tc.vals {
			b.Push(v, int64(i))
		}
		got, ok := b.Mean()
		if !ok || got != tc.want {
			t.Errorf("case %d (%v): Mean() = (%d, %t), want (%d, true)", idx, tc.vals, got, ok, tc.want)
		}
	}
}

func TestEWMAExactAndOverflowSafe(t *testing.T) {
	// Alpha = 1/4: start 10000, then push 20000.
	// Step 1: 10000 + 0.25*(20000 - 10000) = 12500.
	// Step 2: 12500 + 0.25*(20000 - 12500) = 14375.
	b := New(10)
	b.Push(10000, 1)
	b.Push(20000, 2)
	if v, _ := b.EWMA(); v != 12500 {
		t.Fatalf("EWMA after step 1 = %d, want 12500", v)
	}
	b.Push(20000, 3)
	if v, _ := b.EWMA(); v != 14375 {
		t.Fatalf("EWMA after step 2 = %d, want 14375", v)
	}

	// Sub-unit convergence without integer rounding stall: 20000 -> 20001 repeated.
	bSmall := New(10)
	bSmall.Push(20000, 1)
	for i := int64(2); i <= 6; i++ {
		bSmall.Push(20001, i)
	}
	if v, _ := bSmall.EWMA(); v != 20001 {
		t.Fatalf("EWMA should converge to 20001 without stalling, got %d", v)
	}

	// Negative convergence: -20000 -> -20001 repeated.
	bNeg := New(10)
	bNeg.Push(-20000, 1)
	for i := int64(2); i <= 6; i++ {
		bNeg.Push(-20001, i)
	}
	if v, _ := bNeg.EWMA(); v != -20001 {
		t.Fatalf("negative EWMA should converge to -20001, got %d", v)
	}

	// Extreme full-span transition: MinInt64 -> MaxInt64 with alpha = 1/4.
	// Expected: -2^63 + 0.25*(2^64 - 1) = -2^62 - 0.25, rounded nearest = -2^62.
	bExt := New(4)
	bExt.Push(testMinInt64, 1)
	bExt.Push(testMaxInt64, 2)
	wantUp := -(int64(1) << 62)
	if v, _ := bExt.EWMA(); v != wantUp {
		t.Fatalf("extreme upward EWMA = %d, want %d", v, wantUp)
	}

	// Extreme downward transition: MaxInt64 -> MinInt64 with alpha = 1/4.
	// Expected: (2^63 - 1) - 0.25*(2^64 - 1) = 2^62 - 0.75, rounded nearest = 2^62 - 1.
	bExt2 := New(4)
	bExt2.Push(testMaxInt64, 1)
	bExt2.Push(testMinInt64, 2)
	wantDown := (int64(1) << 62) - 1
	if v, _ := bExt2.EWMA(); v != wantDown {
		t.Fatalf("extreme downward EWMA = %d, want %d", v, wantDown)
	}
}

func TestSparklineFullRampAndExtremes(t *testing.T) {
	b := New(8)
	for i := int64(0); i < 8; i++ {
		b.Push(i*1000, i)
	}
	if got := b.Sparkline(8); got != "▁▂▃▄▅▆▇█" {
		t.Fatalf("Sparkline(8) = %q, want %q", got, "▁▂▃▄▅▆▇█")
	}
	if got := b.Sparkline(0); got != "" {
		t.Fatalf("Sparkline(0) = %q, want empty", got)
	}

	// Extreme int64 span must not panic or overflow.
	bExt := New(3)
	bExt.Push(testMinInt64, 1)
	bExt.Push(0, 2)
	bExt.Push(testMaxInt64, 3)
	got := bExt.Sparkline(3)
	runes := []rune(got)
	if len(runes) != 3 || runes[0] != '▁' || runes[2] != '█' {
		t.Fatalf("extreme Sparkline(3) = %q, want 3 runes spanning ▁..█", got)
	}
}

func TestFormatMilli(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0.000"},
		{1, "0.001"},
		{50, "0.050"},
		{999, "0.999"},
		{1000, "1.000"},
		{23450, "23.450"},
		{-1, "-0.001"},
		{-50, "-0.050"},
		{-4050, "-4.050"},
		{-23450, "-23.450"},
		{testMaxInt64, "9223372036854775.807"},
		{testMinInt64, "-9223372036854775.808"},
	}
	for _, tc := range cases {
		if got := FormatMilli(tc.in); got != tc.want {
			t.Errorf("FormatMilli(%d) = %q, want %q", tc.in, got, tc.want)
		}
	}
}
