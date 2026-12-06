package bridging

import "testing"

var m = XRule(0.2, 0.15, 0.03)

func near(a, b float64) bool { d := a - b; return d < 1e-9 && d > -1e-9 }

// One rater group alone cannot make a note shown, both groups together can.
func TestBridging(t *testing.T) {
	var oneSide Sums
	for i := 0; i < 20; i++ { // 20 raters at factor +1 all say helpful
		oneSide.Add(1.0, Helpful-m.Mu)
	}
	for i := 0; i < 20; i++ { // 20 raters at factor -1 all say not helpful
		oneSide.Add(-1.0, NotHelpful-m.Mu)
	}
	in1, f1, st1 := m.Score(oneSide)
	if st1 == CurrentlyHelpful {
		t.Fatalf("one-sided note must not be shown: intercept %v factor %v", in1, f1)
	}
	if f1 < 0.3 {
		t.Fatalf("one-sided note should load on the factor, got %v", f1)
	}

	var both Sums
	for i := 0; i < 20; i++ {
		both.Add(1.0, Helpful-m.Mu)
		both.Add(-1.0, Helpful-m.Mu)
	}
	in2, f2, st2 := m.Score(both)
	if st2 != CurrentlyHelpful {
		t.Fatalf("note helpful to both sides must be shown: intercept %v factor %v", in2, f2)
	}
	if !near(f2, 0) {
		t.Fatalf("symmetric support should have zero factor, got %v", f2)
	}
}

// Solve must give the exact ridge solution.
func TestSolveExact(t *testing.T) {
	var s Sums
	xs := []float64{-1.2, -0.3, 0.4, 0.9, 1.5}
	ys := []float64{-0.1, 0.2, 0.35, 0.6, 0.7}
	for i := range xs {
		s.Add(xs[i], ys[i])
	}
	in, f := m.Solve(s)
	// gradient of the objective must vanish
	gi, gf := m.LambdaI*in, m.LambdaF*f
	for i := range xs {
		r := ys[i] - in - xs[i]*f
		gi -= r
		gf -= r * xs[i]
	}
	if !near(gi, 0) || !near(gf, 0) {
		t.Fatalf("not a minimum: grad (%v, %v)", gi, gf)
	}
}

func TestAddRemove(t *testing.T) {
	var s Sums
	s.Add(0.5, 0.3)
	s.Add(-0.2, 0.1)
	s.Remove(0.5, 0.3)
	if s.N != 1 || !near(s.SX, -0.2) || !near(s.SY, 0.1) {
		t.Fatalf("bad sums after remove: %+v", s)
	}
	s.Remove(-0.2, 0.1)
	if s != (Sums{}) {
		t.Fatalf("sums not cleared: %+v", s)
	}
}

func TestClassify(t *testing.T) {
	cases := []struct {
		n    int
		in   float64
		f    float64
		want Status
	}{
		{4, 0.9, 0, NeedsMoreRatings},
		{5, 0.40, 0.0, CurrentlyHelpful},
		{5, 0.40, 0.5, NeedsMoreRatings},
		{5, 0.39, 0.0, NeedsMoreRatings},
		{5, -0.05, 0.0, CurrentlyNotHelpful},
		{5, -0.25, 0.2, CurrentlyNotHelpful}, // bar is -0.05 - 0.8*0.2 = -0.21
		{5, -0.20, 0.2, NeedsMoreRatings},
		{5, -0.25, -0.2, CurrentlyNotHelpful},
	}
	for _, c := range cases {
		if got := m.Classify(c.n, c.in, c.f); got != c.want {
			t.Errorf("Classify(%d, %v, %v) = %v, want %v", c.n, c.in, c.f, got, c.want)
		}
	}
	if ParseStatus(CurrentlyHelpful.String()) != CurrentlyHelpful {
		t.Fatal("status round trip")
	}
}
