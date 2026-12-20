package dots

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Style is the two colours of a chart and the colour of its text.
type Style struct {
	Solid string // the group the chart is about
	Ring  string // everything else
	Text  string // labels
}

// Default reads on white and on near-black pages.
var Default = Style{Solid: "#e5484d", Ring: "#8b8d98", Text: "#777a85"}

func (s Style) orDefault() Style {
	if s.Solid == "" {
		s.Solid = Default.Solid
	}
	if s.Ring == "" {
		s.Ring = Default.Ring
	}
	if s.Text == "" {
		s.Text = Default.Text
	}
	return s
}

const (
	width = 720 // every chart is drawn 720 units wide and scales with the page
	font  = `font-family="ui-sans-serif,system-ui,-apple-system,Segoe UI,sans-serif"`
)

// Image wraps an SVG in a markdown image with a data URI, which is how
// gnoweb shows pictures made by a realm. alt is the text a screen reader
// gets, so it should say what the chart shows.
func Image(svg, alt string) string {
	return "![" + cleanAlt(alt) + "](data:image/svg+xml;base64," +
		base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

// cleanAlt keeps alt text from closing the markdown image early.
func cleanAlt(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '[', ']', '(', ')', '\\', '\n', '\r', '`', '<', '>':
			b.WriteByte(' ')
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// Unit returns the round number of things one dot should stand for so
// that max things fit in at most limit dots: 1, 2, 5, 10, 20, 50, ...
func Unit(max, limit int64) int64 {
	if limit < 1 {
		limit = 1
	}
	unit := int64(1)
	steps := [3]int64{2, 5, 10}
	for pow := int64(1); ; pow *= 10 {
		for _, s := range steps {
			if ceilDiv(max, unit) <= limit {
				return unit
			}
			unit = pow * s
		}
		if pow > 1e17 { // out of int64 range for the next step
			return unit
		}
	}
}

// ceilDiv divides rounding up, so that a non-zero count never shows as
// zero dots.
func ceilDiv(n, unit int64) int64 {
	if n <= 0 {
		return 0
	}
	return (n + unit - 1) / unit
}

// ---- grid ----

// GridSpec describes a field of dots, one per thing.
type GridSpec struct {
	Total int64 // all things
	Solid int64 // how many of them are drawn solid; the rest are rings

	// MarkedSolid and MarkedRing put a small centre mark on that many
	// solid dots and rings, for a third fact such as "here today".
	MarkedSolid int64
	MarkedRing  int64

	// Legend lines, drawn to the right of the field. Empty lines are
	// skipped. The package escapes them.
	SolidLabel  string
	RingLabel   string
	MarkedLabel string

	Style Style
}

const (
	gridCols  = 16
	gridStep  = 30
	gridLimit = 160 // at most ten rows
)

// Grid draws the field. Above 160 things one dot stands for a round
// number of them, and GridUnit reports that number.
func Grid(g GridSpec) string {
	st := g.Style.orDefault()
	unit := GridUnit(g.Total)
	total := ceilDiv(g.Total, unit)
	solid := ceilDiv(clamp(g.Solid, 0, g.Total), unit)
	if solid > total {
		solid = total
	}
	markS := ceilDiv(clamp(g.MarkedSolid, 0, g.Solid), unit)
	markR := ceilDiv(clamp(g.MarkedRing, 0, g.Total-g.Solid), unit)
	if markS > solid {
		markS = solid
	}
	if markR > total-solid {
		markR = total - solid
	}

	rows := (total + gridCols - 1) / gridCols
	if rows < 3 {
		rows = 3 // room for the legend
	}
	height := int(rows)*gridStep + 18

	var b strings.Builder
	open(&b, height)
	for i := int64(0); i < total; i++ {
		cx := 22 + int(i%gridCols)*gridStep
		cy := 24 + int(i/gridCols)*gridStep
		if i < solid {
			// Marks go on the last solid dots and the first rings, so the
			// marked dots sit together where the two groups meet.
			dot(&b, cx, cy, true, i >= solid-markS, st)
		} else {
			dot(&b, cx, cy, false, i < solid+markR, st)
		}
	}

	lx, ly := 530, 26
	legend := func(label string, isSolid, marked bool) {
		if label == "" {
			return
		}
		dot(&b, lx, ly, isSolid, marked, st)
		text(&b, lx+18, ly+5, 14, "start", label, st)
		ly += 30
	}
	legend(g.SolidLabel, true, false)
	legend(g.RingLabel, false, false)
	legend(g.MarkedLabel, false, true)
	if unit > 1 {
		text(&b, lx-8, ly+5, 14, "start", "one dot = "+strconv.FormatInt(unit, 10), st)
	}
	b.WriteString("</svg>")
	return b.String()
}

// GridUnit is the number of things one dot stands for in a Grid of
// total things.
func GridUnit(total int64) int64 {
	return Unit(total, gridLimit)
}

// ---- columns ----

// Column is one step along the bottom of a Columns chart, usually a day.
type Column struct {
	Solid int64 // drawn first, from the bottom
	Ring  int64 // stacked on top
}

// ColumnsSpec describes a row of dot stacks.
type ColumnsSpec struct {
	Columns []Column // at most 30 are drawn; the last ones win

	// Labels under the left and right ends, and a note placed above the
	// tallest column. The package escapes them.
	LeftLabel  string
	RightLabel string
	PeakLabel  string

	Style Style
}

const (
	colMax    = 30
	colHeight = 12 // dots in the tallest column
	colBase   = 170
	colRise   = 136 // tenths of a unit between dots: 13.6
)

// Columns draws one stack of dots per column. If the tallest column
// would need more than 12 dots, one dot stands for a round number of
// things, and ColumnsUnit reports that number.
func Columns(c ColumnsSpec) string {
	st := c.Style.orDefault()
	cols := c.Columns
	if len(cols) > colMax {
		cols = cols[len(cols)-colMax:]
	}
	unit := ColumnsUnit(cols)

	var b strings.Builder
	open(&b, 206)
	b.WriteString(`<line x1="8" y1="182" x2="712" y2="182" stroke="` + st.Ring + `" stroke-opacity=".45"/>`)

	// Spread the columns over the full width whatever their number.
	step10 := 6960 / colMax // tenths: 23.2 units for 30 columns
	if n := len(cols); n > 0 && n < colMax {
		step10 = 6960 / maxInt(n, 12)
	}
	peak, peakAt := int64(-1), 0
	for i, col := range cols {
		solid := ceilDiv(col.Solid, unit)
		ring := ceilDiv(col.Ring, unit)
		if solid+ring > colHeight { // rounding up twice can overshoot by one
			ring = colHeight - solid
		}
		if n := col.Solid + col.Ring; n > peak {
			peak, peakAt = n, i
		}
		x10 := 200 + i*step10
		for k := int64(0); k < solid+ring; k++ {
			y10 := colBase*10 - int(k)*colRise
			if k < solid {
				b.WriteString(`<circle cx="` + tenths(x10) + `" cy="` + tenths(y10) + `" r="5.2" fill="` + st.Solid + `"/>`)
			} else {
				b.WriteString(`<circle cx="` + tenths(x10) + `" cy="` + tenths(y10) + `" r="4.2" fill="none" stroke="` + st.Ring + `" stroke-width="2"/>`)
			}
		}
	}

	text(&b, 12, 201, 13, "start", c.LeftLabel, st)
	text(&b, 708, 201, 13, "end", c.RightLabel, st)
	if c.PeakLabel != "" && peak > 0 {
		top := ceilDiv(peak, unit)
		if top > colHeight {
			top = colHeight
		}
		x := (200 + peakAt*step10) / 10
		y := colBase - int(top)*colRise/10 - 4
		anchor, dx := "start", 10
		if x > 560 { // keep the note inside the picture
			anchor, dx = "end", -10
		}
		if y < 12 {
			y = 12
		}
		text(&b, x+dx, y, 13, anchor, c.PeakLabel, st)
	}
	if unit > 1 {
		text(&b, 12, 14, 13, "start", "one dot = "+strconv.FormatInt(unit, 10), st)
	}
	b.WriteString("</svg>")
	return b.String()
}

// ColumnsUnit is the number of things one dot stands for in a Columns
// chart of cols.
func ColumnsUnit(cols []Column) int64 {
	if len(cols) > colMax {
		cols = cols[len(cols)-colMax:]
	}
	var max int64
	for _, c := range cols {
		if n := c.Solid + c.Ring; n > max {
			max = n
		}
	}
	// One spare dot of headroom, because solid and ring round up apart.
	return Unit(max, colHeight-1)
}

// ---- strip ----

// Strip draws a small row of bars, for use inside a table cell. It is
// the one chart here that is not made of dots: at this size a reader
// wants the shape of the trend, not a count. At most 30 values are
// drawn; the last ones win.
func Strip(values []int64, style Style) string {
	st := style.orDefault()
	if len(values) > colMax {
		values = values[len(values)-colMax:]
	}
	var max int64 = 1
	for _, v := range values {
		if v > max {
			max = v
		}
	}
	const h = 22
	w := colMax*5 - 1
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ` + strconv.Itoa(w) + ` ` + strconv.Itoa(h) +
		`" width="` + strconv.Itoa(w) + `" height="` + strconv.Itoa(h) + `">`)
	x := (colMax - len(values)) * 5 // right-aligned: the last bar is always today
	for _, v := range values {
		bar := int(v * (h - 2) / max)
		color := st.Solid
		if v <= 0 {
			bar, color = 2, st.Ring // an empty day still leaves a tick
		} else if bar < 3 {
			bar = 3
		}
		b.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(h-bar) + `" width="4" height="` + strconv.Itoa(bar) +
			`" rx="1" fill="` + color + `"/>`)
		x += 5
	}
	b.WriteString("</svg>")
	return b.String()
}

// ---- drawing helpers ----

func open(b *strings.Builder, height int) {
	h := strconv.Itoa(height)
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 720 ` + h + `" width="720" height="` + h + `">`)
}

// dot draws one mark of the legend and the grid.
func dot(b *strings.Builder, cx, cy int, solid, marked bool, st Style) {
	x, y := strconv.Itoa(cx), strconv.Itoa(cy)
	if solid {
		b.WriteString(`<circle cx="` + x + `" cy="` + y + `" r="9" fill="` + st.Solid + `"/>`)
		if marked {
			b.WriteString(`<circle cx="` + x + `" cy="` + y + `" r="3" fill="#fff"/>`)
		}
		return
	}
	b.WriteString(`<circle cx="` + x + `" cy="` + y + `" r="7.75" fill="none" stroke="` + st.Ring + `" stroke-width="2.5"/>`)
	if marked {
		b.WriteString(`<circle cx="` + x + `" cy="` + y + `" r="3" fill="` + st.Ring + `"/>`)
	}
}

func text(b *strings.Builder, x, y, size int, anchor, s string, st Style) {
	if s == "" {
		return
	}
	b.WriteString(`<text x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `" ` + font + ` font-size="` + strconv.Itoa(size) +
		`" text-anchor="` + anchor + `" fill="` + st.Text + `">` + escape(s) + `</text>`)
}

// escape makes any string safe as SVG text.
func escape(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '&':
			b.WriteString("&amp;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '"':
			b.WriteString("&quot;")
		case '\'':
			b.WriteString("&#39;")
		default:
			if r < 0x20 {
				b.WriteByte(' ')
			} else {
				b.WriteRune(r)
			}
		}
	}
	return b.String()
}

// tenths prints n/10 with one decimal: 1234 is "123.4".
func tenths(n int) string {
	sign := ""
	if n < 0 {
		sign, n = "-", -n
	}
	return sign + strconv.Itoa(n/10) + "." + strconv.Itoa(n%10)
}

func clamp(n, lo, hi int64) int64 {
	if n < lo {
		return lo
	}
	if n > hi {
		return hi
	}
	return n
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}
