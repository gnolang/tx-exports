package schedule

import "testing"

const maxInt64 int64 = 9223372036854775807

func mustShaped(t *testing.T, total, start, cliff, end, period int64, shape Shape) Schedule {
	t.Helper()
	s, err := NewShaped(total, start, cliff, end, period, shape)
	if err != nil {
		t.Fatalf("NewShaped: unexpected error %v", err)
	}
	return s
}

func mustTranches(t *testing.T, total, start, cliff, end int64, offs, shares []int64) Schedule {
	t.Helper()
	s, err := NewTranches(total, start, cliff, end, offs, shares)
	if err != nil {
		t.Fatalf("NewTranches: unexpected error %v", err)
	}
	return s
}

// linear is the v1 formula, written out again here as the reference.
func linear(total, d, e int64) int64 {
	q, r := total/d, total%d
	return q*e + (r*e)/d
}

func TestLinearMatchesV1Formula(t *testing.T) {
	for _, total := range []int64{1, 7, 1000, 123456789, maxInt64} {
		s := mustShaped(t, total, 100, 100, 100+1000, 0, Linear)
		for e := int64(0); e <= 1000; e += 37 {
			if got, want := s.VestedAt(100+e), linear(total, 1000, e); e < 1000 && got != want {
				t.Fatalf("total %d e %d: got %d want %d", total, e, got, want)
			}
		}
	}
	// the cliff and the steps behave as in v1
	c := mustShaped(t, 1200, 0, 300, 1200, 0, Linear)
	if c.VestedAt(299) != 0 || c.VestedAt(300) != 300 {
		t.Fatalf("cliff: got %d then %d", c.VestedAt(299), c.VestedAt(300))
	}
	st := mustShaped(t, 1200, 0, 0, 1200, 100, Linear)
	if st.VestedAt(199) != 100 || st.VestedAt(200) != 200 {
		t.Fatalf("steps: got %d then %d", st.VestedAt(199), st.VestedAt(200))
	}
}

func TestEaseInValues(t *testing.T) {
	s := mustShaped(t, 1_000_000, 0, 0, 1000, 0, EaseIn)
	cases := []struct{ at, want int64 }{{0, 0}, {100, 10_000}, {500, 250_000}, {900, 810_000}, {999, 998_001}, {1000, 1_000_000}}
	for _, c := range cases {
		if got := s.VestedAt(c.at); got != c.want {
			t.Errorf("ease-in at %d: got %d want %d", c.at, got, c.want)
		}
	}
}

func TestEaseOutValues(t *testing.T) {
	s := mustShaped(t, 1_000_000, 0, 0, 1000, 0, EaseOut)
	cases := []struct{ at, want int64 }{{0, 0}, {100, 190_000}, {500, 750_000}, {900, 990_000}, {1000, 1_000_000}}
	for _, c := range cases {
		if got := s.VestedAt(c.at); got != c.want {
			t.Errorf("ease-out at %d: got %d want %d", c.at, got, c.want)
		}
	}
}

func TestEaseOutRoundsDown(t *testing.T) {
	// total 10, d 3: at e=1 the exact value is 10*(1-(2/3)^2) = 5.555..., so 5.
	s := mustShaped(t, 10, 0, 0, 3, 0, EaseOut)
	if got := s.VestedAt(1); got != 5 {
		t.Fatalf("got %d, want 5 (rounded down)", got)
	}
	// ease-in at e=1: 10*(1/3)^2 = 1.11..., so 1.
	in := mustShaped(t, 10, 0, 0, 3, 0, EaseIn)
	if got := in.VestedAt(1); got != 1 {
		t.Fatalf("got %d, want 1", got)
	}
}

func TestShapesOrderedAndMonotone(t *testing.T) {
	for _, total := range []int64{1, 9, 1_000_003, maxInt64} {
		d := int64(100_003)
		in := mustShaped(t, total, 50, 50, 50+d, 0, EaseIn)
		lin := mustShaped(t, total, 50, 50, 50+d, 0, Linear)
		out := mustShaped(t, total, 50, 50, 50+d, 0, EaseOut)
		var pi, pl, po int64
		for e := int64(0); e <= d; e += 1009 {
			vi, vl, vo := in.VestedAt(50+e), lin.VestedAt(50+e), out.VestedAt(50+e)
			if vi < pi || vl < pl || vo < po {
				t.Fatalf("total %d e %d: a curve went backwards", total, e)
			}
			if vi > vl || vl > vo {
				t.Fatalf("total %d e %d: order broken, in %d lin %d out %d", total, e, vi, vl, vo)
			}
			if vo > total {
				t.Fatalf("total %d e %d: vested %d exceeds the total", total, e, vo)
			}
			pi, pl, po = vi, vl, vo
		}
	}
}

func TestNoOverflowAtTheLimits(t *testing.T) {
	// The biggest total over the longest schedule: the squares are about 2.5e18
	// and total * square needs 128 bits.
	d := MaxDuration
	in := mustShaped(t, maxInt64, 0, 0, d, 0, EaseIn)
	out := mustShaped(t, maxInt64, 0, 0, d, 0, EaseOut)
	// halfway the share is exactly 1/4 (ease-in) and 3/4 (ease-out); d is even.
	if got, want := in.VestedAt(d/2), maxInt64/4; got != want {
		t.Fatalf("ease-in halfway: got %d want %d", got, want)
	}
	if got, want := out.VestedAt(d/2), maxInt64-(maxInt64/4+1); got != want {
		t.Fatalf("ease-out halfway: got %d want %d", got, want)
	}
	for _, e := range []int64{1, d / 3, d - 1} {
		if v := in.VestedAt(e); v < 0 || v > maxInt64 {
			t.Fatalf("ease-in at %d: %d out of range", e, v)
		}
		if v := out.VestedAt(e); v < 0 || v > maxInt64 {
			t.Fatalf("ease-out at %d: %d out of range", e, v)
		}
	}
	if in.VestedAt(d) != maxInt64 || out.VestedAt(d) != maxInt64 {
		t.Fatal("the whole total must be vested at the end")
	}
}

func TestCliffAndStepsWithShapes(t *testing.T) {
	// ease-in with a cliff: nothing before it, then the curve's value at the cliff.
	s := mustShaped(t, 1000, 0, 500, 1000, 0, EaseIn)
	if s.VestedAt(499) != 0 || s.VestedAt(500) != 250 {
		t.Fatalf("cliff: got %d then %d", s.VestedAt(499), s.VestedAt(500))
	}
	// stepped ease-out: the curve is read at whole steps only.
	st := mustShaped(t, 1000, 0, 0, 1000, 250, EaseOut)
	if st.VestedAt(249) != 0 || st.VestedAt(250) != 437 || st.VestedAt(749) != 750 {
		t.Fatalf("steps: got %d, %d, %d", st.VestedAt(249), st.VestedAt(250), st.VestedAt(749))
	}
}

func TestTranches(t *testing.T) {
	// 25% after a year, then 6.25% a quarter for three years: here in plain units.
	offs := []int64{400, 500, 600, 700, 800}
	shares := []int64{4000, 1500, 1500, 1500, 1500}
	s := mustTranches(t, 10_000, 0, 0, 800, offs, shares)
	cases := []struct{ at, want int64 }{{0, 0}, {399, 0}, {400, 4000}, {499, 4000}, {500, 5500}, {799, 8500}, {800, 10_000}}
	for _, c := range cases {
		if got := s.VestedAt(c.at); got != c.want {
			t.Errorf("tranches at %d: got %d want %d", c.at, got, c.want)
		}
	}
	if s.Shape() != Tranches || s.Period() != 0 {
		t.Fatal("shape or period wrong")
	}
	// rounding down: 3 units in 3333 + 3333 + 3334 bps releases 0, 0, then all.
	r := mustTranches(t, 3, 0, 0, 30, []int64{10, 20, 30}, []int64{3333, 3333, 3334})
	if r.VestedAt(10) != 0 || r.VestedAt(20) != 1 || r.VestedAt(30) != 3 {
		t.Fatalf("rounding: got %d, %d, %d", r.VestedAt(10), r.VestedAt(20), r.VestedAt(30))
	}
}

func TestTranchesWithCliff(t *testing.T) {
	s := mustTranches(t, 1000, 0, 250, 400, []int64{100, 200, 300, 400}, []int64{2500, 2500, 2500, 2500})
	if s.VestedAt(249) != 0 {
		t.Fatalf("before the cliff: got %d", s.VestedAt(249))
	}
	// tranches due at 100 and 200 unlock together at the cliff
	if s.VestedAt(250) != 500 || s.VestedAt(300) != 750 {
		t.Fatalf("at the cliff: got %d, then %d", s.VestedAt(250), s.VestedAt(300))
	}
}

func TestTranchesValidation(t *testing.T) {
	good := func() ([]int64, []int64) { return []int64{50, 100}, []int64{6000, 4000} }
	bad := []struct {
		name         string
		offs, shares []int64
	}{
		{"empty", nil, nil},
		{"length mismatch", []int64{50, 100}, []int64{10000}},
		{"offsets not rising", []int64{60, 60}, []int64{5000, 5000}},
		{"offset zero", []int64{0, 100}, []int64{5000, 5000}},
		{"zero share", []int64{50, 100}, []int64{0, 10000}},
		{"negative share", []int64{50, 100}, []int64{-1, 10001}},
		{"sum too small", []int64{50, 100}, []int64{5000, 4000}},
		{"sum too big", []int64{50, 100}, []int64{6000, 4001}},
		{"last offset short of the end", []int64{50, 90}, []int64{5000, 5000}},
		{"last offset beyond the end", []int64{50, 110}, []int64{5000, 5000}},
	}
	for _, c := range bad {
		if _, err := NewTranches(100, 0, 0, 100, c.offs, c.shares); err != ErrBadTranches {
			t.Errorf("%s: got %v, want ErrBadTranches", c.name, err)
		}
	}
	o, s := good()
	if _, err := NewTranches(100, 0, 0, 100, o, s); err != nil {
		t.Fatalf("good list rejected: %v", err)
	}
	long := make([]int64, MaxTranches+1)
	sh := make([]int64, MaxTranches+1)
	for i := range long {
		long[i] = int64(i + 1)
		sh[i] = 1
	}
	if _, err := NewTranches(100, 0, 0, int64(len(long)), long, sh); err != ErrBadTranches {
		t.Errorf("too many tranches: got %v", err)
	}
}

func TestValidationAndParse(t *testing.T) {
	if _, err := NewShaped(1, 0, 0, 10, 0, Tranches); err != ErrBadTranches {
		t.Errorf("tranches via NewShaped: got %v", err)
	}
	if _, err := NewShaped(1, 0, 0, 10, 0, Shape(9)); err != ErrBadShape {
		t.Errorf("unknown shape: got %v", err)
	}
	if _, err := NewShaped(1, 0, 0, 10, 11, EaseIn); err != ErrBadPeriod {
		t.Errorf("period past the duration: got %v", err)
	}
	if _, err := NewShaped(0, 0, 0, 10, 0, EaseOut); err != ErrNonPositiveTotal {
		t.Errorf("zero total: got %v", err)
	}
	if _, err := NewShaped(1, 0, 0, MaxDuration+1, 0, EaseIn); err != ErrTooLong {
		t.Errorf("too long: got %v", err)
	}
	for _, n := range []string{"", "linear", "ease-in", "ease-out", "tranches"} {
		sh, err := ParseShape(n)
		if err != nil || (n != "" && sh.String() != n) {
			t.Errorf("ParseShape(%q) = %v, %v", n, sh, err)
		}
	}
	if _, err := ParseShape("cubic"); err != ErrBadShape {
		t.Errorf("ParseShape(cubic): got %v", err)
	}
}

func TestNextUnlockAndReleasedBetween(t *testing.T) {
	s := mustShaped(t, 1_000_000, 0, 0, 1000, 0, EaseIn)
	next, ok := s.NextUnlockAfter(0)
	if !ok || s.VestedAt(next) <= s.VestedAt(0) || s.VestedAt(next-1) != s.VestedAt(0) {
		t.Fatalf("next unlock %d (ok %v) is not the first growth", next, ok)
	}
	if _, ok := s.NextUnlockAfter(1000); ok {
		t.Fatal("nothing unlocks after the end")
	}
	if got := s.ReleasedBetween(0, 1000); got != 1_000_000 {
		t.Fatalf("released over the whole schedule: %d", got)
	}
	tr := mustTranches(t, 1000, 0, 0, 100, []int64{40, 100}, []int64{5000, 5000})
	if n, ok := tr.NextUnlockAfter(0); !ok || n != 40 {
		t.Fatalf("tranche next unlock: %d %v", n, ok)
	}
	if n, ok := tr.NextUnlockAfter(40); !ok || n != 100 {
		t.Fatalf("second tranche: %d %v", n, ok)
	}
}

func TestAccessorsReturnCopies(t *testing.T) {
	s := mustTranches(t, 100, 0, 0, 10, []int64{5, 10}, []int64{5000, 5000})
	o := s.TrancheOffsets()
	o[0] = 99
	c := s.TrancheCumulative()
	c[0] = 99
	if s.TrancheOffsets()[0] != 5 || s.TrancheCumulative()[0] != 5000 {
		t.Fatal("changing a returned slice changed the schedule")
	}
	if mustShaped(t, 1, 0, 0, 10, 0, Linear).TrancheOffsets() != nil {
		t.Fatal("a linear schedule has no tranches")
	}
}
