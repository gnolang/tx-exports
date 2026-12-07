package driplock

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/svg/v0"
	schedule "gno.land/p/g1c4p2qq2l7ndqrn7weez9z53x99mtv5rcxhm7s8/driplock/schedule/v2"
)

// Charts the realm draws for its own pages. They are SVG images built from the
// stream's state, so the picture is served by the chain like the numbers beside
// it. Every label is a number or a date; no user-supplied text is drawn.

const (
	chartW, chartH                 = 640, 230
	chartL, chartR, chartT, chartB = 56, 16, 18, 40

	maxCurveSteps = 120 // a stepped curve is drawn step by step up to this many steps
	curveSamples  = 64  // beyond that, it is sampled
	cancelLabelW  = 112 // width reserved for the "sender can cancel" label
)

// A fixed light card reads well on both gnoweb themes.
const (
	cCard  = "#f6f9fa"
	cGrid  = "#d4dde0"
	cInk   = "#0f1d24"
	cSoft  = "#4b5f66"
	cCurve = "#1186a0"
	cFill  = "#38c2d6"
	cAmber = "#f0a43a"
	cRed   = "#b3412f"
	cGreen = "#2d8a5a"
)

func chartCanvas(w, h int) *svg.Canvas {
	c := svg.NewCanvas(w, h).WithViewBox(0, 0, w, h)
	c.AddStyle("text", "font:12px -apple-system,Segoe UI,Helvetica,Arial,sans-serif")
	c.Append(svg.NewRectangle(0, 0, w, h, cCard))
	return c
}

func label(x, y int, text, fill, anchor string) *svg.Text {
	t := svg.NewText(x, y, text, fill)
	t.Attr.Style = "text-anchor:" + anchor
	return t
}

func line(x1, y1, x2, y2 int, stroke, dash string) *svg.Polyline {
	p := svg.NewPolyline(strconv.Itoa(x1)+","+strconv.Itoa(y1)+" "+strconv.Itoa(x2)+","+strconv.Itoa(y2), "none")
	p.Attr.Stroke = stroke
	p.Attr.StrokeWidth = "1"
	if dash != "" {
		p.Attr.Style = "stroke-dasharray:" + dash
	}
	return p
}

func dateOf(ts int64) string { return time.Unix(ts, 0).UTC().Format("2006-01-02") }

// ---- the unlock curve of one stream ----

func scaleX(t, start, end int64) int {
	if t < start {
		t = start
	}
	if t > end {
		t = end
	}
	return chartL + int((t-start)*int64(chartW-chartL-chartR)/(end-start))
}

func scaleY(v, total int64) int {
	ph := int64(chartH - chartT - chartB)
	return chartT + int(ph) - int(bps(v, total)*ph/10000)
}

// curveTimes lists the instants where the drawn curve bends or jumps. Between
// two of them it is a straight line, so the polyline is exact: a continuous
// stream needs only its corners, a stepped one gets both sides of every step.
func curveTimes(sc schedule.Schedule, extra ...int64) []int64 {
	start, cliff, end, period := sc.Start(), sc.Cliff(), sc.End(), sc.Period()
	ts := []int64{start, end}
	if cliff > start {
		ts = append(ts, cliff-1, cliff)
	}
	if sc.Shape() == schedule.Tranches {
		for _, o := range sc.TrancheOffsets() {
			ts = append(ts, start+o-1, start+o)
		}
		return withExtra(ts, start, end, extra)
	}
	curved := sc.Shape() == schedule.EaseIn || sc.Shape() == schedule.EaseOut
	if curved && period == 0 {
		// A smooth curve is drawn as short straight pieces.
		for i := int64(1); i < curveSamples; i++ {
			ts = append(ts, cliff+(end-cliff)*i/curveSamples)
		}
	}
	if period > 0 {
		if (end-start)/period <= maxCurveSteps {
			for t := start + period; t < end; t += period {
				if t > cliff { // steps before the cliff fold into the cliff's jump
					ts = append(ts, t-1, t)
				}
			}
		} else {
			for i := int64(1); i < curveSamples; i++ {
				ts = append(ts, cliff+(end-cliff)*i/curveSamples)
			}
		}
	}
	return withExtra(ts, start, end, extra)
}

// withExtra adds both sides of the extra instants, then sorts and clamps.
func withExtra(ts []int64, start, end int64, extra []int64) []int64 {
	for _, t := range extra {
		if t > start && t < end {
			ts = append(ts, t, t-1)
		}
	}
	return sortedUnique(ts, start, end)
}

// sortedUnique sorts by insertion (the lists are short and nearly sorted),
// clamps to [lo, hi] and drops repeats.
func sortedUnique(ts []int64, lo, hi int64) []int64 {
	for i, t := range ts {
		if t < lo {
			ts[i] = lo
		}
		if t > hi {
			ts[i] = hi
		}
	}
	for i := 1; i < len(ts); i++ {
		for j := i; j > 0 && ts[j] < ts[j-1]; j-- {
			ts[j], ts[j-1] = ts[j-1], ts[j]
		}
	}
	var out []int64
	for _, t := range ts {
		if len(out) == 0 || t != out[len(out)-1] {
			out = append(out, t)
		}
	}
	return out
}

func curvePoints(ts []int64, f func(int64) int64, total, start, end int64) string {
	var b strings.Builder
	for i, t := range ts {
		if i > 0 {
			b.WriteString(" ")
		}
		b.WriteString(strconv.Itoa(scaleX(t, start, end)) + "," + strconv.Itoa(scaleY(f(t), total)))
	}
	return b.String()
}

// vestingChart draws a stream's schedule with its cliff, its cancel window, the
// cancel point if it was canceled, and where time stands now.
func vestingChart(s *stream, now int64) *svg.Canvas {
	sc := s.sched
	start, cliff, end, total := sc.Start(), sc.Cliff(), sc.End(), sc.Total()
	base := chartH - chartB
	c := chartCanvas(chartW, chartH)

	// The window in which the sender may still cancel. cancelLabelEnd is where
	// its label stops, so the "now" label can step out of its way.
	cancelLabelEnd := 0
	if s.cancelUntil != 0 {
		x2 := scaleX(s.cancelUntil, start, end)
		r := svg.NewRectangle(chartL, chartT, x2-chartL, base-chartT, cAmber)
		r.Attr.Opacity = "0.16"
		c.Append(r)
		if x2-chartL > 96 {
			c.Append(label(chartL+6, chartT+14, "sender can cancel", "#8a5a10", "start"))
			cancelLabelEnd = chartL + 6 + cancelLabelW
		}
	}

	// Grid and axes.
	for _, pct := range []int{0, 50, 100} {
		y := base - (base-chartT)*pct/100
		c.Append(line(chartL, y, chartW-chartR, y, cGrid, ""))
		c.Append(label(chartL-8, y+4, strconv.Itoa(pct)+"%", cSoft, "end"))
	}
	c.Append(label(chartL, chartH-chartB+18, dateOf(start), cSoft, "start"))
	c.Append(label(chartW-chartR, chartH-chartB+18, dateOf(end), cSoft, "end"))

	// The schedule, and the part that actually happened.
	var extra []int64
	if s.canceled {
		extra = append(extra, s.canceledAt)
	}
	ts := curveTimes(sc, extra...)
	if s.canceled {
		d := svg.NewPolyline(curvePoints(ts, sc.VestedAt, total, start, end), "none")
		d.Attr.Stroke = cSoft
		d.Attr.StrokeWidth = "1.5"
		d.Attr.Style = "stroke-dasharray:4 4"
		c.Append(d)
	}
	if now > start {
		var seen []int64
		for _, t := range ts {
			if t < now {
				seen = append(seen, t)
			}
		}
		seen = append(seen, minInt64(now, end))
		area := curvePoints(seen, s.vestedAt, total, start, end)
		x0, x1 := scaleX(seen[0], start, end), scaleX(seen[len(seen)-1], start, end)
		fill := svg.NewPolygon(area+" "+strconv.Itoa(x1)+","+strconv.Itoa(base)+" "+strconv.Itoa(x0)+","+strconv.Itoa(base), cFill)
		fill.Attr.Opacity = "0.28"
		c.Append(fill)
	}
	curve := svg.NewPolyline(curvePoints(ts, s.vestedAt, total, start, end), "none")
	curve.Attr.Stroke = cCurve
	curve.Attr.StrokeWidth = "2.5"
	c.Append(curve)

	// Markers.
	if cliff > start {
		x := scaleX(cliff, start, end)
		c.Append(line(x, chartT, x, base, cSoft, "3 3"))
		c.Append(label(x+4, chartT+30, "cliff "+dateOf(cliff), cSoft, "start"))
	}
	if s.canceled {
		x := scaleX(s.canceledAt, start, end)
		c.Append(line(x, chartT, x, base, cRed, ""))
		c.Append(label(x+4, chartT+14, "canceled", cRed, "start"))
	}
	if now > start && now < end && !s.canceled {
		x := scaleX(now, start, end)
		c.Append(line(x, chartT, x, base, cInk, ""))
		row := chartT + 14
		if x+4 < cancelLabelEnd { // would sit on "sender can cancel"
			row = chartT + 46 // below the cliff label's row too
		}
		c.Append(label(x+4, row, "now", cInk, "start"))
	}
	if now > start {
		t := minInt64(now, end)
		c.Append(svg.NewCircle(scaleX(t, start, end), scaleY(s.vestedAt(t), total), 4, cInk))
	}
	if s.withdrawn > 0 {
		y := scaleY(s.withdrawn, total)
		w := line(chartL, y, chartW-chartR, y, cGreen, "6 3")
		w.Attr.StrokeWidth = "1.5"
		c.Append(w)
		c.Append(label(chartW-chartR-4, y-5, "withdrawn", cGreen, "end"))
	}
	return c
}

func minInt64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}

// ---- the unlock calendar of one asset ----

// calendarChart draws the twelve 30-day windows as bars. peak is the text for
// the tallest one (for example "4.75 GNOT").
func calendarChart(buckets []int64, peak func(int64) string) *svg.Canvas {
	const w, h, l, r, top, bottom = 640, 200, 16, 16, 34, 34
	c := chartCanvas(w, h)
	n := len(buckets)
	var maxV int64
	for _, v := range buckets {
		if v > maxV {
			maxV = v
		}
	}
	base := h - bottom
	c.Append(line(l, base, w-r, base, cGrid, ""))
	if maxV == 0 {
		c.Append(label(l, 22, "Nothing unlocks in the next 12 months.", cSoft, "start"))
		return c
	}
	c.Append(label(l, 22, "Tallest window: "+peak(maxV)+" in 30 days", cInk, "start"))
	pitch := (w - l - r) / n
	for i, v := range buckets {
		x := l + i*pitch + (pitch-36)/2
		bh := int(bps(v, maxV) * int64(base-top) / 10000)
		if v > 0 && bh < 2 {
			bh = 2
		}
		fill := cFill
		if v == maxV {
			fill = cCurve
		}
		c.Append(svg.NewRectangle(x, base-bh, 36, bh, fill))
		c.Append(label(x+18, base+16, strconv.Itoa(i+1), cSoft, "middle"))
	}
	c.Append(label(w-r, h-6, "months from now", cSoft, "end"))
	return c
}
