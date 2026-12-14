package gimbal

import (
	"strings"

	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

// RangeCard holds the live parameters rendered onto the on-chain SVG range chart.
type RangeCard struct {
	VaultName      string
	PolicyName     string
	TickLower      int
	TickUpper      int
	SpotTick       int
	TwapTick       int
	TVL            string
	Rebalances     int
	FeeLPBps       int
	FeeTreasuryBps int
	FeeKeeperBps   int
}

const (
	cardW  = 640
	cardH  = 180
	gutter = 20
	axisL  = 40
	axisR  = 600
	axisY  = 102

	inkBg    = "#0a1620"
	inkRule  = "#17303f"
	inkText  = "#e8e2d0"
	inkMute  = "#6f8594"
	inkDim   = "#9fb2bd"
	inkGreen = "#3fbf8f"
	inkAmber = "#e8a33d"
	fillBand = "rgba(63,191,143,0.14)"
)

// RenderVaultRangeSVG returns a gnoweb-safe Markdown image of the vault's tick range.
func RenderVaultRangeSVG(v RangeCard) string {
	inRange := v.TickLower <= v.SpotTick && v.SpotTick < v.TickUpper
	state, stateInk, spotInk := "In range", inkGreen, inkText
	if !inRange {
		state, stateInk, spotInk = "Out of range, ready to move", inkAmber, inkAmber
	}
	title := cleanSVGText(v.VaultName, 28)

	c := svg.NewCanvas(cardW, cardH).WithViewBox(0, 0, cardW, cardH)
	c.AddStyle("text", "font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:11px")
	// Positional: the first three texts appended are title, policy, state.
	c.AddStyle("text:nth-of-type(1)", "font-size:15px;font-weight:600")
	c.AddStyle("text:nth-of-type(3)", "font-weight:700")

	c.Append(
		svg.NewRectangle(0, 0, cardW, cardH, inkBg),
		svgLine(ufmt.Sprintf("M0.5 0.5H%d.5V%d.5H0.5Z", cardW-1, cardH-1), inkRule, "1"),
		svg.NewText(gutter, 30, title, inkText),
		svg.NewText(gutter, 48, cleanSVGText(v.PolicyName, 56), inkMute),
		svg.NewText(cardW-gutter-textW(state), 30, state, stateInk),
	)

	lo := minInt(v.TickLower, v.TickUpper, v.SpotTick, v.TwapTick)
	hi := maxInt(v.TickLower, v.TickUpper, v.SpotTick, v.TwapTick)
	pad := (hi - lo) / 4
	if pad < 10 {
		pad = 10
	}
	lo, hi = lo-pad, hi+pad
	if hi == lo {
		hi = lo + 1
	}
	at := func(tick int) int { return axisL + (tick-lo)*(axisR-axisL)/(hi-lo) }
	xl, xu, xs, xt := at(v.TickLower), at(v.TickUpper), at(v.SpotTick), at(v.TwapTick)
	if xu < xl {
		xl, xu = xu, xl
	}

	c.Append(
		svgLine(ufmt.Sprintf("M%d %dH%d", axisL, axisY, axisR), inkRule, "2"),
		svg.NewRectangle(xl, axisY-22, xu-xl, 44, fillBand),
		svgLine(ufmt.Sprintf("M%d %dV%dM%d %dV%d", xl, axisY-22, axisY+22, xu, axisY-22, axisY+22), inkGreen, "1.5"),
	)
	if !inRange {
		edge := xl
		if v.SpotTick >= v.TickUpper {
			edge = xu
		}
		c.Append(svgLine(ufmt.Sprintf("M%d %dH%d", edge, axisY, xs), inkAmber, "3"))
	}
	c.Append(
		svgLine(svgDashes(xt, axisY-26, axisY+26), inkDim, "1.5"),
		svgLine(ufmt.Sprintf("M%d %dV%d", xs, axisY-30, axisY+30), spotInk, "2"),
	)

	spotL, twapL := ufmt.Sprintf("spot %d", v.SpotTick), ufmt.Sprintf("twap %d", v.TwapTick)
	a, b := spreadLabels(xs, textW(spotL), xt, textW(twapL))
	lowL, upL := ufmt.Sprintf("%d", v.TickLower), ufmt.Sprintf("%d", v.TickUpper)
	d, e := spreadLabels(xl, textW(lowL), xu, textW(upL))
	c.Append(
		svg.NewText(a, 64, spotL, spotInk),
		svg.NewText(b, 64, twapL, inkDim),
		svg.NewText(d, 144, lowL, inkGreen),
		svg.NewText(e, 144, upL, inkGreen),
		svgLine(ufmt.Sprintf("M%d 152H%d", gutter, cardW-gutter), inkRule, "1"),
	)

	x := drawPair(c, gutter, 170, "TVL", cleanSVGText(v.TVL, 26))
	drawPair(c, x+24, 170, "range moves", ufmt.Sprintf("%d", v.Rebalances))
	feeK := "fee"
	feeV := pctLabel(v.FeeLPBps) + "/" + pctLabel(v.FeeTreasuryBps) + "/" + pctLabel(v.FeeKeeperBps)
	drawPair(c, cardW-gutter-textW(feeK)-7-textW(feeV), 170, feeK, feeV)

	return c.Render("Gimbal vault range: " + title)
}

func svgLine(d, color, width string) *svg.Path {
	return &svg.Path{D: d, Fill: "none", Attr: svg.BaseAttrs{Stroke: color, StrokeWidth: width}}
}

func svgDashes(x, top, bottom int) string {
	d := ""
	for y := top; y < bottom; y += 7 {
		d += ufmt.Sprintf("M%d %dV%d", x, y, minInt(y+4, bottom))
	}
	return d
}

func drawPair(c *svg.Canvas, x, y int, k, val string) int {
	vx := x + textW(k) + 7
	c.Append(svg.NewText(x, y, k, inkMute), svg.NewText(vx, y, val, inkText))
	return vx + textW(val)
}

func spreadLabels(ca, wa, cb, wb int) (int, int) {
	if ca > cb {
		b, a := spreadLabels(cb, wb, ca, wa)
		return a, b
	}
	la, lb := ca-wa/2, cb-wb/2
	if over := la + wa + 8 - lb; over > 0 {
		la -= over / 2
		lb += over - over/2
	}
	if la < 8 {
		lb += 8 - la
		la = 8
	}
	if end := lb + wb; end > cardW-8 {
		la -= end - (cardW - 8)
		lb -= end - (cardW - 8)
	}
	return la, lb
}

func textW(s string) int { return len([]rune(s)) * 66 / 10 }

func cleanSVGText(s string, n int) string {
	for _, bad := range []string{"<", ">", "&", "[", "]"} {
		s = strings.ReplaceAll(s, bad, "")
	}
	if r := []rune(s); len(r) > n {
		s = string(r[:n-1]) + "…"
	}
	return s
}

func pctLabel(bps int) string {
	s := ufmt.Sprintf("%d", bps/100)
	if r := bps % 100; r != 0 {
		s += "." + ufmt.Sprintf("%d", r/10) + ufmt.Sprintf("%d", r%10)
	}
	return s + "%"
}

func minInt(xs ...int) int {
	m := xs[0]
	for _, x := range xs[1:] {
		if x < m {
			m = x
		}
	}
	return m
}

func maxInt(xs ...int) int {
	m := xs[0]
	for _, x := range xs[1:] {
		if x > m {
			m = x
		}
	}
	return m
}
