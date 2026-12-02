package vbchart

import (
	"strings"
	"testing"
)

func TestFormatFixed(t *testing.T) {
	cases := []struct {
		v    int64
		d    int
		want string
	}{
		{0, 0, "0"},
		{999, 0, "999"},
		{1000, 0, "1,000"},
		{134900000, 0, "134,900,000"},
		{-1234567, 0, "-1,234,567"},
		{2599050, 2, "25,990.50"},
		{5, 2, "0.05"},
		{-5, 2, "-0.05"},
		{366314, 2, "3,663.14"},
	}
	for _, c := range cases {
		if got := FormatFixed(c.v, c.d); got != c.want {
			t.Errorf("FormatFixed(%d,%d) = %q, want %q", c.v, c.d, got, c.want)
		}
	}
	if got := FormatSigned(150, 2); got != "+1.50" {
		t.Errorf("FormatSigned = %q", got)
	}
}

func TestCompact(t *testing.T) {
	cases := []struct {
		v    int64
		d    int
		want string
	}{
		{134900000, 0, "134.9M"},
		{113901217, 0, "113.9M"},
		{25990, 0, "26.0K"},
		{9999, 0, "9,999"},
		{2599050, 2, "26.0K"},
		{1500000000, 0, "1.5B"},
		{-2500000, 0, "-2.5M"},
	}
	for _, c := range cases {
		if got := Compact(c.v, c.d); got != c.want {
			t.Errorf("Compact(%d,%d) = %q, want %q", c.v, c.d, got, c.want)
		}
	}
}

func TestChangeBps(t *testing.T) {
	cases := []struct {
		a, b, want int64
	}{
		{100, 101, 100},
		{100, 99, -100},
		{144300000, 134900000, -651}, // -6.514%
		{3, 4, 3333},
		{3, 2, -3333},
		{0, 5, 0},
		{200, 200, 0},
		{10000, 10001, 1},
		{20000, 20001, 1}, // 0.5 bp rounds away from zero
		{20000, 19999, -1},
	}
	for _, c := range cases {
		if got := ChangeBps(c.a, c.b); got != c.want {
			t.Errorf("ChangeBps(%d,%d) = %d, want %d", c.a, c.b, got, c.want)
		}
	}
	if FormatBps(-651) != "-6.51%" || FormatBps(0) != "0.00%" || FormatBps(1234) != "+12.34%" {
		t.Errorf("FormatBps wrong: %s %s %s", FormatBps(-651), FormatBps(0), FormatBps(1234))
	}
}

func TestSpark(t *testing.T) {
	if got := Spark([]int64{1, 2, 3, 4, 5, 6, 7, 8}, 0); got != "▁▂▃▄▅▆▇█" {
		t.Errorf("Spark ramp = %q", got)
	}
	if got := Spark([]int64{5, 5, 5}, 0); got != "▄▄▄" {
		t.Errorf("Spark flat = %q", got)
	}
	if got := Spark([]int64{1, 9, 1, 9, 1}, 3); got != "▁█▁" {
		t.Errorf("Spark maxLen = %q", got)
	}
	if Spark(nil, 10) != "" {
		t.Errorf("Spark nil should be empty")
	}
}

func TestChartSVG(t *testing.T) {
	c := Chart{
		Title:  "SJC <bar> & co",
		Lines:  []Line{{Name: "SJC", Color: "#d4a017", Values: []int64{3, 1, 2}}, {Name: "World", Color: "red\" onload=\"x", Values: []int64{1, 2}}},
		XStart: "2026-10-01",
		XEnd:   "2026-12-02",
	}
	svg := c.SVG()
	if !strings.HasPrefix(svg, "<svg") || !strings.HasSuffix(svg, "</svg>") {
		t.Fatalf("not an svg document")
	}
	if strings.Contains(svg, "<bar>") || !strings.Contains(svg, "&lt;bar&gt; &amp; co") {
		t.Errorf("title not escaped")
	}
	if strings.Contains(svg, "onload") {
		t.Errorf("colour injection not blocked")
	}
	if strings.Count(svg, "<polyline") != 2 {
		t.Errorf("want 2 polylines")
	}
	md := c.Markdown("chart [x]")
	if !strings.HasPrefix(md, "![chart x](data:image/svg+xml;base64,") {
		t.Errorf("bad markdown image: %s", md[:40])
	}
	// flat single point must not divide by zero
	_ = Chart{Lines: []Line{{Values: []int64{7}}}}.SVG()
}

func TestSparkSVG(t *testing.T) {
	md := SparkSVG([]int64{1, 3, 2}, 0, 0, "#123456")
	if !strings.HasPrefix(md, "![trend](data:image/svg+xml;base64,") {
		t.Fatalf("bad spark: %s", md)
	}
	if SparkSVG(nil, 10, 10, "#fff") != "" {
		t.Errorf("empty spark should be empty")
	}
	_ = SparkSVG([]int64{4}, 50, 10, "bad")
}
