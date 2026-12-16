package chart

import (
	"strings"

	"gno.land/p/nym-bobkit001/svg/v0"
)

// State is the health of one interval in a Tracker.
type State int

const (
	Unknown State = iota // no data for the interval
	OK
	Degraded
	Down
)

// Tick is one interval of a Tracker: a label ("Dec 9", "epoch 412") and
// its state.
type Tick struct {
	Label string
	State State
}

// Tracker draws a row of intervals colored by health, like an uptime
// strip: validators signing, an oracle updating, a scheduled job running.
// Oldest first; at most the last 90 are drawn. Counts are written under
// the strip, so the colors are never the only signal.
func Tracker(title string, ticks []Tick, o Options) string {
	title = oneLine(title)
	w, _ := o.size(480, 0)
	if len(ticks) > 90 {
		ticks = ticks[len(ticks)-90:]
	}
	if len(ticks) == 0 {
		return empty(title, w, 120)
	}
	top := 0.0
	if title != "" {
		top = 28
	}
	// Gaps shrink when intervals are many and the chart is narrow, so blocks
	// always keep at least three quarters of their share of the width.
	gap := 2.0
	if g := w / float64(len(ticks)) / 4; g < gap {
		gap = g
	}
	bw := (w - gap*float64(len(ticks)-1)) / float64(len(ticks))
	if bw > 24 {
		bw = 24
	}
	const bh = 30.0
	h := top + bh + 40
	d := svg.New(w, h)
	if title != "" {
		d.Title(title)
		d.Text(0, 16, svg.Truncate(title, titleSize, w), titleSize, svg.Start, labelColor, 600)
	}
	counts := make([]int, 4)
	for i, t := range ticks {
		s := t.State
		if s < Unknown || s > Down {
			s = Unknown
		}
		counts[s]++
		x := float64(i) * (bw + gap)
		if s == Unknown {
			d.Rect(x, top, bw, bh, 2, svg.Grid, "fill-opacity", "0.25")
		} else {
			d.Rect(x, top, bw, bh, 2, stateColor(s))
		}
	}
	first, last := oneLine(ticks[0].Label), oneLine(ticks[len(ticks)-1].Label)
	ly := top + bh + 14
	d.Text(0, ly, first, fontSize, svg.Start, labelColor, 400)
	d.Text(float64(len(ticks))*(bw+gap)-gap, ly, last, fontSize, svg.End, labelColor, 400)

	known := len(ticks) - counts[Unknown]
	up := "no data"
	if known > 0 {
		up = formatValue(float64(counts[OK])/float64(known), Percent, "", "") + " up"
	}
	parts := []string{up}
	x := 0.0
	ky := ly + 18
	d.Text(x, ky, up, fontSize, svg.Start, labelColor, 700)
	x += svg.TextWidth(up, fontSize) + 14
	for _, s := range []State{OK, Degraded, Down, Unknown} {
		if counts[s] == 0 {
			continue
		}
		t := count(counts[s]) + " " + stateName(s)
		parts = append(parts, t)
		if s == Unknown {
			d.Rect(x, ky-9, 10, 10, 2, svg.Grid, "fill-opacity", "0.4")
		} else {
			d.Rect(x, ky-9, 10, 10, 2, stateColor(s))
		}
		d.Text(x+14, ky, t, fontSize, svg.Start, labelColor, 400)
		x += 14 + svg.TextWidth(t, fontSize) + 14
	}
	alt := count(len(ticks)) + " intervals from " + first + " to " + last + ": " + strings.Join(parts, ", ")
	if run, at := longestRun(ticks, Down); run > 0 {
		alt += "; longest outage " + count(run) + " from " + oneLine(ticks[at].Label)
	}
	if title != "" {
		alt = title + ": " + alt
	}
	return d.Image(alt)
}

func stateColor(s State) string {
	switch s {
	case OK:
		return svg.Green
	case Degraded:
		return svg.Orange
	case Down:
		return svg.Red
	}
	return svg.Grid
}

func stateName(s State) string {
	switch s {
	case OK:
		return "up"
	case Degraded:
		return "degraded"
	case Down:
		return "down"
	}
	return "no data"
}

func longestRun(ticks []Tick, s State) (int, int) {
	best, at, run := 0, 0, 0
	for i, t := range ticks {
		if t.State == s {
			run++
			if run > best {
				best, at = run, i-run+1
			}
		} else {
			run = 0
		}
	}
	return best, at
}

// Segments draws one whole split into parts as a single bar, with each
// part's value and share in a legend: a treasury by category, a vote by
// choice, a supply by holder. It suits a single whole better than a donut
// when space is short. Up to eight parts; beyond that the smallest merge
// into "Other".
func Segments(title string, points []Point, o Options) string {
	title = oneLine(title)
	w, _ := o.size(480, 0)
	var ps []Point
	total := 0.0
	for _, p := range points {
		if v := clean(p.Value); v > 0 {
			ps = append(ps, Point{Label: oneLine(p.Label), Value: v})
			total += v
		}
	}
	if len(ps) == 0 {
		return empty(title, w, 110)
	}
	if len(ps) > 8 {
		// Largest first (insertion sort; sort.Slice is not in gno), so the
		// smallest parts are the ones merged.
		for i := 1; i < len(ps); i++ {
			for j := i; j > 0 && ps[j].Value > ps[j-1].Value; j-- {
				ps[j], ps[j-1] = ps[j-1], ps[j]
			}
		}
		kept := ps[:7]
		rest := 0.0
		for _, p := range ps[7:] {
			rest += p.Value
		}
		ps = append(kept[:7:7], Point{Label: "Other", Value: rest})
	}
	top := 0.0
	if title != "" {
		top = 28
	}
	const bh = 16.0
	// Legend rows, wrapped to the width.
	var items []legendItem
	lx, ly := 0.0, top+bh+22
	for _, p := range ps {
		t := p.Label + " " + o.fmt(p.Value) + " (" + formatValue(p.Value/total, Percent, "", "") + ")"
		iw := 14 + svg.TextWidth(t, fontSize) + 16
		if lx > 0 && lx+iw > w {
			lx, ly = 0, ly+18
		}
		items = append(items, legendItem{lx, ly, t})
		lx += iw
	}
	h := ly + 8
	d := svg.New(w, h)
	if title != "" {
		d.Title(title)
		d.Text(0, 16, svg.Truncate(title, titleSize, w), titleSize, svg.Start, labelColor, 600)
	}
	x := 0.0
	var alts []string
	for i, p := range ps {
		sw := w * p.Value / total
		d.Rect(x, top, sw, bh, 0, o.color(i))
		x += sw
		it := items[i]
		d.Rect(it.x, it.y-9, 10, 10, 2, o.color(i))
		d.Text(it.x+14, it.y, it.text, fontSize, svg.Start, labelColor, 400)
		alts = append(alts, it.text)
	}
	alt := "Total " + o.fmt(total) + ": " + strings.Join(alts, ", ")
	if title != "" {
		alt = title + ". " + alt
	}
	return d.Image(alt)
}

// Bullet draws a value against a target on a scale from 0 to max: votes
// toward quorum, months of runway against a goal, capacity against a
// limit. The bar is the value, the tick is the target, and the text says
// whether the target is reached. A max of 0 uses the larger of value and
// target, plus room.
func Bullet(title string, value, target, max float64, o Options) string {
	title = oneLine(title)
	w, _ := o.size(480, 0)
	value, target, max = clean(value), clean(target), clean(max)
	if max <= 0 {
		max = maxF(value, target) * 1.15
	}
	if max <= 0 {
		max = 1
	}
	top := 0.0
	if title != "" {
		top = 28
	}
	const bh = 14.0
	d := svg.New(w, top+bh+30)
	if title != "" {
		d.Title(title)
		d.Text(0, 16, svg.Truncate(title, titleSize, w), titleSize, svg.Start, labelColor, 600)
	}
	d.Rect(0, top, w, bh, 3, svg.Grid, "fill-opacity", "0.2")
	if v := clamp(value/max, 0, 1) * w; v > 0 {
		d.Rect(0, top+3, v, bh-6, 2, o.color(0))
	}
	status := o.fmt(value)
	if target > 0 {
		tx := clamp(target/max, 0, 1) * w
		if tx > w-1.5 {
			tx = w - 1.5
		}
		d.Rect(tx-1.5, top-4, 3, bh+8, 1, svg.Ink)
		if value >= target {
			status += " of " + o.fmt(target) + ", target reached"
		} else {
			status += " of " + o.fmt(target) + ", " + o.fmt(target-value) + " to go"
		}
	}
	d.Text(0, top+bh+18, status, fontSize, svg.Start, labelColor, 600)
	d.Text(w, top+bh+18, "max "+o.fmt(max), fontSize, svg.End, labelColor, 400)
	alt := status
	if title != "" {
		alt = title + ": " + alt
	}
	return d.Image(alt)
}

// legendItem is one entry of the status bar legend and where it goes.
type legendItem struct {
	x, y float64
	text string
}
