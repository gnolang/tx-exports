package atlasscore

import "testing"

func TestMedian(t *testing.T) {
	cases := []struct {
		in   []int64
		want int64
	}{
		{nil, 0},
		{[]int64{5}, 5},
		{[]int64{3, 1, 2}, 2},
		{[]int64{4, 1, 3, 2}, 2}, // lower middle
		{[]int64{10, 10, 1000000}, 10},
	}
	for _, c := range cases {
		if got := Median(c.in); got != c.want {
			t.Errorf("Median(%v) = %d, want %d", c.in, got, c.want)
		}
	}
	in := []int64{3, 1, 2}
	Median(in)
	if in[0] != 3 || in[1] != 1 || in[2] != 2 {
		t.Error("Median must not modify its input")
	}
}

func TestEvaluateUnknownAndStale(t *testing.T) {
	p := DefaultParams()
	if r := Evaluate(nil, 1000, 0, p); r.Status != StatusUnknown {
		t.Errorf("no probes: got %s", r.Status)
	}
	old := []Probe{{Height: 100, OK: true, At: 10}}
	if r := Evaluate(old, 10+p.MaxAge+1, 0, p); r.Status != StatusStale {
		t.Errorf("old probe: got %s", r.Status)
	}
	future := []Probe{{Height: 100, OK: true, At: 2000}}
	if r := Evaluate(future, 1000, 0, p); r.Status != StatusStale {
		t.Errorf("probe from the future must not count: got %s", r.Status)
	}
}

func TestEvaluateDownNeedsMajority(t *testing.T) {
	p := DefaultParams()
	now := int64(1000)
	probes := []Probe{
		{Height: 500, OK: true, At: now},
		{OK: false, At: now},
		{OK: false, At: now},
	}
	if r := Evaluate(probes, now, 500, p); r.Status != StatusDown {
		t.Errorf("1 of 3 OK: got %s", r.Status)
	}
	probes[1].OK, probes[1].Height = true, 500
	r := Evaluate(probes, now, 500, p)
	if r.Status != StatusLive {
		t.Errorf("2 of 3 OK: got %s", r.Status)
	}
	if r.Fresh != 3 || r.OKCount != 2 {
		t.Errorf("counts: fresh %d ok %d", r.Fresh, r.OKCount)
	}
}

func TestEvaluateLag(t *testing.T) {
	p := DefaultParams()
	now := int64(1000)
	probes := []Probe{{Height: 900, LatencyMs: 80, OK: true, At: now}}
	r := Evaluate(probes, now, 900+p.MaxLag, p)
	if r.Status != StatusLive || r.Lag != p.MaxLag {
		t.Errorf("at the limit: got %s lag %d", r.Status, r.Lag)
	}
	r = Evaluate(probes, now, 900+p.MaxLag+1, p)
	if r.Status != StatusLagging {
		t.Errorf("past the limit: got %s", r.Status)
	}
	r = Evaluate(probes, now, 0, p)
	if r.Status != StatusLive || r.Lag != 0 {
		t.Errorf("unknown reference: got %s lag %d", r.Status, r.Lag)
	}
	r = Evaluate(probes, now, 850, p)
	if r.Lag != 0 {
		t.Errorf("ahead of reference must not give negative lag: %d", r.Lag)
	}
	noHeight := []Probe{{Height: 0, LatencyMs: 20, OK: true, At: now}}
	if r2 := Evaluate(noHeight, now, 5000, p); r2.Status != StatusLive || r2.Lag != 0 {
		t.Errorf("endpoint without a height must not be lagging: got %s lag %d", r2.Status, r2.Lag)
	}
	if r.LatencyMs != 80 || r.Height != 900 {
		t.Errorf("numbers: height %d latency %d", r.Height, r.LatencyMs)
	}
}

func TestEvaluateIgnoresStaleProbesInMedian(t *testing.T) {
	p := DefaultParams()
	now := int64(5000)
	probes := []Probe{
		{Height: 4990, LatencyMs: 50, OK: true, At: now},
		{Height: 1, LatencyMs: 9999, OK: true, At: 1}, // stale liar
	}
	r := Evaluate(probes, now, 4990, p)
	if r.Fresh != 1 || r.Height != 4990 || r.LatencyMs != 50 {
		t.Errorf("stale probe leaked into result: %+v", r)
	}
}

func TestReference(t *testing.T) {
	if got := Reference([]int64{0, 0}); got != 0 {
		t.Errorf("all unknown: %d", got)
	}
	if got := Reference([]int64{100, 101, 99, 0, 999999999}); got != 100 {
		t.Errorf("one outlier must not move the reference: %d", got)
	}
}

func TestStatusString(t *testing.T) {
	want := map[Status]string{
		StatusUnknown: "unknown", StatusStale: "stale", StatusDown: "down",
		StatusLagging: "lagging", StatusLive: "live",
	}
	for s, w := range want {
		if s.String() != w {
			t.Errorf("%d: %s", s, s.String())
		}
	}
}
