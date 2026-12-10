package chart

import (
	"math"
	"strings"
	"time"

	"gno.land/p/nym-bobkit001/svg/v0"
)

// Heatmap shades a grid of values: rows by cols cells, darker for larger
// values. Good for activity by weekday and hour, or volume by pool and day.
// values[r][c] is the cell of row r and column c; missing cells are empty.
// At most 31 rows and 60 columns are drawn.
func Heatmap(title string, rows, cols []string, values [][]float64, o Options) string {
	title = oneLine(title)
	rows = cleanLabels(rows)
	cols = cleanLabels(cols)
	if len(rows) > 31 {
		rows = rows[:31]
	}
	if len(cols) > 60 {
		cols = cols[:60]
	}
	w, _ := o.size(480, 0)
	if len(rows) == 0 || len(cols) == 0 {
		return empty(title, w, 160)
	}
	hi := 0.0
	cell := func(r, c int) float64 {
		if r < len(values) && c < len(values[r]) {
			return clean(values[r][c])
		}
		return 0
	}
	for r := range rows {
		for c := range cols {
			hi = maxF(hi, cell(r, c))
		}
	}

	left := 0.0
	for _, l := range rows {
		left = maxF(left, svg.TextWidth(l, fontSize))
	}
	left = math.Min(math.Ceil(left)+8, w/3)
	top := 0.0
	if title != "" {
		top = 28
	}
	gap := 2.0
	size := math.Floor((w - left - gap*float64(len(cols))) / float64(len(cols)))
	size = clamp(size, 6, 40)
	h := top + float64(len(rows))*(size+gap) + 22 + 24
	color := o.color(0)

	d := svg.New(w, h)
	if title != "" {
		d.Title(title)
		d.Text(0, 16, svg.Truncate(title, titleSize, w), titleSize, svg.Start, labelColor, 600)
	}
	for r, rl := range rows {
		y := top + float64(r)*(size+gap)
		d.Text(left-6, y+size/2+4, svg.Truncate(rl, fontSize, left-6), fontSize, svg.End, labelColor, 400)
		for c := range cols {
			x := left + float64(c)*(size+gap)
			v := cell(r, c)
			if v <= 0 || hi <= 0 {
				d.Rect(x, y, size, size, 2, svg.Grid, "fill-opacity", "0.15")
				continue
			}
			d.Rect(x, y, size, size, 2, color, "fill-opacity", svg.N(shade(v/hi)))
		}
	}
	// Column labels, skipping any that would overlap.
	ly := top + float64(len(rows))*(size+gap) + 12
	lastEnd := -1e9
	for c, cl := range cols {
		x := left + float64(c)*(size+gap) + size/2
		tw := svg.TextWidth(cl, fontSize)
		if x-tw/2 < lastEnd+6 {
			continue
		}
		d.Text(x, ly, cl, fontSize, svg.Middle, labelColor, 400)
		lastEnd = x + tw/2
	}
	drawScale(d, left, ly+10, color, "0", o.fmt(hi))
	return d.Image(heatAlt(title, rows, cols, cell, o))
}

// Calendar draws a year-style activity grid: one square per day, a column
// per week, Monday at the top. start is the date of values[0]; at most the
// last 371 days (53 weeks) are drawn.
func Calendar(title string, start time.Time, values []float64, o Options) string {
	title = oneLine(title)
	if len(values) > 371 {
		start = start.AddDate(0, 0, len(values)-371)
		values = values[len(values)-371:]
	}
	w, _ := o.size(720, 0)
	if len(values) == 0 {
		return empty(title, w, 160)
	}
	// Monday-based weekday of the first day: 0 is Monday.
	first := (int(start.Weekday()) + 6) % 7
	weeks := (first + len(values) + 6) / 7
	left := 34.0
	top := 18.0
	if title != "" {
		top += 28
	}
	gap := 3.0
	size := clamp(math.Floor((w-left)/float64(weeks)-gap), 6, 22)
	h := top + 7*(size+gap) + 32
	color := o.color(0)
	hi, total, active := 0.0, 0.0, 0
	for _, v := range values {
		v = clean(v)
		hi = maxF(hi, v)
		total += v
		if v > 0 {
			active++
		}
	}

	d := svg.New(w, h)
	if title != "" {
		d.Title(title)
		d.Text(0, 16, svg.Truncate(title, titleSize, w), titleSize, svg.Start, labelColor, 600)
	}
	for i, name := range []string{"Mon", "", "Wed", "", "Fri", "", ""} {
		if name != "" {
			d.Text(0, top+float64(i)*(size+gap)+size/2+4, name, 11, svg.Start, labelColor, 400)
		}
	}
	lastMonth := -1
	lastX := -1e9
	for i, v := range values {
		slot := first + i
		wk, wd := slot/7, slot%7
		x := left + float64(wk)*(size+gap)
		y := top + float64(wd)*(size+gap)
		day := start.AddDate(0, 0, i)
		// Label a month at the first week column that starts in it.
		if m := int(day.Month()); (wd == 0 || i == 0) && m != lastMonth {
			if x-lastX > 28 {
				d.Text(x, top-6, day.Format("Jan"), 11, svg.Start, labelColor, 400)
				lastX = x
			}
			lastMonth = m
		}
		v = clean(v)
		if v <= 0 || hi <= 0 {
			d.Rect(x, y, size, size, 2, svg.Grid, "fill-opacity", "0.15")
			continue
		}
		d.Rect(x, y, size, size, 2, color, "fill-opacity", svg.N(shade(v/hi)))
	}
	sy := top + 7*(size+gap) + 8
	d.Text(left, sy+11, o.fmt(total)+" in "+count(len(values))+" days, active on "+count(active), 11, svg.Start, labelColor, 400)
	drawScale(d, w-120, sy, color, "Less", "More")

	alt := o.fmt(total) + " over " + count(len(values)) + " days from " + start.Format("Jan 2, 2006") + ", active on " + count(active) + " days, busiest day " + o.fmt(hi)
	if title != "" {
		alt = title + ": " + alt
	}
	return d.Image(alt)
}

// Gauge draws a half ring filled to value/max, with the value in the
// middle: quorum reached, capacity used, a health score. Below warn (a
// ratio from 0 to 1, 0 to turn it off) the ring is orange.
func Gauge(title string, value, max, warn float64, o Options) string {
	title = oneLine(title)
	w, h := o.size(240, 150)
	value, max = clean(value), clean(max)
	ratio := 0.0
	if max > 0 {
		ratio = clamp(value/max, 0, 1)
	}
	d := svg.New(w, h)
	top := 0.0
	if title != "" {
		d.Title(title)
		d.Text(w/2, 16, svg.Truncate(title, titleSize, w), titleSize, svg.Middle, labelColor, 600)
		top = 26
	}
	r := math.Min(w/2-8, h-top-24)
	if r < 20 {
		r = 20
	}
	thick := clamp(r/5, 6, 24)
	cx, cy := w/2, top+r+4
	color := o.color(0)
	if warn > 0 && ratio < warn {
		color = svg.Orange
	}
	d.Path(arc(cx, cy, r-thick/2, math.Pi, 2*math.Pi), "none", "stroke", svg.Grid, "stroke-opacity", "0.25", "stroke-width", svg.N(thick), "stroke-linecap", "round")
	if ratio > 0 {
		d.Path(arc(cx, cy, r-thick/2, math.Pi, math.Pi+math.Pi*ratio), "none", "stroke", color, "stroke-width", svg.N(thick), "stroke-linecap", "round")
	}
	pct := formatValue(ratio, Percent, "", "")
	d.Text(cx, cy-4, pct, clamp(r/2.6, 14, 40), svg.Middle, labelColor, 700)
	d.Text(cx, cy+16, o.fmt(value)+" of "+o.fmt(max), 11, svg.Middle, labelColor, 400)
	alt := pct + ", " + o.fmt(value) + " of " + o.fmt(max)
	if title != "" {
		alt = title + ": " + alt
	}
	return d.Image(alt)
}

// shade maps a 0..1 ratio to a fill opacity in four steps, so cells read
// as levels rather than a smear, and the lightest level stays visible.
func shade(ratio float64) float64 {
	switch {
	case ratio > 0.75:
		return 1
	case ratio > 0.5:
		return 0.75
	case ratio > 0.25:
		return 0.5
	}
	return 0.3
}

// drawScale draws a "low [] [] [] [] high" key at x, y.
func drawScale(d *svg.Doc, x, y float64, color, low, high string) {
	d.Text(x, y+10, low, 11, svg.Start, labelColor, 400)
	x += svg.TextWidth(low, 11) + 6
	for _, op := range []float64{0.3, 0.5, 0.75, 1} {
		d.Rect(x, y, 11, 11, 2, color, "fill-opacity", svg.N(op))
		x += 14
	}
	d.Text(x+2, y+10, high, 11, svg.Start, labelColor, 400)
}

func heatAlt(title string, rows, cols []string, cell func(r, c int) float64, o Options) string {
	best, br, bc := 0.0, -1, -1
	total := 0.0
	for r := range rows {
		for c := range cols {
			v := cell(r, c)
			total += v
			if v > best {
				best, br, bc = v, r, c
			}
		}
	}
	parts := []string{count(len(rows)) + " rows by " + count(len(cols)) + " columns, total " + o.fmt(total)}
	if br >= 0 {
		parts = append(parts, "highest "+o.fmt(best)+" at "+rows[br]+", "+cols[bc])
	}
	s := strings.Join(parts, "; ")
	if title != "" {
		s = title + ": " + s
	}
	return s
}

// count writes n with thousands separators.
func count(n int) string {
	return formatValue(float64(n), Integer, "", "")
}
