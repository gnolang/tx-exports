package chart

import (
	"math"
	"strings"

	"gno.land/p/nym-bobkit001/svg/v0"
)

// Donut draws shares of a whole as a ring with a legend, the total in the
// middle. Slices are drawn largest first; beyond eight, the smallest are
// merged into "Other". Negative and zero values are left out.
func Donut(title string, points []Point, o Options) string {
	title = oneLine(title)
	w, h := o.size(480, 220)
	var ps []Point
	total := 0.0
	for _, p := range points {
		v := clean(p.Value)
		if v > 0 {
			ps = append(ps, Point{Label: oneLine(p.Label), Value: v})
			total += v
		}
	}
	if len(ps) == 0 {
		return empty(title, w, h)
	}
	if len(ps) > 8 {
		// Keep the seven largest (seven linear passes, so a long list stays
		// cheap) and merge the rest into Other.
		top := make([]Point, 0, 8)
		taken := make([]bool, len(ps))
		for k := 0; k < 7; k++ {
			best := -1
			for i, p := range ps {
				if !taken[i] && (best < 0 || p.Value > ps[best].Value) {
					best = i
				}
			}
			taken[best] = true
			top = append(top, ps[best])
		}
		other := 0.0
		for i, p := range ps {
			if !taken[i] {
				other += p.Value
			}
		}
		ps = append(top, Point{Label: "Other", Value: other})
	} else {
		// Largest first; insertion sort is stable and n is at most 8.
		for i := 1; i < len(ps); i++ {
			for j := i; j > 0 && ps[j].Value > ps[j-1].Value; j-- {
				ps[j], ps[j-1] = ps[j-1], ps[j]
			}
		}
	}
	d := svg.New(w, h)
	if title != "" {
		d.Title(title)
		d.Text(0, 16, svg.Truncate(title, titleSize, w), titleSize, svg.Start, labelColor, 600)
	}
	top := 8.0
	if title != "" {
		top = 30
	}
	size := minF(h-top-6, w*0.45)
	r := size / 2
	cx, cy := r+2, top+r
	thick := maxF(r*0.34, 8)
	mid := r - thick/2
	// One full circle is drawn as a circle: an arc from a point back to
	// itself draws nothing.
	if len(ps) == 1 {
		d.Circle(cx, cy, mid, "none", "stroke", o.color(0), "stroke-width", svg.N(thick))
	} else {
		angle := -math.Pi / 2
		for i, p := range ps {
			sweep := p.Value / total * 2 * math.Pi
			end := angle + sweep
			d.Path(arc(cx, cy, mid, angle, end), "none", "stroke", o.color(i), "stroke-width", svg.N(thick))
			angle = end
		}
	}
	d.Text(cx, cy+2, o.fmt(total), minF(20, r*0.42), svg.Middle, labelColor, 700)
	d.Text(cx, cy+16, "total", 11, svg.Middle, labelColor, 400)

	// Legend to the right: swatch, label, share.
	lx := cx + r + 24
	rowH := 20.0
	ly := cy - rowH*float64(len(ps))/2 + 4
	var alt []string
	for i, p := range ps {
		share := p.Value / total
		y := ly + rowH*float64(i)
		d.Rect(lx, y, 10, 10, 2, o.color(i))
		pct := trimFloat(share*100, 1) + "%"
		label := svg.Truncate(p.Label, fontSize, maxF(w-lx-70, 30))
		d.Text(lx+16, y+9.5, label, fontSize, svg.Start, labelColor, 400)
		d.Text(w-2, y+9.5, pct, fontSize, svg.End, labelColor, 600)
		alt = append(alt, p.Label+" "+pct)
	}
	a := "Donut chart, total " + o.fmt(total) + ": " + strings.Join(alt, ", ")
	if title != "" {
		a = title + ". " + a
	}
	return d.Image(a)
}

// arc returns the path of a circular arc from angle a0 to a1 (radians).
func arc(cx, cy, r, a0, a1 float64) string {
	x0, y0 := cx+r*math.Cos(a0), cy+r*math.Sin(a0)
	x1, y1 := cx+r*math.Cos(a1), cy+r*math.Sin(a1)
	large := "0"
	if a1-a0 > math.Pi {
		large = "1"
	}
	return "M" + svg.N(x0) + "," + svg.N(y0) + "A" + svg.N(r) + "," + svg.N(r) + " 0 " + large + " 1 " + svg.N(x1) + "," + svg.N(y1)
}
