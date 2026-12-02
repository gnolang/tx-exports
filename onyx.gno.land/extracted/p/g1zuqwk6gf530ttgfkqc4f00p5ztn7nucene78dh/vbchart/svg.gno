package vbchart

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Line is one series on a chart.
type Line struct {
	Name   string
	Color  string // CSS colour, e.g. "#d4a017"
	Values []int64
}

// Chart describes a small line chart. All lines share one y axis.
type Chart struct {
	Title    string
	Width    int
	Height   int
	Lines    []Line
	Decimals int    // used to format the y-axis labels
	XStart   string // label under the left edge, e.g. a date
	XEnd     string // label under the right edge
}

const (
	padL = 74
	padR = 14
	padT = 30
	padB = 34
)

// escapeXML makes s safe inside SVG text and attribute values.
func escapeXML(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "\"", "&quot;")
	s = strings.ReplaceAll(s, "'", "&#39;")
	return s
}

// safeColor accepts only "#rgb"/"#rrggbb" hex colours and falls back to a
// neutral grey, so a caller cannot inject attributes through Color.
func safeColor(c string) string {
	if len(c) != 4 && len(c) != 7 {
		return "#888888"
	}
	if c[0] != '#' {
		return "#888888"
	}
	for i := 1; i < len(c); i++ {
		ch := c[i]
		isHex := (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F')
		if !isHex {
			return "#888888"
		}
	}
	return c
}

func itoa(i int) string { return strconv.Itoa(i) }

// SVG returns the chart as an SVG document.
func (c Chart) SVG() string {
	w, h := c.Width, c.Height
	if w <= 0 {
		w = 640
	}
	if h <= 0 {
		h = 220
	}
	plotW := w - padL - padR
	plotH := h - padT - padB

	// shared y range
	first := true
	var lo, hi int64
	maxN := 0
	for _, ln := range c.Lines {
		if len(ln.Values) == 0 {
			continue
		}
		l, u := MinMax(ln.Values)
		if first || l < lo {
			lo = l
		}
		if first || u > hi {
			hi = u
		}
		first = false
		if len(ln.Values) > maxN {
			maxN = len(ln.Values)
		}
	}
	if hi == lo {
		// give a flat series some room
		pad := hi / 100
		if pad == 0 {
			pad = 1
		}
		lo -= pad
		hi += pad
	}

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(w) + `" height="` + itoa(h) + `" viewBox="0 0 ` + itoa(w) + " " + itoa(h) + `" font-family="system-ui,-apple-system,Segoe UI,Roboto,sans-serif">`)
	b.WriteString(`<rect width="100%" height="100%" rx="10" fill="#fbfaf7" stroke="#e7e2d6"/>`)
	if c.Title != "" {
		b.WriteString(`<text x="` + itoa(padL) + `" y="20" font-size="13" font-weight="600" fill="#2b2b2b">` + escapeXML(c.Title) + `</text>`)
	}
	// grid + y labels (4 bands)
	for i := 0; i <= 4; i++ {
		y := padT + plotH*i/4
		v := hi - (hi-lo)*int64(i)/4
		b.WriteString(`<line x1="` + itoa(padL) + `" x2="` + itoa(w-padR) + `" y1="` + itoa(y) + `" y2="` + itoa(y) + `" stroke="#ece7dc" stroke-width="1"/>`)
		b.WriteString(`<text x="` + itoa(padL-8) + `" y="` + itoa(y+4) + `" font-size="10" text-anchor="end" fill="#777">` + escapeXML(Compact(v, c.Decimals)) + `</text>`)
	}
	if c.XStart != "" {
		b.WriteString(`<text x="` + itoa(padL) + `" y="` + itoa(h-12) + `" font-size="10" fill="#777">` + escapeXML(c.XStart) + `</text>`)
	}
	if c.XEnd != "" {
		b.WriteString(`<text x="` + itoa(w-padR) + `" y="` + itoa(h-12) + `" font-size="10" text-anchor="end" fill="#777">` + escapeXML(c.XEnd) + `</text>`)
	}

	// lines, right-aligned so the latest point of every series sits on the right edge
	legendX := w - padR
	for li := len(c.Lines) - 1; li >= 0; li-- {
		ln := c.Lines[li]
		n := len(ln.Values)
		if n == 0 {
			continue
		}
		color := safeColor(ln.Color)
		pts := make([]string, 0, n)
		lastX, lastY := 0, 0
		for i, v := range ln.Values {
			idx := maxN - n + i
			x := padL
			if maxN > 1 {
				x = padL + plotW*idx/(maxN-1)
			}
			y := padT + int(int64(plotH)*(hi-v)/(hi-lo))
			pts = append(pts, itoa(x)+","+itoa(y))
			lastX, lastY = x, y
		}
		if n == 1 {
			b.WriteString(`<circle cx="` + itoa(lastX) + `" cy="` + itoa(lastY) + `" r="3" fill="` + color + `"/>`)
		} else {
			b.WriteString(`<polyline fill="none" stroke="` + color + `" stroke-width="2.2" stroke-linejoin="round" stroke-linecap="round" points="` + strings.Join(pts, " ") + `"/>`)
			b.WriteString(`<circle cx="` + itoa(lastX) + `" cy="` + itoa(lastY) + `" r="3.2" fill="` + color + `"/>`)
		}
		if ln.Name != "" {
			label := escapeXML(ln.Name)
			b.WriteString(`<text x="` + itoa(legendX) + `" y="20" font-size="11" text-anchor="end" fill="` + color + `">● ` + label + `</text>`)
			legendX -= 14 + 7*len(ln.Name)
		}
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// Markdown returns the chart as an inline markdown image (an SVG data URI),
// which gnoweb renders directly.
func (c Chart) Markdown(alt string) string {
	alt = strings.NewReplacer("[", "", "]", "", "\n", " ").Replace(alt)
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(c.SVG())) + ")"
}

// SparkSVG renders values as a tiny inline line chart (no axes), returned
// as a markdown image. Use it in table cells.
func SparkSVG(values []int64, width, height int, color string) string {
	if len(values) == 0 {
		return ""
	}
	if width <= 0 {
		width = 110
	}
	if height <= 0 {
		height = 26
	}
	color = safeColor(color)
	lo, hi := MinMax(values)
	n := len(values)
	pad := 3
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(width) + `" height="` + itoa(height) + `" viewBox="0 0 ` + itoa(width) + " " + itoa(height) + `">`)
	pts := make([]string, 0, n)
	lastX, lastY := 0, 0
	for i, v := range values {
		x := pad
		if n > 1 {
			x = pad + (width-2*pad)*i/(n-1)
		}
		y := height / 2
		if hi > lo {
			y = pad + int(int64(height-2*pad)*(hi-v)/(hi-lo))
		}
		pts = append(pts, itoa(x)+","+itoa(y))
		lastX, lastY = x, y
	}
	if n > 1 {
		b.WriteString(`<polyline fill="none" stroke="` + color + `" stroke-width="1.6" stroke-linejoin="round" points="` + strings.Join(pts, " ") + `"/>`)
	}
	b.WriteString(`<circle cx="` + itoa(lastX) + `" cy="` + itoa(lastY) + `" r="2.2" fill="` + color + `"/></svg>`)
	return "![trend](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(b.String())) + ")"
}
