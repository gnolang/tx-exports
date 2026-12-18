package chart

import (
	"strings"
	"testing"
)

func eq(t *testing.T, got, want []int64) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("got %v, want %v", got, want)
	}
	for i := range got {
		if got[i] != want[i] {
			t.Fatalf("got %v, want %v", got, want)
		}
	}
}

func TestTicks(t *testing.T) {
	eq(t, Ticks(0, 100, 4), []int64{0, 50, 100})
	eq(t, Ticks(13, 87, 4), []int64{0, 20, 40, 60, 80, 100})
	eq(t, Ticks(24100, 27050, 4), []int64{24000, 25000, 26000, 27000, 28000})
	eq(t, Ticks(5, 5, 4), []int64{4, 5, 6})
	eq(t, Ticks(-30, 10, 4), []int64{-30, -20, -10, 0, 10})
}

func TestEscape(t *testing.T) {
	if got := Escape(`<b>"Tom & Jerry"</b>`); got != "&lt;b&gt;&quot;Tom &amp; Jerry&quot;&lt;/b&gt;" {
		t.Fatalf("got %q", got)
	}
}

func TestLineGapsAndLabels(t *testing.T) {
	s := Line{
		Labels: []string{"w1", "w2", "w3", "w4"},
		Series: []Series{
			{Name: "Blinkit", Values: []int64{100, 120, Missing, 110}},
			{Name: "<Instamart>", Values: []int64{90, 95, 99, 101}},
		},
	}.SVG()
	if !strings.HasPrefix(s, "<svg") || !strings.HasSuffix(s, "</svg>") {
		t.Fatalf("not an svg document: %s", s)
	}
	// The gap splits Blinkit into a two-point line and a lone dot.
	if n := strings.Count(s, "<polyline"); n != 2 {
		t.Fatalf("want 2 polylines, got %d", n)
	}
	if strings.Count(s, "<circle") != 1 {
		t.Fatalf("want 1 dot for the lone point")
	}
	if strings.Contains(s, "<Instamart>") || !strings.Contains(s, "&lt;Instamart&gt;") {
		t.Fatalf("series name not escaped")
	}
}

func TestBars(t *testing.T) {
	s := Bars{
		Labels:    []string{"1 kg", "1.5 kg"},
		Values:    []int64{25000, 27000},
		Highlight: 1,
		Format:    func(v int64) string { return "Rs " + itoa(v/100) + "/kg" },
	}.SVG()
	if strings.Count(s, "<rect") != 2 || !strings.Contains(s, "Rs 270/kg") {
		t.Fatalf("bad bars: %s", s)
	}
	if !strings.Contains(s, Palette[1]) {
		t.Fatalf("highlight colour missing")
	}
}

func TestRenderIsMarkdownImage(t *testing.T) {
	out := Sparkline([]int64{3, 5, Missing, 4, 8}, 80, 20, "")
	if !strings.HasPrefix(out, "![trend](data:image/svg+xml;base64,") {
		t.Fatalf("got %q", out)
	}
	if Sparkline([]int64{Missing}, 80, 20, "") != "" {
		t.Fatalf("all-missing sparkline should be empty")
	}
}
