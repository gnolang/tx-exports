package kitty

// Charts are small SVGs embedded as data: images, which gnoweb renders inline.

import (
	"encoding/base64"
	"math"
	"strconv"
	"strings"

	"gno.land/p/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/settle"
)

const (
	colorOwed  = "#2f9e44" // green: is owed
	colorOwes  = "#e8590c" // orange: owes
	colorBar   = "#1c7ed6"
	colorText  = "#868e96"
	colorAxis  = "#adb5bd"
	chartWidth = 640
)

type bar struct {
	Label string
	Value int64
}

// balanceChart draws one horizontal bar per member, from a centre axis:
// right and green when owed, left and orange when owing.
func balanceChart(bars []bar) string {
	var max int64
	for _, b := range bars {
		v := b.Value
		if v < 0 {
			v = -v
		}
		if v > max {
			max = v
		}
	}
	const row, top, labelW = 30, 10, 120
	h := top*2 + row*len(bars)
	mid := labelW + (chartWidth-labelW)/2
	half := (chartWidth-labelW)/2 - 100 // room for the amount text
	var sb strings.Builder
	sb.WriteString(svgOpen(chartWidth, h))
	sb.WriteString(line(mid, top-4, mid, h-top+4, colorAxis))
	for i, b := range bars {
		y := top + i*row
		sb.WriteString(text(8, y+19, b.Label, colorText, "start"))
		w := 0
		if max > 0 {
			v := b.Value
			if v < 0 {
				v = -v
			}
			w = barWidth(v, max, half)
			if w == 0 && v != 0 {
				w = 2
			}
		}
		amount := signedShort(b.Value)
		switch {
		case b.Value > 0:
			sb.WriteString(rect(mid, y+6, w, row-12, colorOwed))
			sb.WriteString(text(mid+w+6, y+19, amount, colorOwed, "start"))
		case b.Value < 0:
			sb.WriteString(rect(mid-w, y+6, w, row-12, colorOwes))
			sb.WriteString(text(mid-w-6, y+19, amount, colorOwes, "end"))
		default:
			sb.WriteString(text(mid+6, y+19, "settled", colorText, "start"))
		}
	}
	sb.WriteString("</svg>")
	return image("Balances", sb.String())
}

// barChart draws plain horizontal bars (spending per tag).
func barChart(alt string, bars []bar, unit string) string {
	var max int64
	for _, b := range bars {
		if b.Value > max {
			max = b.Value
		}
	}
	const row, top, labelW = 30, 10, 120
	h := top*2 + row*len(bars)
	full := chartWidth - labelW - 110
	var sb strings.Builder
	sb.WriteString(svgOpen(chartWidth, h))
	for i, b := range bars {
		y := top + i*row
		sb.WriteString(text(8, y+19, b.Label, colorText, "start"))
		w := 0
		if max > 0 {
			w = barWidth(b.Value, max, full)
		}
		if w < 2 {
			w = 2
		}
		sb.WriteString(rect(labelW, y+6, w, row-12, colorBar))
		sb.WriteString(text(labelW+w+6, y+19, gnotShort(b.Value)+unit, colorText, "start"))
	}
	sb.WriteString("</svg>")
	return image(alt, sb.String())
}

func svgOpen(w, h int) string {
	return `<svg xmlns="http://www.w3.org/2000/svg" width="` + strconv.Itoa(w) + `" height="` + strconv.Itoa(h) +
		`" viewBox="0 0 ` + strconv.Itoa(w) + ` ` + strconv.Itoa(h) + `" font-family="sans-serif" font-size="13">`
}

func rect(x, y, w, h int, fill string) string {
	return `<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `" width="` + strconv.Itoa(w) +
		`" height="` + strconv.Itoa(h) + `" rx="3" fill="` + fill + `"/>`
}

func line(x1, y1, x2, y2 int, stroke string) string {
	return `<line x1="` + strconv.Itoa(x1) + `" y1="` + strconv.Itoa(y1) + `" x2="` + strconv.Itoa(x2) +
		`" y2="` + strconv.Itoa(y2) + `" stroke="` + stroke + `" stroke-width="1"/>`
}

func text(x, y int, s, fill, anchor string) string {
	return `<text x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `" fill="` + fill +
		`" text-anchor="` + anchor + `">` + xmlEscape(s) + `</text>`
}

func xmlEscape(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, `"`, "&quot;")
	return s
}

// image embeds svg in markdown as a base64 data: URL.
func image(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

// pair is one member's row in pairChart.
type pair struct {
	Label       string
	Paid, Share int64
}

// pairChart draws two bars per member: what they paid (blue) and their
// share of the expenses (orange).
func pairChart(rows []pair) string {
	var max int64
	for _, r := range rows {
		if r.Paid > max {
			max = r.Paid
		}
		if r.Share > max {
			max = r.Share
		}
	}
	const row, top, labelW = 36, 30, 120
	full := chartWidth - labelW - 110
	var sb strings.Builder
	sb.WriteString(svgOpen(chartWidth, top+row*len(rows)+6))
	sb.WriteString(rect(labelW, 8, 12, 12, colorBar) + text(labelW+18, 19, "paid", colorText, "start"))
	sb.WriteString(rect(labelW+70, 8, 12, 12, colorOwes) + text(labelW+88, 19, "share", colorText, "start"))
	for i, r := range rows {
		y := top + i*row
		sb.WriteString(text(8, y+20, r.Label, colorText, "start"))
		for j, v := range []int64{r.Paid, r.Share} {
			w, c, yy := barWidth(v, max, full), colorBar, y+3+j*15
			if j == 1 {
				c = colorOwes
			}
			sb.WriteString(rect(labelW, yy, w, 12, c) + text(labelW+w+6, yy+11, gnotShort(v), colorText, "start"))
		}
	}
	sb.WriteString("</svg>")
	return image("Paid and share per member", sb.String())
}

// buckets turns spending per day (unix day -> amount) into at most 120
// columns: one per day for up to 62 days, else one per week (or per n
// weeks). It returns the columns and the days each one covers.
func buckets(perDay map[int64]int64, first, last int64) ([]int64, int64) {
	size := int64(1)
	if span := last - first + 1; span > 62 {
		size = 7 * ((span + 7*120 - 1) / (7 * 120))
	}
	out := make([]int64, (last-first)/size+1)
	for d, v := range perDay {
		out[(d-first)/size] += v
	}
	return out, size
}

// timelineChart draws spending columns, oldest left, with the first and last
// dates under the axis.
func timelineChart(vals []int64, first, last string) string {
	const h, pad, bottom = 170, 10, 22
	var max int64
	for _, v := range vals {
		if v > max {
			max = v
		}
	}
	bw := (chartWidth - 2*pad) / len(vals)
	var sb strings.Builder
	sb.WriteString(svgOpen(chartWidth, h))
	sb.WriteString(line(pad, h-bottom, chartWidth-pad, h-bottom, colorAxis))
	for i, v := range vals {
		bh := barWidth(v, max, h-bottom-pad-20)
		if bh > 0 {
			sb.WriteString(rect(pad+i*bw, h-bottom-bh, bw-1, bh, colorBar))
		}
	}
	sb.WriteString(text(pad, 16, "max "+gnotShort(max), colorText, "start"))
	sb.WriteString(text(pad, h-5, first, colorText, "start") + text(chartWidth-pad, h-5, last, colorText, "end"))
	sb.WriteString("</svg>")
	return image("Spending over time", sb.String())
}

// debtGraph draws a plan: everyone in it on a circle, each payment an arrow
// from payer (orange) to receiver (green), labelled with its amount.
func debtGraph(ts []settle.Transfer, name func(string) string) string {
	idx := map[string]int{}
	ids := []string{}
	pays := map[string]bool{}
	for _, t := range ts {
		for _, id := range []string{t.From, t.To} {
			if _, ok := idx[id]; !ok {
				idx[id] = len(ids)
				ids = append(ids, id)
			}
		}
		pays[t.From] = true
	}
	h, r := 320, 110.0
	if len(ids) > 8 {
		h, r = 480, 180.0
	}
	n := len(ids)
	xs, ys, cs := make([]float64, n), make([]float64, n), make([]float64, n)
	for i := range ids {
		s, c := math.Sincos(2*math.Pi*float64(i)/float64(n) - math.Pi/2)
		xs[i], ys[i], cs[i] = float64(chartWidth/2)+r*c, float64(h/2)+r*s, c
	}
	f := func(v float64) string { return strconv.Itoa(int(v)) }
	var sb strings.Builder
	sb.WriteString(svgOpen(chartWidth, h))
	sb.WriteString(`<defs><marker id="h" viewBox="0 0 10 10" refX="10" refY="5" markerWidth="7" markerHeight="7" orient="auto">` +
		`<path d="M0 0L10 5L0 10z" fill="` + colorBar + `"/></marker></defs>`)
	for _, t := range ts {
		a, b := idx[t.From], idx[t.To]
		dx, dy := xs[b]-xs[a], ys[b]-ys[a]
		d := math.Sqrt(dx*dx + dy*dy)
		ox, oy := dx*9/d, dy*9/d // stop at the node's edge
		sb.WriteString(`<line x1="` + f(xs[a]+ox) + `" y1="` + f(ys[a]+oy) + `" x2="` + f(xs[b]-ox) + `" y2="` + f(ys[b]-oy) +
			`" stroke="` + colorBar + `" stroke-width="1.5" marker-end="url(#h)"/>`)
		sb.WriteString(text(int(xs[a]+dx*0.45), int(ys[a]+dy*0.45)-3, gnotShort(t.Amount), "#495057", "middle"))
	}
	for i, id := range ids {
		c := colorOwed
		if pays[id] {
			c = colorOwes
		}
		sb.WriteString(`<circle cx="` + f(xs[i]) + `" cy="` + f(ys[i]) + `" r="7" fill="` + c + `"/>`)
		anchor := "middle"
		if cs[i] > 0.3 {
			anchor = "start"
		} else if cs[i] < -0.3 {
			anchor = "end"
		}
		lx, ly := xs[i]+(xs[i]-float64(chartWidth/2))*16/r, ys[i]+(ys[i]-float64(h/2))*16/r+5
		sb.WriteString(text(int(lx), int(ly), name(id), colorText, anchor))
	}
	sb.WriteString("</svg>")
	return image("Who pays whom, as a graph", sb.String())
}
