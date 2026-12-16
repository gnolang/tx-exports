package quality

import "testing"

const now = 1_700_000_000

func q(src string, price, age int64) Quote { return Quote{Source: src, Price: price, Time: now - age} }

func TestEvaluate(t *testing.T) {
	cfg := DefaultConfig() // 180s, 100 bps, 2 sources
	tests := []struct {
		name       string
		quotes     []Quote
		price      int64
		fresh      int
		spread     int64
		confidence int
		ok         bool
		reason     string
	}{
		{"three agreeing sources", []Quote{q("a", 10000, 1), q("b", 10010, 2), q("c", 10020, 3)},
			10010, 3, 19, 91, true, ""},
		{"median ignores one wild source", []Quote{q("a", 10000, 1), q("b", 10010, 1), q("c", 99999, 1)},
			10010, 3, 89909, 0, false, "sources disagree"},
		{"stale source is left out", []Quote{q("a", 10000, 1), q("b", 10000, 1), q("c", 20000, 181)},
			10000, 2, 0, 66, true, ""},
		{"one fresh source is not enough", []Quote{q("a", 10000, 1), q("b", 10000, 200)},
			10000, 1, 0, 50, false, "too few fresh sources"},
		{"nothing fresh", []Quote{q("a", 10000, 181)},
			0, 0, 0, 0, false, "no fresh quotes"},
		{"no quotes at all", nil,
			0, 0, 0, 0, false, "no fresh quotes"},
		{"non-positive price is ignored", []Quote{q("a", 0, 1), q("b", -5, 1), q("c", 10000, 1), q("d", 10000, 1)},
			10000, 2, 0, 50, true, ""},
		{"spread at the limit still passes", []Quote{q("a", 10000, 1), q("b", 10100, 1)},
			10050, 2, 99, 51, true, ""},
	}
	for _, tt := range tests {
		r := Evaluate(tt.quotes, now, cfg)
		if r.Price != tt.price || r.Fresh != tt.fresh || r.SpreadBps != tt.spread ||
			r.Confidence != tt.confidence || r.OK != tt.ok || r.Reason != tt.reason {
			t.Errorf("%s: got %+v", tt.name, r)
		}
	}
}

func TestEvaluateTimeIsNewestFreshQuote(t *testing.T) {
	r := Evaluate([]Quote{q("a", 1, 5), q("b", 1, 2), q("c", 1, 190)}, now, DefaultConfig())
	if r.Time != now-2 {
		t.Errorf("time = %d, want %d", r.Time, now-2)
	}
}

func TestMedian(t *testing.T) {
	tests := []struct {
		in   []int64
		want int64
	}{
		{[]int64{7}, 7},
		{[]int64{1, 2, 3}, 2},
		{[]int64{1, 2, 3, 4}, 2}, // integer mean of 2 and 3
		{[]int64{9_000_000_000_000_000_000 - 1, 9_000_000_000_000_000_000 + 1}, 9_000_000_000_000_000_000},
	}
	for _, tt := range tests {
		if got := Median(tt.in); got != tt.want {
			t.Errorf("Median(%v) = %d, want %d", tt.in, got, tt.want)
		}
	}
}

func TestConfigValidate(t *testing.T) {
	if msg := DefaultConfig().Validate(); msg != "" {
		t.Errorf("default config invalid: %s", msg)
	}
	bad := []Config{{0, 100, 2}, {60, 0, 2}, {60, 100, 0}}
	for _, c := range bad {
		if c.Validate() == "" {
			t.Errorf("config %+v should be invalid", c)
		}
	}
}

func TestEvaluateLeavesOutDoubtedSources(t *testing.T) {
	quotes := []Quote{q("a", 10000, 1), q("b", 10010, 1), q("c", 99999, 1)}
	quotes[2].Doubt = MaxDoubt + 1
	r := Evaluate(quotes, now, DefaultConfig())
	if !r.OK || r.Price != 10005 || r.Fresh != 2 || r.Total != 3 {
		t.Errorf("got %+v; want OK from a and b only", r)
	}
	quotes[2].Doubt = MaxDoubt // at the limit it still counts
	if r := Evaluate(quotes, now, DefaultConfig()); r.OK || r.Fresh != 3 {
		t.Errorf("doubt at the limit: got %+v; want c counted", r)
	}
}

func TestJudge(t *testing.T) {
	d, want := 0, []int{25, 43, 57} // three misses in a row cross MaxDoubt
	for i, w := range want {
		if d = Judge(d, false); d != w {
			t.Fatalf("miss %d: doubt %d, want %d", i+1, d, w)
		}
	}
	if d = Judge(d, true); d != 43 || d > MaxDoubt {
		t.Fatalf("one agreement after: doubt %d, want 43", d)
	}
	for i := 0; i < 30; i++ {
		d = Judge(d, true)
	}
	if d != 0 {
		t.Errorf("after many agreements: doubt %d, want 0", d)
	}
	for i := 0; i < 30; i++ {
		d = Judge(d, false)
	}
	if d != 100 {
		t.Errorf("after many misses: doubt %d, want 100", d)
	}
}

func TestAgrees(t *testing.T) {
	cfg := DefaultConfig() // 100 bps
	for _, tt := range []struct {
		price int64
		want  bool
	}{{10000, true}, {10100, true}, {9900, true}, {10101, false}, {9899, false}} {
		if got := Agrees(tt.price, 10000, cfg); got != tt.want {
			t.Errorf("Agrees(%d, 10000) = %v, want %v", tt.price, got, tt.want)
		}
	}
}

func TestReference(t *testing.T) {
	cfg := DefaultConfig()
	quotes := []Quote{q("a", 10000, 1), q("b", 10020, 1), q("c", 50000, 1), q("d", 10010, 200)}
	if ref, ok := Reference(quotes, "c", now, cfg); !ok || ref != 10020 {
		t.Errorf("reference for c = %d, %v; want the median of a, b and c, 10020", ref, ok)
	}
	quotes[2].Doubt = MaxDoubt + 1 // a doubted source is still judged, so it can earn its place back
	if ref, ok := Reference(quotes, "c", now, cfg); !ok || ref != 10020 {
		t.Errorf("reference for doubted c = %d, %v; want 10020", ref, ok)
	}
	quotes[1].Doubt = MaxDoubt + 1 // b no longer counts, d is stale: c alone is not a majority
	if ref, ok := Reference(quotes, "a", now, cfg); ok {
		t.Errorf("reference for a with one other usable source = %d; want none", ref)
	}
}
