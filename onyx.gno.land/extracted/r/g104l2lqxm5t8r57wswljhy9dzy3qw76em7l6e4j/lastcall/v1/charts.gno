package lastcall

import (
	"encoding/base64"
	"math"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Charts are plain SVG strings embedded as data-URI images, so they render
// in gnoweb with no JavaScript. Colors are mid-tones readable on both the
// light and the dark theme.
const (
	colorAle   = "#e0a526" // beer amber
	colorGrid  = "#8886"
	colorText  = "#888"
	colorUp    = "#2e9e5b"
	colorDown  = "#d0473c"
	colorToday = "#4a8fd8"
)

type plot struct {
	w, h, pad        float64
	xMin, xMax, yMin float64
	yMax             float64
	b                strings.Builder
}

func newPlot(w, h, xMin, xMax, yMin, yMax float64) *plot {
	if yMax-yMin < 1e-9 {
		yMax, yMin = yMax+1, yMin-1
	}
	p := &plot{w: w, h: h, pad: 34, xMin: xMin, xMax: xMax, yMin: yMin, yMax: yMax}
	p.b.WriteString(ufmt.Sprintf(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" width="%d" height="%d" font-family="sans-serif" font-size="11">`,
		int(w), int(h), int(w), int(h)))
	return p
}

func (p *plot) x(v float64) float64 {
	return p.pad + (v-p.xMin)/(p.xMax-p.xMin)*(p.w-2*p.pad)
}

func (p *plot) y(v float64) float64 {
	return p.h - p.pad + 6 - (v-p.yMin)/(p.yMax-p.yMin)*(p.h-2*p.pad)
}

func (p *plot) line(x1, y1, x2, y2 float64, color string, width float64, dash bool) {
	d := ""
	if dash {
		d = ` stroke-dasharray="4 3"`
	}
	p.b.WriteString(ufmt.Sprintf(`<line x1="%s" y1="%s" x2="%s" y2="%s" stroke="%s" stroke-width="%s"%s/>`,
		num(x1), num(y1), num(x2), num(y2), color, num(width), d))
}

func (p *plot) polyline(xs, ys []float64, color string, width float64) {
	var pts []string
	for i := range xs {
		pts = append(pts, num(p.x(xs[i]))+","+num(p.y(ys[i])))
	}
	p.b.WriteString(ufmt.Sprintf(`<polyline fill="none" stroke="%s" stroke-width="%s" stroke-linejoin="round" points="%s"/>`,
		color, num(width), strings.Join(pts, " ")))
}

func (p *plot) dot(x, y float64, color string) {
	p.b.WriteString(ufmt.Sprintf(`<circle cx="%s" cy="%s" r="4" fill="%s"/>`, num(p.x(x)), num(p.y(y)), color))
}

func (p *plot) text(x, y float64, s, color, anchor string) {
	p.b.WriteString(ufmt.Sprintf(`<text x="%s" y="%s" fill="%s" text-anchor="%s">%s</text>`, num(x), num(y), color, anchor, s))
}

// yGrid draws horizontal grid lines with labels at round values.
func (p *plot) yGrid(step float64, label func(float64) string) {
	for v := math.Ceil(p.yMin/step) * step; v <= p.yMax; v += step {
		p.line(p.pad, p.y(v), p.w-p.pad, p.y(v), colorGrid, 1, false)
		p.text(p.pad-4, p.y(v)+4, label(v), colorText, "end")
	}
}

func (p *plot) image(alt string) string {
	p.b.WriteString("</svg>")
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(p.b.String())) + ")"
}

// niceStep picks a grid step giving about four lines over span.
func niceStep(span float64) float64 {
	raw := span / 4
	mag := math.Pow(10, math.Floor(math.Log10(raw)))
	for _, m := range []float64{1, 2, 5, 10} {
		if raw <= m*mag {
			return m * mag
		}
	}
	return 10 * mag
}

func num(f float64) string {
	return ufmt.Sprintf("%d", int64(math.Round(f)))
}

// priceChart draws ALE over the last ticks, with the coming expiries marked.
func priceChart(lastN int64) string {
	from := currentTick - lastN
	if from < 0 {
		from = 0
	}
	var xs, ys []float64
	xs, ys = append(xs, float64(from)), append(ys, priceAt(from))
	history.Iterate(padTick(from+1), padTick(currentTick+1), func(_ string, v any) bool {
		r := v.(TickRecord)
		xs = append(xs, float64(r.Index))
		ys = append(ys, float64(r.PriceMicro)/microPerALE)
		return false
	})
	lo, hi := ys[0], ys[0]
	for _, v := range ys {
		lo, hi = math.Min(lo, v), math.Max(hi, v)
	}
	margin := math.Max((hi-lo)*0.15, 0.5)
	xMax := float64(currentTick) + 12 // leave room to show the next expiries
	p := newPlot(640, 230, float64(from), xMax, lo-margin, hi+margin)
	p.yGrid(niceStep(hi-lo+2*margin), func(v float64) string { return ufmt.Sprintf("%d", int64(v)) })

	byExpiry.Iterate(padTick(currentTick+1), padTick(currentTick+13), func(k string, _ any) bool {
		t := float64(atoi(k))
		p.line(p.x(t), p.pad-10, p.x(t), p.h-p.pad+6, colorGrid, 1, true)
		p.text(p.x(t), p.pad-14, "T"+itoa(int64(t)), colorText, "middle")
		return false
	})
	p.polyline(xs, ys, colorAle, 2.5)
	p.dot(xs[len(xs)-1], ys[len(ys)-1], colorAle)
	p.text(p.x(xs[len(xs)-1])+8, p.y(ys[len(ys)-1])+4, fmtALE(priceMicro), colorAle, "start")
	p.text(p.w-p.pad, p.h-8, "tick", colorText, "end")
	return p.image("ALE price chart")
}

// priceAt is the price after the given tick (S0 at tick 0).
func priceAt(tick int64) float64 {
	if tick <= 0 {
		return float64(s0Micro) / microPerALE
	}
	if v := history.Get(padTick(tick)); v != nil {
		return float64(v.(TickRecord).PriceMicro) / microPerALE
	}
	return spotALE()
}

// payoffChart draws the value of qty contracts against the settlement
// price: the capped "hockey stick" at expiry, today's Black-Scholes value if
// the series is still open, and markers for the spot and a what-if price.
func payoffChart(s *Series, qty int64, cost int64, atMicro int64) string {
	spot := spotALE()
	w := float64(s.Width())
	lo := math.Min(spot*0.85, math.Min(float64(s.K), float64(s.L))-w)
	hi := math.Max(spot*1.15, math.Max(float64(s.K), float64(s.L))+w)
	lo = math.Max(lo, 0.01)
	maxWin := float64(s.MaxPayout()*qty) / 1e6
	paid := float64(cost) / 1e6
	p := newPlot(640, 240, lo, hi, -paid*1.25, (maxWin-paid)*1.15+0.001)
	p.yGrid(niceStep(maxWin*1.4), func(v float64) string { return trimFloat(v) })
	p.line(p.pad, p.y(0), p.w-p.pad, p.y(0), colorText, 1.2, false)

	n := 80
	var xs, atExpiry, today []float64
	open := isTradable(s)
	for i := 0; i <= n; i++ {
		x := lo + (hi-lo)*float64(i)/float64(n)
		xs = append(xs, x)
		pay := float64(intrinsicPayout(s, int64(x*microPerALE))*qty) / 1e6
		atExpiry = append(atExpiry, pay-paid)
		if open {
			today = append(today, valueAtSpot(s, x)*float64(qty)/1e6-paid)
		}
	}
	if open {
		p.polyline(xs, today, colorToday, 1.5)
	}
	p.polyline(xs, atExpiry, colorAle, 2.5)
	p.line(p.x(spot), p.pad-10, p.x(spot), p.h-p.pad+6, colorText, 1, true)
	p.text(p.x(spot), p.pad-14, "now "+fmtALE(priceMicro), colorText, "middle")
	if atMicro > 0 {
		at := float64(atMicro) / microPerALE
		pnl := float64(intrinsicPayout(s, atMicro)*qty)/1e6 - paid
		c := colorUp
		if pnl < 0 {
			c = colorDown
		}
		p.dot(at, pnl, c)
	}
	p.text(p.w-p.pad, p.h-8, "ALE at expiry", colorText, "end")
	p.text(p.pad, p.pad-14, "GNOT", colorText, "start")
	return p.image("payoff chart")
}

// valueAtSpot is the mid value in ugnot of one contract if ALE were at x now.
func valueAtSpot(s *Series, x float64) float64 {
	return fairValueAt(s, x, sigma) * float64(pointValue)
}

func trimFloat(v float64) string {
	s := ufmt.Sprintf("%f", math.Round(v*100)/100)
	s = strings.TrimRight(strings.TrimRight(s, "0"), ".")
	if s == "-0" {
		return "0"
	}
	return s
}

func atoi(s string) int64 {
	var n int64
	for _, c := range s {
		n = n*10 + int64(c-'0')
	}
	return n
}
