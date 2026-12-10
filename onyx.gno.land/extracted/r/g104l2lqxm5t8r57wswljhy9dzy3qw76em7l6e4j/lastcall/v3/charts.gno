package lastcall

import (
	"math"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// plot maps data coordinates into a rectangle of a canvas.
type plot struct {
	c                      *canvas
	l, t, r, btm           float64
	xMin, xMax, yMin, yMax float64
}

func newPlot(c *canvas, l, t, r, btm, xMin, xMax, yMin, yMax float64) *plot {
	if yMax-yMin < 1e-9 {
		yMax, yMin = yMax+1, yMin-1
	}
	if xMax-xMin < 1e-9 {
		xMax = xMin + 1
	}
	return &plot{c: c, l: l, t: t, r: r, btm: btm, xMin: xMin, xMax: xMax, yMin: yMin, yMax: yMax}
}

func (p *plot) x(v float64) float64 { return p.l + (v-p.xMin)/(p.xMax-p.xMin)*(p.r-p.l) }
func (p *plot) y(v float64) float64 { return p.btm - (v-p.yMin)/(p.yMax-p.yMin)*(p.btm-p.t) }

func (p *plot) points(xs, ys []float64) string {
	pts := make([]string, len(xs))
	for i := range xs {
		pts[i] = num(p.x(xs[i])) + "," + num(p.y(ys[i]))
	}
	return strings.Join(pts, " ")
}

func (p *plot) polyline(xs, ys []float64, color string, width float64) {
	p.c.b.WriteString(ufmt.Sprintf(`<polyline fill="none" stroke="%s" stroke-width="%s" stroke-linejoin="round" stroke-linecap="round" points="%s"/>`,
		color, num(width), p.points(xs, ys)))
}

// area fills between the curve and the horizontal line y = base.
func (p *plot) area(xs, ys []float64, base float64, fill string) {
	pts := num(p.x(xs[0])) + "," + num(p.y(base)) + " " + p.points(xs, ys) + " " + num(p.x(xs[len(xs)-1])) + "," + num(p.y(base))
	p.c.b.WriteString(ufmt.Sprintf(`<polygon fill="%s" points="%s"/>`, fill, pts))
}

// yGrid draws horizontal grid lines with labels on the right.
func (p *plot) yGrid(step float64, label func(float64) string) {
	for v := math.Ceil(p.yMin/step) * step; v <= p.yMax+1e-9; v += step {
		p.c.line(p.l, p.y(v), p.r, p.y(v), uiLine, 1, false)
		p.c.text(p.r+8, p.y(v)+4, 11, false, uiMuted, "start", label(v))
	}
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

// heroCard is the top of the Pit: the price, the change since the last
// bell, the countdown to the next one and the price path with the coming
// expiries.
func heroCard(lastN int64) string {
	c := newCanvas(720, 360)
	stLabel, stColor := status()
	c.b.WriteString(`<text x="24" y="36" font-size="12" font-weight="700" letter-spacing="3" fill="` + uiAmber + `">LAST CALL</text>`)
	c.text(24, 54, 12, false, uiMuted, "start", "Options pit of the Gnome Tavern")
	c.pill(696, 20, "● "+stLabel, stColor, uiPanel, "end")

	price := fmtALE(priceMicro)
	c.text(24, 86, 12, true, uiMuted, "start", "ALE")
	c.text(22, 126, 44, true, uiText, "start", price)
	if currentTick > 0 {
		prev := int64(priceAt(currentTick-1) * microPerALE)
		arrow, color := "▲", uiUp
		if priceMicro < prev {
			arrow, color = "▼", uiDown
		}
		c.pill(24+textWidth(price, 44, true)+10, 98, arrow+" "+fmtPct(priceMicro-prev, prev), color, uiPanel, "start")
	}
	c.text(24, 150, 12, false, uiMuted, "start", ufmt.Sprintf("tick %d · one random step every bell (~%s)", currentTick, strings.TrimPrefix(approxTime(tickBlocks), "~")))

	// Countdown to the next bell.
	h := runtimeHeight()
	left := nextTickHeight() - h
	done := 1.0
	when := "now"
	if left > 0 && left <= tickBlocks {
		done = 1 - float64(left)/float64(tickBlocks)
		when = approxTime(left)
	} else if left > tickBlocks {
		done, when = 0, approxTime(left)
	}
	c.rect(456, 72, 240, 84, 12, uiPanel)
	c.text(472, 96, 11, true, uiMuted, "start", "LAST CALL FOR TICK "+itoa(currentTick+1))
	c.text(472, 126, 24, true, uiText, "start", when)
	c.rect(472, 138, 208, 6, 3, uiLine)
	c.rect(472, 138, 208*done, 6, 3, uiAmber)

	// Price path.
	from := currentTick - lastN
	if from < 0 {
		from = 0
	}
	xs, ys := []float64{float64(from)}, []float64{priceAt(from)}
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
	margin := math.Max((hi-lo)*0.2, 1)
	ahead := math.Max(12, float64(currentTick-from)/4)
	p := newPlot(c, 24, 186, 656, 326, float64(from), float64(currentTick)+ahead, lo-margin, hi+margin)
	c.rect(p.x(float64(currentTick)), 178, p.r-p.x(float64(currentTick)), 156, 8, uiPanel)
	c.text(p.r-8, 196, 10, true, uiMuted, "end", "NEXT BELLS")
	p.yGrid(niceStep(hi-lo+2*margin), func(v float64) string { return trimFloat(v) })
	byExpiry.Iterate(padTick(currentTick+1), padTick(currentTick+int64(ahead)+1), func(k string, _ any) bool {
		t := float64(atoi(k))
		c.line(p.x(t), 204, p.x(t), p.btm, uiMuted, 1, true)
		c.text(p.x(t), p.btm+18, 10, true, uiMuted, "middle", "T"+itoa(int64(t)))
		return false
	})
	if len(xs) > 1 {
		p.area(xs, ys, p.yMin, "#f2b33d22")
		p.polyline(xs, ys, uiAmber, 2.5)
	}
	lx, ly := p.x(xs[len(xs)-1]), p.y(ys[len(ys)-1])
	c.circle(lx, ly, 7, "#f2b33d44")
	c.circle(lx, ly, 4, uiAmber)
	c.text(24, p.btm+18, 10, false, uiMuted, "start", "tick "+itoa(from))
	return c.image("ALE price, countdown and the coming expiries")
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

// payoffChart draws the profit or loss of qty contracts against the price
// of ALE at expiry, green where it wins and red where it loses, with today's
// Black-Scholes value if the series is still open, the spot, the breakeven
// and a what-if marker.
func payoffChart(s *Series, qty int64, cost int64, atMicro int64) string {
	spot := spotALE()
	w := float64(s.Width())
	lo := math.Min(spot*0.9, math.Min(float64(s.K), float64(s.L))-1.5*w)
	hi := math.Max(spot*1.1, math.Max(float64(s.K), float64(s.L))+1.5*w)
	lo = math.Max(lo, 0.01)
	maxWin := float64(s.MaxPayout()*qty) / 1e6
	paid := float64(cost) / 1e6
	c := newCanvas(720, 300)
	p := newPlot(c, 24, 44, 650, 262, lo, hi, -paid*1.3-0.0001, (maxWin-paid)*1.2+0.0001)

	n := 120
	var xs, pnl, pos, neg, today []float64
	open := isTradable(s)
	for i := 0; i <= n; i++ {
		x := lo + (hi-lo)*float64(i)/float64(n)
		v := float64(intrinsicPayout(s, int64(x*microPerALE))*qty)/1e6 - paid
		xs, pnl = append(xs, x), append(pnl, v)
		pos, neg = append(pos, math.Max(v, 0)), append(neg, math.Min(v, 0))
		if open {
			today = append(today, valueAtSpot(s, x)*float64(qty)/1e6-paid)
		}
	}
	p.yGrid(niceStep(p.yMax-p.yMin), func(v float64) string { return trimFloat(v) })
	p.area(xs, pos, 0, "#35c47f33")
	p.area(xs, neg, 0, "#ef5b4f33")
	c.line(p.l, p.y(0), p.r, p.y(0), uiMuted, 1, false)
	if open {
		p.polyline(xs, today, uiBlue, 1.8)
	}
	p.polyline(xs, pnl, uiAmber, 3)

	c.line(p.x(spot), p.t, p.x(spot), p.btm, uiText, 1, true)
	c.text(p.x(spot), p.btm+18, 11, true, uiText, "middle", "now "+fmtALE(priceMicro))
	if cost > 0 {
		bes := []float64{breakeven(s, cost/qty)}
		if s.IsFly {
			bes = append(bes, 2*float64(s.K)-bes[0])
		}
		for _, be := range bes {
			if be > lo && be < hi {
				c.circle(p.x(be), p.y(0), 4, uiText)
				c.text(p.x(be)+8, p.y(0)+16, 10, false, uiMuted, "start", "breakeven "+trimFloat(be))
			}
		}
	}
	if atMicro > 0 {
		at := float64(atMicro) / microPerALE
		v := float64(intrinsicPayout(s, atMicro)*qty)/1e6 - paid
		col := uiUp
		if v < 0 {
			col = uiDown
		}
		c.circle(p.x(at), p.y(v), 7, col+"55")
		c.circle(p.x(at), p.y(v), 4, col)
	}
	c.text(24, 26, 11, true, uiMuted, "start", "PROFIT / LOSS IN GNOT")
	c.rect(250, 17, 16, 4, 2, uiAmber)
	c.text(272, 24, 11, false, uiMuted, "start", "at expiry")
	if open {
		c.rect(350, 17, 16, 4, 2, uiBlue)
		c.text(372, 24, 11, false, uiMuted, "start", "if ALE moved there now")
	}
	c.text(p.r, p.btm+32, 11, false, uiMuted, "end", "ALE at tick "+itoa(s.Expiry)+" →")
	return c.image("profit and loss chart")
}

// valueAtSpot is the mid value in ugnot of one contract if ALE were at x now.
func valueAtSpot(s *Series, x float64) float64 {
	return fairValueAt(s, x, sigma) * float64(pointValue)
}

// vaultCard shows the house: share value, equity, free liquidity, its
// exposure to ALE, and how much of the vault is reserved.
func vaultCard(bk Book, bal, free int64) string {
	c := newCanvas(720, 176)
	sp := sharePrice(bk)
	c.tiles(18, 76, []string{"Share value", "House equity", "Free to withdraw", "House delta"},
		[]string{fmtShort(sp) + " GNOT", fmtShort(bk.Equity), fmtShort(free), signedFloat(bk.Delta)},
		[]string{pnlColor(sp - 1_000_000), uiText, uiUp, uiAmber})
	used := 0.0
	if bal > 0 {
		used = float64(totalReserved) / float64(bal)
	}
	c.text(18, 126, 11, true, uiMuted, "start", "VAULT RESERVED FOR OPEN BETS")
	c.text(702, 126, 11, true, uiText, "end", pct(used))
	c.rect(18, 136, 684, 12, 6, uiLine)
	c.rect(18, 136, 684*used, 12, 6, uiAmber)
	c.text(18, 166, 11, false, uiMuted, "start", "Amounts in GNOT. A share started at 1 GNOT. Delta: what the house gains if ALE rises by 1 point now.")
	return c.image("the house")
}

// cashChart plots the premiums the house received and what it paid back,
// cumulated bell by bell.
func cashChart() string {
	var xs, in, out []float64
	xs, in, out = append(xs, 0), append(in, 0), append(out, 0)
	from := currentTick - 288
	if from < 1 {
		from = 1
	}
	history.Iterate(padTick(from), padTick(currentTick+1), func(_ string, v any) bool {
		r := v.(TickRecord)
		xs = append(xs, float64(r.Index))
		in = append(in, float64(r.PremiumsIn)/1e6)
		out = append(out, float64(r.PaidOut)/1e6)
		return false
	})
	if from > 1 {
		xs, in, out = xs[1:], in[1:], out[1:]
	}
	hi := 0.0
	for i := range in {
		hi = math.Max(hi, math.Max(in[i], out[i]))
	}
	c := newCanvas(720, 240)
	p := newPlot(c, 24, 44, 650, 206, xs[0], math.Max(xs[len(xs)-1], xs[0]+1), 0, hi*1.15+0.001)
	p.yGrid(niceStep(p.yMax), func(v float64) string { return trimFloat(v) })
	if len(xs) > 1 {
		p.area(xs, in, 0, "#35c47f22")
		p.polyline(xs, in, uiUp, 2.5)
		p.polyline(xs, out, uiDown, 2.5)
	}
	c.text(24, 26, 11, true, uiMuted, "start", "CUMULATIVE GNOT")
	c.rect(170, 17, 16, 4, 2, uiUp)
	c.text(192, 24, 11, false, uiMuted, "start", "premiums in")
	c.rect(290, 17, 16, 4, 2, uiDown)
	c.text(312, 24, 11, false, uiMuted, "start", "paid to traders")
	c.text(p.r, p.btm+24, 11, false, uiMuted, "end", "tick →")
	return c.image("house cash flows")
}

func signedFloat(v float64) string {
	s := trimFloat4(v)
	if v > 0 {
		s = "+" + s
	}
	return s
}

// chainCard draws the last links of the hash chain, newest on the right.
func chainCard() string {
	c := newCanvas(720, 132)
	c.text(18, 28, 11, true, uiMuted, "start", "EACH REVEAL HASHES TO THE ONE BEFORE IT")
	from := currentTick - 3
	if from < 0 {
		from = 0
	}
	n := currentTick - from + 1
	w := (684 - float64(n-1)*28) / float64(n)
	for i := from; i <= currentTick; i++ {
		x := 18 + float64(i-from)*(w+28)
		name, val, col := "anchor", anchor, uiAmber
		if i > 0 {
			r := history.Get(padTick(i)).(TickRecord)
			name, val, col = "tick "+itoa(i), r.Reveal, uiUp
			if checkMark(r) != "✓" {
				col = uiDown
			}
		}
		c.rect(x, 44, w, 66, 10, uiPanel)
		c.rect(x, 44, 4, 66, 2, col)
		c.text(x+16, 68, 11, true, col, "start", strings.ToUpper(name))
		c.text(x+16, 94, 13, false, uiText, "start", val[:8]+"…"+val[len(val)-4:])
		if i > from {
			c.text(x-14, 82, 16, true, uiMuted, "middle", "←")
		}
	}
	return c.image("hash chain")
}

func pnlColor(v int64) string {
	switch {
	case v > 0:
		return uiUp
	case v < 0:
		return uiDown
	}
	return uiText
}

func signedShort(u int64) string {
	if u > 0 {
		return "+" + fmtShort(u)
	}
	return fmtShort(u)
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

// realizedVol is the standard deviation of ALE's log returns per bell over
// the last n bells, and how many returns it used.
func realizedVol(n int64) (float64, int) {
	from := currentTick - n
	if from < 0 {
		from = 0
	}
	prev := priceAt(from)
	var rets []float64
	history.Iterate(padTick(from+1), padTick(currentTick+1), func(_ string, v any) bool {
		px := float64(v.(TickRecord).PriceMicro) / microPerALE
		rets = append(rets, math.Log(px/prev))
		prev = px
		return false
	})
	if len(rets) < 2 {
		return 0, len(rets)
	}
	var mean, ss float64
	for _, r := range rets {
		mean += r
	}
	mean /= float64(len(rets))
	for _, r := range rets {
		ss += (r - mean) * (r - mean)
	}
	return math.Sqrt(ss / float64(len(rets)-1)), len(rets)
}

// volCard compares how much ALE actually moved with the volatility the
// house prices at: the one number an options trader watches.
func volCard() string {
	rv, n := realizedVol(volWindow)
	c := newCanvas(720, 120)
	rvText, rvColor := "–", uiMuted
	if n >= 2 {
		rvText = trimFloat(rv*100) + "%"
		rvColor = uiBlue
		if rv > sigma*(1+volSpread) {
			rvColor = uiDown
		} else if rv < sigma*(1-volSpread) {
			rvColor = uiUp
		}
	}
	c.tiles(14, 76, []string{"Realized, last " + itoa(int64(n)) + " bells", "True volatility", "House sells at", "House buys at"},
		[]string{rvText, trimFloat(sigma*100) + "%", trimFloat(sigma*(1+volSpread)*100) + "%", trimFloat(sigma*(1-volSpread)*100) + "%"},
		[]string{rvColor, uiText, uiAmber, uiAmber})
	c.text(18, 110, 11, false, uiMuted, "start", "Volatility per bell. Calm bets win when ALE moves less than priced; up and down bets love big moves.")
	return c.image("volatility desk")
}
