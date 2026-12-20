package dots

import (
	"strings"
	"testing"
)

func count(s, sub string) int { return strings.Count(s, sub) }

const (
	solidDot = `r="9" fill="#e5484d"`
	ringDot  = `r="7.75" fill="none"`
	mark     = `r="3" fill=`
)

func TestUnit(t *testing.T) {
	cases := []struct{ max, limit, want int64 }{
		{0, 160, 1}, {1, 160, 1}, {160, 160, 1}, {161, 160, 2}, {320, 160, 2},
		{321, 160, 5}, {800, 160, 5}, {801, 160, 10}, {1600, 160, 10}, {1601, 160, 20},
		{100000, 160, 1000}, {12, 11, 2}, {11, 11, 1}, {5, 0, 5},
	}
	for _, c := range cases {
		if got := Unit(c.max, c.limit); got != c.want {
			t.Errorf("Unit(%d, %d) = %d, want %d", c.max, c.limit, got, c.want)
		}
	}
}

func TestUnitNeverOverflowsTheLimit(t *testing.T) {
	for _, max := range []int64{1, 7, 159, 160, 161, 999, 1000, 54321, 9000000, 1 << 62} {
		u := Unit(max, 160)
		if ceilDiv(max, u) > 160 {
			t.Errorf("Unit(%d) = %d leaves %d dots", max, u, ceilDiv(max, u))
		}
	}
}

func TestGridDrawsOneDotPerThing(t *testing.T) {
	svg := Grid(GridSpec{Total: 64, Solid: 23, MarkedSolid: 4, MarkedRing: 5})
	if got := count(svg, solidDot); got != 23 {
		t.Errorf("solid dots = %d, want 23", got)
	}
	if got := count(svg, ringDot); got != 41 {
		t.Errorf("rings = %d, want 41", got)
	}
	if got := count(svg, mark); got != 9 {
		t.Errorf("marks = %d, want 9", got)
	}
}

func TestGridLegendAddsItsOwnMarks(t *testing.T) {
	svg := Grid(GridSpec{Total: 3, Solid: 1, SolidLabel: "came back", RingLabel: "came once", MarkedLabel: "today"})
	if got := count(svg, solidDot); got != 2 { // 1 in the field, 1 in the legend
		t.Errorf("solid dots = %d, want 2", got)
	}
	if got := count(svg, ringDot); got != 4 { // 2 in the field, 2 in the legend
		t.Errorf("rings = %d, want 4", got)
	}
	if !strings.Contains(svg, ">came back</text>") {
		t.Errorf("legend text missing")
	}
}

func TestGridScalesAndSaysSo(t *testing.T) {
	svg := Grid(GridSpec{Total: 1000, Solid: 1})
	if GridUnit(1000) != 10 {
		t.Fatalf("GridUnit(1000) = %d, want 10", GridUnit(1000))
	}
	if got := count(svg, solidDot) + count(svg, ringDot); got != 100 {
		t.Errorf("dots = %d, want 100", got)
	}
	if count(svg, solidDot) != 1 {
		t.Errorf("one solid thing must still show as one solid dot")
	}
	if !strings.Contains(svg, "one dot = 10") {
		t.Errorf("a scaled chart must state its unit")
	}
}

func TestGridToleratesBadInput(t *testing.T) {
	// More solid or marked than there are: clamp, never panic, never
	// draw more dots than Total.
	svg := Grid(GridSpec{Total: 5, Solid: 9, MarkedSolid: 50, MarkedRing: 50})
	if got := count(svg, solidDot) + count(svg, ringDot); got != 5 {
		t.Errorf("dots = %d, want 5", got)
	}
	empty := Grid(GridSpec{})
	if !strings.HasSuffix(empty, "</svg>") || count(empty, "<circle") != 0 {
		t.Errorf("empty grid must be a valid empty picture")
	}
	Grid(GridSpec{Total: -4, Solid: -1})
}

func TestColumnsStacks(t *testing.T) {
	svg := Columns(ColumnsSpec{Columns: []Column{{Solid: 2, Ring: 1}, {}, {Solid: 0, Ring: 4}}})
	if got := count(svg, `r="5.2"`); got != 2 {
		t.Errorf("solid = %d, want 2", got)
	}
	if got := count(svg, `r="4.2"`); got != 5 {
		t.Errorf("rings = %d, want 5", got)
	}
}

func TestColumnsScaleKeepsHeight(t *testing.T) {
	cols := []Column{{Solid: 7, Ring: 6}, {Solid: 500, Ring: 431}, {Solid: 1, Ring: 0}}
	unit := ColumnsUnit(cols)
	if unit != 100 {
		t.Fatalf("unit = %d, want 100", unit)
	}
	svg := Columns(ColumnsSpec{Columns: cols})
	if !strings.Contains(svg, "one dot = 100") {
		t.Errorf("a scaled chart must state its unit")
	}
	// Tallest column: ceil(500/100) + ceil(431/100) = 10 dots. Small
	// columns still show: 1+1 and 1.
	if got := count(svg, "<circle"); got != 10+2+1 {
		t.Errorf("dots = %d, want 13", got)
	}
}

func TestColumnsKeepsTheLastThirty(t *testing.T) {
	cols := make([]Column, 45)
	for i := range cols {
		cols[i] = Column{Solid: 1}
	}
	cols[0] = Column{Solid: 9} // too old to be drawn
	svg := Columns(ColumnsSpec{Columns: cols})
	if got := count(svg, "<circle"); got != 30 {
		t.Errorf("dots = %d, want 30", got)
	}
}

func TestLabelsAreEscaped(t *testing.T) {
	evil := `</text><script>alert(1)</script>"&`
	for _, svg := range []string{
		Grid(GridSpec{Total: 1, SolidLabel: evil, RingLabel: evil, MarkedLabel: evil}),
		Columns(ColumnsSpec{Columns: []Column{{Solid: 1}}, LeftLabel: evil, RightLabel: evil, PeakLabel: evil}),
	} {
		if strings.Contains(svg, "<script") || strings.Contains(svg, `"&`) {
			t.Errorf("label not escaped: %s", svg)
		}
	}
}

func TestImage(t *testing.T) {
	md := Image("<svg/>", "64 people [really](x)\n`")
	if !strings.HasPrefix(md, "![64 people  really  x   ](data:image/svg+xml;base64,") {
		t.Errorf("unexpected image markdown: %s", md)
	}
	if !strings.HasSuffix(md, "PHN2Zy8+)") {
		t.Errorf("payload must be the base64 of the svg: %s", md)
	}
}

func TestStrip(t *testing.T) {
	svg := Strip([]int64{0, 1, 5, 10}, Style{})
	if got := count(svg, "<rect"); got != 4 {
		t.Errorf("bars = %d, want 4", got)
	}
	if !strings.Contains(svg, `fill="#8b8d98"`) {
		t.Errorf("an empty day must leave a grey tick")
	}
	if !strings.Contains(Strip(nil, Style{}), "</svg>") {
		t.Errorf("no values must still be a valid picture")
	}
}

func TestTenths(t *testing.T) {
	for n, want := range map[int]string{0: "0.0", 7: "0.7", 1234: "123.4", -15: "-1.5"} {
		if got := tenths(n); got != want {
			t.Errorf("tenths(%d) = %s, want %s", n, got, want)
		}
	}
}
