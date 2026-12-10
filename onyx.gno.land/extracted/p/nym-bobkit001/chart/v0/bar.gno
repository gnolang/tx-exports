package chart

import (
	"strings"

	"gno.land/p/nym-bobkit001/svg/v0"
)

// Bar draws a vertical bar chart of labeled values.
func Bar(title string, points []Point, o Options) string {
	labels := make([]string, len(points))
	vals := make([]float64, len(points))
	for i, p := range points {
		labels[i] = oneLine(p.Label)
		vals[i] = clean(p.Value)
	}
	return Bars(title, labels, []Series{{Values: vals}}, o)
}

// Bars draws a bar chart of several series over the same labels, grouped
// side by side, or stacked when o.Stacked is set.
func Bars(title string, labels []string, series []Series, o Options) string {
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
	labels, vals = downsample(cleanLabels(labels), vals, o.limit(60, 200), o.Sum)
	n := len(labels)

	// Value range: per bar for grouped, per stack for stacked.
	lo, hi := 0.0, 0.0
	for i := 0; i < n; i++ {
		pos, neg := 0.0, 0.0
		for s := range vals {
			v := vals[s][i]
			if o.Stacked {
				if v >= 0 {
					pos += v
				} else {
					neg += v
				}
			} else {
				hi = maxF(hi, v)
				lo = minF(lo, v)
			}
		}
		if o.Stacked {
			hi = maxF(hi, pos)
			lo = minF(lo, neg)
		}
	}
	p := newPlot(title, w, h, lo, hi, o, seriesNames(series))
	slot := (p.right - p.left) / float64(n)
	groupW := slot * 0.72
	if groupW > 56*float64(len(vals)) && !o.Stacked {
		groupW = 56 * float64(len(vals))
	}
	if o.Stacked && groupW > 64 {
		groupW = 64
	}
	barW := groupW
	if !o.Stacked {
		barW = groupW / float64(len(vals))
	}
	zero := p.y(0)
	centers := make([]float64, n)
	for i := 0; i < n; i++ {
		cx := p.left + slot*(float64(i)+0.5)
		centers[i] = cx
		x0 := cx - groupW/2
		posTop, negBottom := zero, zero
		for s := range vals {
			v := vals[s][i]
			var x, y, bh float64
			if o.Stacked {
				x = x0
				if v >= 0 {
					y = p.y(p.valueAt(posTop) + v)
					bh = posTop - y
					posTop = y
				} else {
					y = negBottom
					bh = p.y(p.valueAt(negBottom)+v) - negBottom
					negBottom += bh
				}
			} else {
				x = x0 + barW*float64(s)
				if v >= 0 {
					y = p.y(v)
					bh = zero - y
				} else {
					y = zero
					bh = p.y(v) - zero
				}
			}
			inset := 0.0
			if !o.Stacked && len(vals) > 1 && barW > 6 {
				inset = 1
			}
			rx := minF(3, (barW-2*inset)/4)
			p.d.Rect(x+inset, y, barW-2*inset, bh, rx, o.color(s))
			if o.ShowValues && !o.Stacked && v != 0 {
				label := o.fmt(v)
				if svg.TextWidth(label, 11) <= barW+8 {
					ly := y - 4
					if v < 0 {
						ly = y + bh + 12
					}
					p.d.Text(x+barW/2, ly, label, 11, svg.Middle, labelColor, 600)
				}
			}
		}
		if o.ShowValues && o.Stacked {
			total := 0.0
			for s := range vals {
				total += vals[s][i]
			}
			label := o.fmt(total)
			if svg.TextWidth(label, 11) <= slot {
				p.d.Text(cx, posTop-4, label, 11, svg.Middle, labelColor, 600)
			}
		}
	}
	xLabels(p, labels, centers, slot)
	return p.d.Image(barsAlt(title, labels, vals, series, o) + bucketNote(total, len(labels), o))
}

// valueAt inverts y: the value drawn at a y position.
func (p *plot) valueAt(y float64) float64 {
	if p.base == p.top {
		return p.min
	}
	return p.min + (p.base-y)/(p.base-p.top)*(p.max-p.min)
}

// HBar draws a horizontal bar chart, sorted as given, with labels on the
// left and values at the end of each bar: good for rankings and long
// labels. The height grows with the number of bars unless o.Height is set.
func HBar(title string, points []Point, o Options) string {
	title = oneLine(title)
	max := o.MaxPoints
	if max <= 0 || max > 40 {
		max = 40
	}
	if len(points) > max {
		points = points[:max]
	}
	rowH := 26.0
	top := 8.0
	if title != "" {
		top = 32
	}
	dh := top + rowH*float64(len(points)) + 4
	if o.Height <= 0 {
		o.Height = dh
	}
	w, h := o.size(480, dh)
	if len(points) == 0 {
		return empty(title, w, maxF(h, 120))
	}
	d := svg.New(w, h)
	if title != "" {
		d.Title(title)
		d.Text(0, 16, svg.Truncate(title, titleSize, w), titleSize, svg.Start, labelColor, 600)
	}
	labelW := 0.0
	hi := 0.0
	valW := 0.0
	for _, p := range points {
		labelW = maxF(labelW, svg.TextWidth(oneLine(p.Label), fontSize))
		hi = maxF(hi, clean(p.Value))
		valW = maxF(valW, svg.TextWidth(o.fmt(clean(p.Value)), fontSize))
	}
	labelW = minF(labelW, w*0.35)
	x0 := labelW + 10
	avail := w - x0 - valW - 8
	if avail < 20 {
		avail = 20
	}
	rowH = (h - top - 4) / float64(len(points))
	barH := minF(rowH*0.62, 18)
	var alt []string
	for i, p := range points {
		v := clean(p.Value)
		if v < 0 {
			v = 0
		}
		cy := top + rowH*(float64(i)+0.5)
		label := oneLine(p.Label)
		d.Text(labelW, cy+4, svg.Truncate(label, fontSize, labelW), fontSize, svg.End, labelColor, 400)
		bw := 0.0
		if hi > 0 {
			bw = avail * v / hi
		}
		d.Rect(x0, cy-barH/2, avail, barH, 3, svg.Grid, "fill-opacity", "0.12")
		if bw > 0 {
			d.Rect(x0, cy-barH/2, maxF(bw, 3), barH, 3, o.color(0))
		}
		d.Text(x0+maxF(bw, 3)+6, cy+4, o.fmt(v), fontSize, svg.Start, labelColor, 600)
		if i < 12 {
			alt = append(alt, label+" "+o.fmt(v))
		}
	}
	a := "Bar chart: " + strings.Join(alt, ", ")
	if len(points) > 12 {
		a += ", and " + groupInt(int64(len(points)-12)) + " more"
	}
	if title != "" {
		a = title + ". " + a
	}
	return d.Image(a)
}

func barsAlt(title string, labels []string, vals [][]float64, series []Series, o Options) string {
	var b strings.Builder
	if title != "" {
		b.WriteString(title + ". ")
	}
	b.WriteString("Bar chart")
	if len(series) > 1 {
		b.WriteString(" of " + strings.Join(seriesNames(series), ", "))
	}
	b.WriteString(": ")
	shown := len(labels)
	if shown > 12 {
		shown = 12
	}
	for i := 0; i < shown; i++ {
		if i > 0 {
			b.WriteString(", ")
		}
		b.WriteString(labels[i] + " ")
		for s := range vals {
			if s > 0 {
				b.WriteString("/")
			}
			b.WriteString(o.fmt(vals[s][i]))
		}
	}
	if len(labels) > shown {
		b.WriteString(", and " + groupInt(int64(len(labels)-shown)) + " more")
	}
	return b.String()
}

func nonEmpty(series []Series) []Series {
	var out []Series
	for _, s := range series {
		if len(s.Values) > 0 {
			out = append(out, s)
		}
	}
	return out
}

func seriesNames(series []Series) []string {
	names := make([]string, len(series))
	for i, s := range series {
		names[i] = oneLine(s.Name)
		if names[i] == "" {
			names[i] = "Series " + groupInt(int64(i+1))
		}
	}
	return names
}

func padTo(vs []float64, n int) []float64 {
	out := make([]float64, n)
	for i := 0; i < n && i < len(vs); i++ {
		out[i] = clean(vs[i])
	}
	return out
}

func cleanLabels(ls []string) []string {
	out := make([]string, len(ls))
	for i, l := range ls {
		out[i] = oneLine(l)
	}
	return out
}
