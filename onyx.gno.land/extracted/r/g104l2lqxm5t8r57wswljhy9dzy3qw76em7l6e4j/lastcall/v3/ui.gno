package lastcall

import (
	"encoding/base64"
	"math"
	"strings"

	"gno.land/p/g104l2lqxm5t8r57wswljhy9dzy3qw76em7l6e4j/optmath/v1"
	"gno.land/p/nt/ufmt/v0"
)

// The visual pieces of the site are SVG "cards" embedded as data-URI images,
// so they render in gnoweb with no JavaScript. They share one dark palette,
// like a bar counter, which reads well on both the light and dark themes.
const (
	uiBg    = "#14161b"
	uiPanel = "#1e2129"
	uiLine  = "#2d313b"
	uiMuted = "#8d95a3"
	uiText  = "#f3f4f6"
	uiAmber = "#f2b33d"
	uiUp    = "#35c47f"
	uiDown  = "#ef5b4f"
	uiBlue  = "#5ea4f2"
	uiFont  = "ui-sans-serif,system-ui,-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif"
)

type canvas struct {
	w, h float64
	b    strings.Builder
}

func newCanvas(w, h float64) *canvas {
	c := &canvas{w: w, h: h}
	c.b.WriteString(ufmt.Sprintf(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %s %s" width="%s" height="%s" font-family="%s">`,
		num(w), num(h), num(w), num(h), uiFont))
	c.rect(0, 0, w, h, 14, uiBg)
	return c
}

func (c *canvas) rect(x, y, w, h, rx float64, fill string) {
	if w <= 0 || h <= 0 {
		return
	}
	c.b.WriteString(ufmt.Sprintf(`<rect x="%s" y="%s" width="%s" height="%s" rx="%s" fill="%s"/>`,
		num(x), num(y), num(w), num(h), num(rx), fill))
}

// text writes s at (x, y). Every string drawn comes from the realm itself,
// never from the URL, and is escaped anyway.
func (c *canvas) text(x, y, size float64, bold bool, fill, anchor, s string) {
	weight := "400"
	if bold {
		weight = "700"
	}
	c.b.WriteString(ufmt.Sprintf(`<text x="%s" y="%s" font-size="%s" font-weight="%s" fill="%s" text-anchor="%s">%s</text>`,
		num(x), num(y), num(size), weight, fill, anchor, escapeXML(s)))
}

func (c *canvas) line(x1, y1, x2, y2 float64, stroke string, width float64, dash bool) {
	d := ""
	if dash {
		d = ` stroke-dasharray="4 4"`
	}
	c.b.WriteString(ufmt.Sprintf(`<line x1="%s" y1="%s" x2="%s" y2="%s" stroke="%s" stroke-width="%s"%s/>`,
		num(x1), num(y1), num(x2), num(y2), stroke, num(width), d))
}

func (c *canvas) circle(x, y, r float64, fill string) {
	c.b.WriteString(ufmt.Sprintf(`<circle cx="%s" cy="%s" r="%s" fill="%s"/>`, num(x), num(y), num(r), fill))
}

// pill draws a rounded label; anchor "end" right-aligns it on x.
func (c *canvas) pill(x, y float64, s, fg, bg, anchor string) float64 {
	w := textWidth(s, 12, true) + 20
	if anchor == "end" {
		x -= w
	}
	c.rect(x, y, w, 24, 12, bg)
	c.text(x+w/2, y+16, 12, true, fg, "middle", s)
	return w
}

// tile is a small stat box: a caption over a big value.
func (c *canvas) tile(x, y, w, h float64, caption, value, color string) {
	c.rect(x, y, w, h, 10, uiPanel)
	c.text(x+14, y+22, 11, true, uiMuted, "start", strings.ToUpper(caption))
	size := 22.0
	if tw := textWidth(value, size, true); tw > w-28 {
		size = size * (w - 28) / tw
	}
	c.text(x+14, y+h-16, size, true, color, "start", value)
}

// tiles lays out stat boxes in one row across the canvas.
func (c *canvas) tiles(y, h float64, caps, vals, colors []string) {
	gap, pad := 10.0, 18.0
	n := float64(len(caps))
	w := (c.w - 2*pad - gap*(n-1)) / n
	for i := range caps {
		c.tile(pad+float64(i)*(w+gap), y, w, h, caps[i], vals[i], colors[i])
	}
}

func (c *canvas) image(alt string) string {
	c.b.WriteString("</svg>")
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(c.b.String())) + ")"
}

func textWidth(s string, size float64, bold bool) float64 {
	k := 0.56
	if bold {
		k = 0.6
	}
	return float64(len([]rune(s))) * size * k
}

func escapeXML(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	return strings.ReplaceAll(s, ">", "&gt;")
}

// status is the state of the bar, shared by the hero card and the header.
func status() (label, color string) {
	switch {
	case abandoned:
		return "CLOSED", uiMuted
	case isHalted():
		return "HALTED", uiDown
	case runtimeHeight() >= nextTickHeight():
		return "BELL RUNG", uiAmber
	default:
		return "BAR OPEN", uiUp
	}
}

// --- plain-language numbers ---

// chanceAbove is the model probability that ALE ends above x at the expiry
// of s. Under the simulated walk, Black-Scholes' N(d2) is exact.
func chanceAbove(s *Series, x float64) float64 {
	T := float64(ticksLeft(s))
	S := spotALE()
	if T <= 0 || x <= 0 {
		if S > x {
			return 1
		}
		return 0
	}
	_, d2 := optmath.D1D2(S, x, sigma, T)
	return optmath.NormCDF(d2)
}

// chanceToPay is the probability that s pays anything at all.
func chanceToPay(s *Series) float64 {
	if s.IsFly {
		w := float64(s.L - s.K)
		return chanceAbove(s, float64(s.K)-w) - chanceAbove(s, float64(s.K)+w)
	}
	if s.IsCall {
		return chanceAbove(s, float64(s.K))
	}
	return 1 - chanceAbove(s, float64(s.K))
}

// breakeven is the ALE price at expiry where a buyer at ask gets exactly
// their premium back.
func breakeven(s *Series, ask int64) float64 {
	pts := float64(ask) / float64(pointValue)
	if s.IsFly {
		return float64(s.L) - pts // upper breakeven; the lower one mirrors it around K
	}
	if s.IsCall {
		return float64(s.K) + pts
	}
	return float64(s.K) - pts
}

func chanceToProfit(s *Series, ask int64) float64 {
	be := breakeven(s, ask)
	if s.IsFly {
		return chanceAbove(s, 2*float64(s.K)-be) - chanceAbove(s, be)
	}
	if s.IsCall {
		return chanceAbove(s, be)
	}
	return 1 - chanceAbove(s, be)
}

// multiple is the best case: max payout over price, like "3.9×".
func multiple(s *Series, ask int64) string {
	if ask <= 0 {
		return "–"
	}
	return trimFloat1(float64(s.MaxPayout())/float64(ask)) + "×"
}

func pct(p float64) string {
	v := math.Round(p * 100)
	switch {
	case v < 1 && p > 0:
		return "<1%"
	case v > 99 && p < 1:
		return ">99%"
	}
	return ufmt.Sprintf("%d%%", int64(v))
}

// fmtShort shows ugnot as GNOT without trailing zeros: 0.25, 0.0645, 60.
func fmtShort(u int64) string {
	s := fmtGNOT(u)
	s = strings.TrimRight(s, "0")
	return strings.TrimSuffix(s, ".")
}

func trimFloat1(v float64) string {
	s := ufmt.Sprintf("%d.%d", int64(v), int64(math.Round(v*10))%10)
	if v >= 10 {
		return ufmt.Sprintf("%d", int64(math.Round(v)))
	}
	return strings.TrimSuffix(s, ".0")
}

func upDown(isCall bool) (arrow, color string) {
	return kindMark(&Series{IsCall: isCall})
}

// kindMark is the arrow and color of a product: up, down or calm.
func kindMark(s *Series) (arrow, color string) {
	if s.IsFly {
		return "◆", uiBlue
	}
	if s.IsCall {
		return "▲", uiUp
	}
	return "▼", uiDown
}

// ticket is the card of one bet: what you pay, what you can win, the odds.
func ticket(s *Series, title string) string {
	ask, _ := quote(s)
	arrow, color := kindMark(s)
	c := newCanvas(360, 214)
	c.rect(0, 0, 360, 6, 3, color)
	c.text(20, 38, 15, true, color, "start", arrow+" "+title)
	c.text(340, 38, 12, false, uiMuted, "end", "tick "+itoa(s.Expiry)+" · "+expiryETA(s.Expiry))
	c.text(20, 66, 14, false, uiText, "start", "Bet: "+betSentence(s))
	w := (360 - 40 - 16) / 3.0
	c.tile(20, 82, w, 64, "You pay", fmtShort(ask), uiText)
	c.tile(20+w+8, 82, w, 64, "Max win", fmtShort(s.MaxPayout()), color)
	c.tile(20+2*(w+8), 82, w, 64, "Best case", multiple(s, ask), uiAmber)
	p := chanceToPay(s)
	c.text(20, 176, 12, false, uiMuted, "start", "Chance it pays something")
	c.text(340, 176, 12, true, uiText, "end", pct(p))
	c.rect(20, 186, 320, 8, 4, uiLine)
	c.rect(20, 186, 320*p, 8, 4, color)
	return c.image(label(s))
}

func betSentence(s *Series) string {
	if s.IsFly {
		return ufmt.Sprintf("ALE ends between %d and %d", 2*s.K-s.L, s.L)
	}
	if s.IsCall {
		return ufmt.Sprintf("ALE ends above %d", s.K)
	}
	return ufmt.Sprintf("ALE ends below %d", s.K)
}

// expiryETA is the approximate time left until the given tick.
func expiryETA(expiry int64) string {
	left := expiry - currentTick
	if left <= 0 {
		return "expired"
	}
	blocks := nextTickHeight() - runtimeHeight() + (left-1)*tickBlocks
	if blocks < 0 {
		blocks = (left - 1) * tickBlocks
	}
	return approxTime(blocks)
}

// breakevenText shows the breakeven, or both of them for a butterfly.
func breakevenText(s *Series, ask int64) string {
	be := breakeven(s, ask)
	if s.IsFly {
		return trimFloat(2*float64(s.K)-be) + "–" + trimFloat(be)
	}
	return trimFloat(be)
}

// dot is the emoji used for a product in markdown tables.
func dot(s *Series) string {
	switch {
	case s.IsFly:
		return "🔵"
	case s.IsCall:
		return "🟢"
	}
	return "🔴"
}
