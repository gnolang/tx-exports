// Package chart draws charts for realm pages: bar, horizontal bar, line,
// area, sparkline and donut charts, rendered on chain as SVG images that
// gnoweb shows inline.
//
//	chart.Bar("Claims per day", []chart.Point{{"Mon", 12}, {"Tue", 30}}, chart.Options{})
//
// Charts read on both of gnoweb's themes (see package svg for the colors),
// carry an alt text that says what they show, and stay within a fixed size
// budget however much data they get: long series are averaged into fewer
// points, and extra donut slices are merged into "Other".
package chart

import (
	"strings"

	"gno.land/p/nym-bobkit001/svg/v0"
)

// Point is one labeled value.
type Point struct {
	Label string
	Value float64
}

// Series is one named line or set of bars.
type Series struct {
	Name   string
	Values []float64
	Color  string // optional; defaults to the palette
}

// Options tune a chart. The zero value is a sensible default.
type Options struct {
	Width  float64 // pixels; default 640, clamped to 160..1200
	Height float64 // pixels; default 260, clamped to 80..800

	Format Format // how values are written; default Compact
	Prefix string // before every value, e.g. "$"
	Suffix string // after every value, e.g. " GNOT"

	ShowValues bool // write each bar's value on it
	HideGrid   bool // no horizontal grid lines
	HideLegend bool // no legend, even with several series

	// Stacked stacks the series of a multi-series bar chart instead of
	// grouping them.
	Stacked bool
	// Area fills the space under each line of a line chart.
	Area   bool
	Colors []string // series colors, in order; defaults to the palette

	// MaxPoints caps the points of a line chart (default 240, at most
	// 1000) and the bars of a bar chart (default 60, at most 200). Longer
	// data is merged into buckets, and the alt text says so.
	MaxPoints int
	// Sum merges a bucket by adding its values instead of averaging them.
	// Use it for counts (claims per day), where a bucket of seven days
	// should show the week's total; leave it off for levels (holders,
	// price), where the average is the honest value.
	Sum bool
}

func (o Options) size(dw, dh float64) (float64, float64) {
	w, h := o.Width, o.Height
	if w <= 0 {
		w = dw
	}
	if h <= 0 {
		h = dh
	}
	return clamp(w, 160, 1200), clamp(h, 80, 800)
}

func (o Options) color(i int) string {
	if i < len(o.Colors) && validColor(o.Colors[i]) {
		return o.Colors[i]
	}
	return svg.Color(i)
}

// maxSeries is the most series a chart draws; more are dropped.
const maxSeries = 12

// limit returns o.MaxPoints within [2, ceiling], or def when unset.
func (o Options) limit(def, ceiling int) int {
	m := o.MaxPoints
	if m <= 0 {
		m = def
	}
	if m < 2 {
		m = 2
	}
	if m > ceiling {
		m = ceiling
	}
	return m
}

// bucketNote says how a downsampled series was merged, for alt text.
func bucketNote(n, shown int, o Options) string {
	if n <= shown || shown == 0 {
		return ""
	}
	how := "averages"
	if o.Sum {
		how = "adds up"
	}
	return " Each point " + how + " about " + count((n+shown-1)/shown) + " values, labeled by the last."
}

func (o Options) fmt(v float64) string {
	return formatValue(v, o.Format, o.Prefix, o.Suffix)
}

// validColor accepts #rgb and #rrggbb only, so a color option cannot carry
// anything else into the SVG.
func validColor(c string) bool {
	if len(c) != 4 && len(c) != 7 || c[0] != '#' {
		return false
	}
	for i := 1; i < len(c); i++ {
		ch := c[i]
		if !(ch >= '0' && ch <= '9') && !(ch >= 'a' && ch <= 'f') && !(ch >= 'A' && ch <= 'F') {
			return false
		}
	}
	return true
}

const (
	fontSize   = 13.0
	titleSize  = 15.0
	labelColor = svg.Ink
)

// plot is the drawing area of a chart with axes.
type plot struct {
	d                      *svg.Doc
	left, top, right, base float64 // plot box: x from left to right, y from top to base
	min, max               float64
}

func (p *plot) y(v float64) float64 {
	if p.max == p.min {
		return p.base
	}
	return p.base - (v-p.min)/(p.max-p.min)*(p.base-p.top)
}

// newPlot draws the title, the legend and the value axis, and returns the
// area left for the data.
func newPlot(title string, w, h float64, lo, hi float64, o Options, legend []string) *plot {
	d := svg.New(w, h)
	if title != "" {
		d.Title(title)
	}
	top := 10.0
	if title != "" {
		d.Text(0, 16, svg.Truncate(title, titleSize, w), titleSize, svg.Start, labelColor, 600)
		top = 30
	}
	if len(legend) > 1 && !o.HideLegend {
		top = drawLegend(d, legend, o, w, top)
	}
	if o.Format == Integer && hi-lo < 4 {
		// Whole-number axes need whole-number steps: 0..1 would label
		// 0, 0.25, 0.5 … as 0, 0, 1 ….
		hi = lo + 4
	}
	ticks, min, max := niceTicks(lo, hi, 4)
	// The axis labels' width decides where the plot starts.
	labelW := 0.0
	for _, t := range ticks {
		if lw := svg.TextWidth(o.fmt(t), fontSize); lw > labelW {
			labelW = lw
		}
	}
	p := &plot{d: d, left: labelW + 8, top: top + 10, right: w - 4, base: h - 22, min: min, max: max}
	for _, t := range ticks {
		y := p.y(t)
		if !o.HideGrid {
			op := "0.25"
			if t == 0 {
				op = "0.6"
			}
			d.Line(p.left, y, p.right, y, svg.Grid, 1, "stroke-opacity", op)
		}
		d.Text(p.left-6, y+4, o.fmt(t), fontSize, svg.End, labelColor, 400)
	}
	return p
}

// drawLegend writes the series names with their color swatches in rows
// under the title, and returns the y where the plot can start.
func drawLegend(d *svg.Doc, names []string, o Options, w, top float64) float64 {
	x := 0.0
	y := top + 4
	for i, n := range names {
		n = svg.Truncate(n, fontSize, 160)
		itemW := 14 + svg.TextWidth(n, fontSize) + 14
		if x > 0 && x+itemW > w {
			x = 0
			y += 18
		}
		d.Rect(x, y, 10, 10, 2, o.color(i))
		d.Text(x+14, y+9.5, n, fontSize, svg.Start, labelColor, 400)
		x += itemW
	}
	return y + 16
}

// labelBox is one placed x axis label: its text, anchor point and edges.
type labelBox struct {
	text    string
	x, l, r float64
	anchor  svg.Anchor
}

// xLabels writes category labels under the plot. Labels are placed left
// to right and any label that would touch the one before it is skipped;
// the last label always shows, since the latest point is the one people
// look for. centers are the labels' x positions and slot the spacing.
func xLabels(p *plot, labels []string, centers []float64, slot float64) {
	n := len(labels)
	if n == 0 {
		return
	}
	const gap = 10.0
	w := p.d.Width()
	maxW := maxF(minF(slot*3, 120), 24)
	place := func(i int) labelBox {
		t := svg.Truncate(labels[i], fontSize, maxW)
		tw := svg.TextWidth(t, fontSize)
		b := labelBox{text: t, x: centers[i], anchor: svg.Middle, l: centers[i] - tw/2, r: centers[i] + tw/2}
		if b.l < 0 {
			b = labelBox{text: t, x: 0, anchor: svg.Start, l: 0, r: tw}
		}
		if b.r > w {
			b = labelBox{text: t, x: w, anchor: svg.End, l: w - tw, r: w}
		}
		return b
	}
	last := place(n - 1)
	right := -gap
	for i := 0; i < n-1; i++ {
		b := place(i)
		if b.l < right+gap || b.r > last.l-gap {
			continue
		}
		p.d.Text(b.x, p.base+16, b.text, fontSize, b.anchor, labelColor, 400)
		right = b.r
	}
	p.d.Text(last.x, p.base+16, last.text, fontSize, last.anchor, labelColor, 400)
}

// empty draws the placeholder shown when a chart has no data.
func empty(title string, w, h float64) string {
	d := svg.New(w, h)
	if title != "" {
		d.Title(title)
		d.Text(0, 16, svg.Truncate(title, titleSize, w), titleSize, svg.Start, labelColor, 600)
	}
	d.Rect(0.5, 30.5, w-1, h-31, 8, "none", "stroke", svg.Grid, "stroke-opacity", "0.4", "stroke-dasharray", "4 4")
	d.Text(w/2, 30+(h-30)/2+4, "No data yet", 13, svg.Middle, labelColor, 500)
	alt := "No data yet"
	if title != "" {
		alt = title + ": no data yet"
	}
	return d.Image(alt)
}

func clamp(v, lo, hi float64) float64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

func minF(a, b float64) float64 {
	if a < b {
		return a
	}
	return b
}

func maxF(a, b float64) float64 {
	if a > b {
		return a
	}
	return b
}

func oneLine(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	return strings.TrimSpace(s)
}
