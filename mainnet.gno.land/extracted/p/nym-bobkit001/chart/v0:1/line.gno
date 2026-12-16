package chart

import (
	"strings"

	"gno.land/p/nym-bobkit001/svg/v0"
)

// Line draws one or more series as lines over shared labels (dates,
// blocks, rounds). Set o.Area to fill under the lines.
func Line(title string, labels []string, series []Series, o Options) string {
	title = oneLine(title)
	w, h := o.size(480, 240)
	series = nonEmpty(series)
	if len(labels) == 0 || len(series) == 0 {
		return empty(title, w, h)
	}
	if len(series) > maxSeries {
		series = series[:maxSeries]
	}
	o.Colors = seriesColors(series, o.Colors)
	vals := make([][]float64, len(series))
	for i, s := range series {
		vals[i] = padTo(s.Values, len(labels))
	}
	total := len(labels)
	labels, vals = downsample(cleanLabels(labels), vals, o.limit(240, 1000), o.Sum)
	n := len(labels)
	lo, hi := vals[0][0], vals[0][0]
	for _, vs := range vals {
		for _, v := range vs {
			lo = minF(lo, v)
			hi = maxF(hi, v)
		}
	}
	// Areas and single-sign data read best from zero.
	if lo > 0 && (o.Area || lo < hi*0.5) {
		lo = 0
	}
	p := newPlot(title, w, h, lo, hi, o, seriesNames(series))
	step := 0.0
	if n > 1 {
		step = (p.right - p.left - 8) / float64(n-1)
	}
	xs := make([]float64, n)
	for i := range xs {
		if n == 1 {
			xs[i] = (p.left + p.right) / 2
		} else {
			xs[i] = p.left + 4 + step*float64(i)
		}
	}
	base := p.y(maxF(p.min, minF(0, p.max)))
	for s, vs := range vals {
		ys := make([]float64, n)
		for i, v := range vs {
			ys[i] = p.y(v)
		}
		color := o.color(s)
		if o.Area {
			var path strings.Builder
			path.WriteString("M" + svg.N(xs[0]) + "," + svg.N(base))
			for i := range xs {
				path.WriteString("L" + svg.N(xs[i]) + "," + svg.N(ys[i]))
			}
			path.WriteString("L" + svg.N(xs[n-1]) + "," + svg.N(base) + "Z")
			op := "0.22"
			if len(vals) > 1 {
				op = "0.14"
			}
			p.d.Path(path.String(), color, "fill-opacity", op)
		}
		if n == 1 {
			p.d.Circle(xs[0], ys[0], 3.5, color)
		} else {
			p.d.Polyline(xs, ys, color, 2.25)
		}
		// Mark the last point, the one people look for.
		p.d.Circle(xs[n-1], ys[n-1], 3.5, color)
	}
	slot := (p.right - p.left) / float64(n)
	if n > 1 {
		slot = step
	}
	xLabels(p, labels, xs, slot)
	return p.d.Image(lineAlt(title, labels, vals, series, o) + bucketNote(total, len(labels), o))
}

// Sparkline is a small line with no axes or labels, for a table cell or a
// stat card: it shows the shape of a trend. width and height default to
// 120×28.
func Sparkline(values []float64, width, height float64) string {
	if width <= 0 {
		width = 120
	}
	if height <= 0 {
		height = 28
	}
	width = clamp(width, 40, 600)
	height = clamp(height, 12, 200)
	d := svg.New(width, height)
	if len(values) == 0 {
		d.Line(2, height/2, width-2, height/2, svg.Grid, 1.5, "stroke-opacity", "0.5", "stroke-dasharray", "3 3")
		return d.Image("No data yet")
	}
	labels := make([]string, len(values))
	_, vs := downsample(labels, [][]float64{padTo(values, len(values))}, 120, false)
	v := vs[0]
	lo, hi := v[0], v[0]
	for _, x := range v {
		lo = minF(lo, x)
		hi = maxF(hi, x)
	}
	pad := 3.0
	n := len(v)
	xs := make([]float64, n)
	ys := make([]float64, n)
	for i := range v {
		if n == 1 {
			xs[i] = width / 2
		} else {
			xs[i] = pad + (width-2*pad)*float64(i)/float64(n-1)
		}
		if hi == lo {
			ys[i] = height / 2
		} else {
			ys[i] = height - pad - (v[i]-lo)/(hi-lo)*(height-2*pad)
		}
	}
	color := svg.Teal
	if n > 1 && v[n-1] < v[0] {
		color = svg.Red
	}
	if n > 1 {
		var path strings.Builder
		path.WriteString("M" + svg.N(xs[0]) + "," + svg.N(height))
		for i := range xs {
			path.WriteString("L" + svg.N(xs[i]) + "," + svg.N(ys[i]))
		}
		path.WriteString("L" + svg.N(xs[n-1]) + "," + svg.N(height) + "Z")
		d.Path(path.String(), color, "fill-opacity", "0.15")
		d.Polyline(xs, ys, color, 1.75)
	}
	d.Circle(xs[n-1], ys[n-1], 2.5, color)
	trend := "flat"
	if n > 1 && v[n-1] > v[0] {
		trend = "up"
	} else if n > 1 && v[n-1] < v[0] {
		trend = "down"
	}
	return d.Image("Trend " + trend + ", from " + compact(v[0]) + " to " + compact(v[n-1]))
}

func lineAlt(title string, labels []string, vals [][]float64, series []Series, o Options) string {
	var b strings.Builder
	if title != "" {
		b.WriteString(title + ". ")
	}
	b.WriteString("Line chart")
	n := len(labels)
	if n > 0 {
		b.WriteString(" from " + labels[0] + " to " + labels[n-1])
	}
	names := seriesNames(series)
	for s, vs := range vals {
		lo, hi := vs[0], vs[0]
		loI, hiI := 0, 0
		for i, v := range vs {
			if v < lo {
				lo, loI = v, i
			}
			if v > hi {
				hi, hiI = v, i
			}
		}
		b.WriteString(". ")
		if len(vals) > 1 {
			b.WriteString(names[s] + ": ")
		}
		b.WriteString("starts at " + o.fmt(vs[0]) + ", ends at " + o.fmt(vs[n-1]))
		b.WriteString(", high " + o.fmt(hi) + " (" + labels[hiI] + "), low " + o.fmt(lo) + " (" + labels[loI] + ")")
	}
	return b.String()
}

// seriesColors builds the color list from each series' own Color, falling
// back to the options' colors and then the palette.
func seriesColors(series []Series, fallback []string) []string {
	out := make([]string, len(series))
	for i, s := range series {
		switch {
		case validColor(s.Color):
			out[i] = s.Color
		case i < len(fallback) && validColor(fallback[i]):
			out[i] = fallback[i]
		default:
			out[i] = svg.Color(i)
		}
	}
	return out
}
