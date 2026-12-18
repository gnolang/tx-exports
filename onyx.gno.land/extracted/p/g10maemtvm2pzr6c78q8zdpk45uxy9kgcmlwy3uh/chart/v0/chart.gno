// Package chart draws small, integer-only SVG charts for Render pages.
//
// Every number is an int64 in the caller's own unit (paise, grams, votes),
// so a chart is byte-for-byte deterministic and costs no float maths.
// Charts are built on gno.land/p/nt/svg/v0 and returned either as raw SVG
// (SVG) or as a ready-to-print Markdown image (Render), which gnoweb shows
// inline as a data: image.
//
// Three kinds, kept small on purpose:
//
//	chart.Line{...}.Render("alt")       // one or more series over time
//	chart.Bars{...}.Render("alt")       // horizontal bars, one per label
//	chart.Sparkline(values, w, h, col)  // a word-sized trend line
package chart

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/nt/svg/v0"
)

// Missing marks a gap in a series: nothing was observed at that index.
// Lines break at gaps instead of inventing a value.
const Missing = int64(-9223372036854775808)

// Palette is used, in order, for series and bars without their own colour.
var Palette = []string{"#2563eb", "#d97706", "#059669", "#db2777", "#7c3aed"}

const (
	inkColor  = "#8a8f98" // axis labels: readable on light and dark gnoweb themes
	gridColor = "#8a8f9833"
	fontStyle = "font:12px sans-serif"
)

// Series is one named line.
type Series struct {
	Name   string
	Color  string  // empty = next Palette colour
	Values []int64 // one per x position; Missing for a gap
}

// Line is a multi-series line chart. X positions are evenly spaced.
type Line struct {
	Width, Height int                // pixels; zero = 640 x 260
	Labels        []string           // x labels, one per position; a few are drawn
	Series        []Series           // drawn in order, later on top
	Format        func(int64) string // y tick text; nil = plain integer
	FromZero      bool               // start the y axis at 0
}

// Bars is a horizontal bar chart, one bar per label. Long labels fit,
// which suits product and shop names.
type Bars struct {
	Width     int                // pixels; zero = 640
	Labels    []string           // one per bar
	Values    []int64            // one per bar, >= 0
	Colors    []string           // optional, one per bar
	Format    func(int64) string // value text at the bar end; nil = integer
	Highlight int                // index drawn in Palette[1]; -1 = none
}

// Render returns the chart as a Markdown image for a Render page.
func (l Line) Render(alt string) string { return image(alt, l.SVG()) }

// Render returns the chart as a Markdown image for a Render page.
func (b Bars) Render(alt string) string { return image(alt, b.SVG()) }

// SVG returns the chart as an SVG document.
func (l Line) SVG() string {
	w, h := l.Width, l.Height
	if w <= 0 {
		w = 640
	}
	if h <= 0 {
		h = 260
	}
	format := l.Format
	if format == nil {
		format = itoa
	}
	const left, right, top, bottom = 64, 16, 28, 28
	plotW, plotH := w-left-right, h-top-bottom

	n := 0
	lo, hi, seen := int64(0), int64(0), false
	for _, s := range l.Series {
		if len(s.Values) > n {
			n = len(s.Values)
		}
		for _, v := range s.Values {
			if v == Missing {
				continue
			}
			if !seen || v < lo {
				lo = v
			}
			if !seen || v > hi {
				hi = v
			}
			seen = true
		}
	}
	if l.FromZero && lo > 0 {
		lo = 0
	}
	ticks := Ticks(lo, hi, 4)
	lo, hi = ticks[0], ticks[len(ticks)-1]

	c := canvas(w, h)
	xAt := func(i int) int {
		if n <= 1 {
			return left + plotW/2
		}
		return left + i*plotW/(n-1)
	}
	yAt := func(v int64) int {
		return top + int((hi-v)*int64(plotH)/(hi-lo))
	}

	// Grid and y ticks.
	for _, t := range ticks {
		y := yAt(t)
		c.Append(hline(left, left+plotW, y, gridColor))
		c.Append(text(left-8, y+4, format(t), "end"))
	}
	// X labels: first, last and up to four between.
	if n > 0 && len(l.Labels) > 0 {
		step := (n + 4) / 5
		for i := 0; i < n && i < len(l.Labels); i++ {
			if i%step != 0 && i != n-1 {
				continue
			}
			if i != n-1 && n-1-i < step/2+1 && i != 0 {
				continue // keep the last label clear of its neighbour
			}
			anchor := "middle"
			if i == n-1 && n > 1 {
				anchor = "end"
			} else if i == 0 && n > 1 {
				anchor = "start"
			}
			c.Append(text(xAt(i), h-8, l.Labels[i], anchor))
		}
	}
	// Legend along the top.
	lx := left
	for si, s := range l.Series {
		col := pick(s.Color, si)
		c.Append(&svg.Rectangle{X: lx, Y: 8, Width: 10, Height: 10, Fill: col})
		c.Append(text(lx+14, 17, s.Name, "start"))
		lx += 24 + 7*len(s.Name)
	}
	// Lines, broken at gaps; a lone point becomes a dot.
	for si, s := range l.Series {
		col := pick(s.Color, si)
		pts := []string{}
		flush := func() {
			if len(pts) == 1 {
				xy := strings.Split(pts[0], ",")
				x, _ := strconv.Atoi(xy[0])
				y, _ := strconv.Atoi(xy[1])
				c.Append(&svg.Circle{CX: x, CY: y, R: 3, Fill: col})
			} else if len(pts) > 1 {
				pl := svg.NewPolyline(strings.Join(pts, " "), "none")
				pl.Attr.Stroke = col
				pl.Attr.StrokeWidth = "2"
				c.Append(pl)
			}
			pts = []string{}
		}
		for i, v := range s.Values {
			if v == Missing {
				flush()
				continue
			}
			pts = append(pts, itoa(int64(xAt(i)))+","+itoa(int64(yAt(v))))
		}
		flush()
	}
	return c.String()
}

// SVG returns the chart as an SVG document.
func (b Bars) SVG() string {
	w := b.Width
	if w <= 0 {
		w = 640
	}
	format := b.Format
	if format == nil {
		format = itoa
	}
	const rowH, barH, top = 30, 18, 8
	labelW := 0
	for _, s := range b.Labels {
		if 7*len(s) > labelW {
			labelW = 7 * len(s)
		}
	}
	if labelW > w/2 {
		labelW = w / 2
	}
	left := labelW + 12
	valueW := 90
	plotW := w - left - valueW

	var hi int64
	for _, v := range b.Values {
		if v > hi {
			hi = v
		}
	}
	if hi == 0 {
		hi = 1
	}
	h := top*2 + rowH*len(b.Values)
	c := canvas(w, h)
	for i, v := range b.Values {
		if v < 0 {
			v = 0
		}
		y := top + i*rowH
		col := ""
		if i < len(b.Colors) {
			col = b.Colors[i]
		}
		if col == "" {
			col = Palette[0]
			if i == b.Highlight {
				col = Palette[1]
			}
		}
		bw := int(v * int64(plotW) / hi)
		if bw < 2 {
			bw = 2
		}
		label := ""
		if i < len(b.Labels) {
			label = b.Labels[i]
		}
		c.Append(text(left-8, y+barH-4, label, "end"))
		c.Append(&svg.Rectangle{X: left, Y: y, Width: bw, Height: barH, RX: 3, RY: 3, Fill: col})
		c.Append(text(left+bw+6, y+barH-4, format(v), "start"))
	}
	return c.String()
}

// Sparkline returns a word-sized trend line as a Markdown image.
// Gaps (Missing) are skipped; the last point is marked with a dot.
func Sparkline(values []int64, width, height int, color string) string {
	if color == "" {
		color = Palette[0]
	}
	l := Line{Width: width, Height: height, Series: []Series{{Color: color, Values: values}}}
	lo, hi, n := int64(0), int64(0), 0
	pts := []string{}
	for _, v := range values {
		if v == Missing {
			continue
		}
		if n == 0 || v < lo {
			lo = v
		}
		if n == 0 || v > hi {
			hi = v
		}
		n++
	}
	if n == 0 {
		return ""
	}
	if hi == lo {
		hi, lo = hi+1, lo-1
	}
	last := ""
	for i, v := range values {
		if v == Missing {
			continue
		}
		x := 2
		if len(values) > 1 {
			x = 2 + i*(l.Width-4)/(len(values)-1)
		}
		y := 2 + int((hi-v)*int64(l.Height-4)/(hi-lo))
		last = itoa(int64(x)) + "," + itoa(int64(y))
		pts = append(pts, last)
	}
	c := canvas(width, height)
	pl := svg.NewPolyline(strings.Join(pts, " "), "none")
	pl.Attr.Stroke = color
	pl.Attr.StrokeWidth = "1.5"
	c.Append(pl)
	xy := strings.Split(last, ",")
	x, _ := strconv.Atoi(xy[0])
	y, _ := strconv.Atoi(xy[1])
	c.Append(&svg.Circle{CX: x, CY: y, R: 2, Fill: color})
	return image("trend", c.String())
}

// Ticks returns about n+1 round, evenly spaced values covering [lo, hi]:
// steps are 1, 2 or 5 times a power of ten.
func Ticks(lo, hi int64, n int) []int64 {
	if n < 1 {
		n = 1
	}
	if hi < lo {
		lo, hi = hi, lo
	}
	if hi == lo {
		pad := abs(hi) / 10
		if pad == 0 {
			pad = 1
		}
		lo, hi = lo-pad, hi+pad
	}
	span := hi - lo
	step := int64(1)
	for p := int64(1); ; p *= 10 {
		found := false
		for _, m := range []int64{1, 2, 5} {
			if m*p*int64(n) >= span {
				step, found = m*p, true
				break
			}
		}
		if found {
			break
		}
	}
	start := floorDiv(lo, step) * step
	end := -floorDiv(-hi, step) * step
	out := []int64{}
	for v := start; v <= end; v += step {
		out = append(out, v)
	}
	return out
}

// Escape makes text safe to place inside SVG markup.
func Escape(s string) string {
	if !strings.ContainsAny(s, `&<>"`) {
		return s
	}
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	return strings.ReplaceAll(s, `"`, "&quot;")
}

func canvas(w, h int) *svg.Canvas {
	c := svg.NewCanvas(w, h).WithViewBox(0, 0, w, h)
	c.AddStyle("text", fontStyle)
	return c
}

func image(alt, doc string) string {
	return "![" + strings.ReplaceAll(alt, "]", "") + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(doc)) + ")"
}

func text(x, y int, s, anchor string) *svg.Text {
	t := svg.NewText(x, y, Escape(s), inkColor)
	t.Attr.Style = "text-anchor:" + anchor
	return t
}

func hline(x1, x2, y int, col string) *svg.Path {
	p := svg.NewPath("M"+itoa(int64(x1))+" "+itoa(int64(y))+"H"+itoa(int64(x2)), "none")
	p.Attr.Stroke = col
	return p
}

func pick(col string, i int) string {
	if col != "" {
		return col
	}
	return Palette[i%len(Palette)]
}

func floorDiv(a, b int64) int64 {
	q := a / b
	if (a%b != 0) && ((a < 0) != (b < 0)) {
		q--
	}
	return q
}

func abs(v int64) int64 {
	if v < 0 {
		return -v
	}
	return v
}

func itoa(v int64) string { return strconv.FormatInt(v, 10) }
