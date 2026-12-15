package kimchiboard

import (
	"encoding/base64"
	"strings"

	"gno.land/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v2"
)

// heroSVG draws the top card of the board: BTC's premium on Upbit in large
// type, and a bar that splits it into the dollar premium and the coin's own
// part. live is false when reports have stopped.
func heroSVG(rd *Round, live bool, when string) string {
	const w, h = 900, 300
	total := rd.UpbitPPM[0]
	dollar := rd.USDTPPM
	own, _ := coinPremium(rd, 0, VenueUpbit)
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="900" height="300" viewBox="0 0 900 300" font-family="Inter,Helvetica,Arial,sans-serif">`)
	b.WriteString(`<rect width="900" height="300" rx="12" fill="#fff1e8"/>`)
	status, color := "LIVE", "#2f9e44"
	if !live {
		status, color = "STOPPED", "#e67700"
	}
	b.WriteString(`<circle cx="34" cy="36" r="6" fill="` + color + `"/>`)
	b.WriteString(`<text x="48" y="41" font-size="14" font-weight="600" fill="` + color + `">` + status + `  ` + esc(when) + `</text>`)
	b.WriteString(`<text x="28" y="86" font-size="22" font-weight="500" fill="#16181d">Bitcoin costs</text>`)
	b.WriteString(`<text x="24" y="170" font-size="84" font-weight="700" fill="#d9480f">` + kimchi.FormatPPM(total) + `</text>`)
	b.WriteString(`<text x="360" y="168" font-size="22" font-weight="500" fill="#16181d">more on Upbit than abroad</text>`)
	// the bar: the dollar part and the coin part, each as its share of the
	// sum of their sizes (so negatives still fit), clamped to 1,000% so the
	// arithmetic cannot overflow on an absurd round
	const bx, bw = 28, 844
	ad, ao := min64(abs64(dollar), 10_000_000), min64(abs64(own), 10_000_000)
	if (dollar >= 0) == (own >= 0) {
		// both parts point the same way: side by side
		span := ad + ao
		if span <= 0 {
			span = 1
		}
		dw := int(int64(bw) * ad / span)
		if dw < 4 && ad > 0 {
			dw = 4
		}
		ow := bw - dw
		b.WriteString(`<rect x="28" y="206" width="` + itoa(dw) + `" height="26" rx="4" fill="#8a94a6"/>`)
		if ow > 0 {
			b.WriteString(`<rect x="` + itoa(bx+dw) + `" y="206" width="` + itoa(ow) + `" height="26" rx="4" fill="#d9480f"/>`)
		}
	} else {
		// one part takes away from the other: the larger fills the bar and
		// the smaller is a dashed piece cut out of its end
		big, small, bigColor := ad, ao, "#8a94a6"
		if ao > ad {
			big, small, bigColor = ao, ad, "#d9480f"
		}
		if big <= 0 {
			big = 1
		}
		cw := int(int64(bw) * small / big)
		if cw < 4 && small > 0 {
			cw = 4
		}
		b.WriteString(`<rect x="28" y="206" width="` + itoa(bw) + `" height="26" rx="4" fill="` + bigColor + `"/>`)
		b.WriteString(`<rect x="` + itoa(bx+bw-cw) + `" y="206" width="` + itoa(cw) + `" height="26" rx="4" fill="#ffffff" fill-opacity="0.7" stroke="#d9480f" stroke-width="2" stroke-dasharray="4 3"/>`)
	}
	b.WriteString(`<text x="28" y="258" font-size="14" font-weight="500" fill="#3b4048">the dollar itself ` + kimchi.FormatPPM(dollar) + `  (USDT on Upbit ` +
		kimchi.FormatFixed(rd.USDT, kimchi.KRWScale, 0) + ` won, rate ` + kimchi.FormatFixed(rd.FX, kimchi.FXScale, 2) + `)</text>`)
	coinNote := "the coin " + kimchi.FormatPPM(own)
	if own < 0 && dollar > 0 {
		coinNote += ", cheaper than the dollar alone"
	}
	b.WriteString(`<text x="872" y="258" font-size="14" font-weight="600" fill="#d9480f" text-anchor="end">` + coinNote + `</text>`)
	b.WriteString(`</svg>`)
	return "![Bitcoin's kimchi premium on Upbit, split into the dollar and the coin](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(b.String())) + ")"
}

// cardSVG is the top of a coin card: its Upbit premium in large type and,
// once there are two rounds, its trend over a fixed scale.
func cardSVG(ppm int64, hist []int64) string {
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="150" height="96" viewBox="0 0 150 96" font-family="Inter,Helvetica,Arial,sans-serif">`)
	b.WriteString(`<text x="0" y="34" font-size="32" font-weight="700" fill="#16181d">` + kimchi.FormatPPM(ppm) + `</text>`)
	b.WriteString(`<text x="1" y="54" font-size="14" fill="#6b7280">on Upbit</text>`)
	if pts := sparkPoints(hist, 146, 28); pts != "" {
		b.WriteString(`<g transform="translate(0,64)"><polyline fill="none" stroke="#d9480f" stroke-width="2" points="` + pts + `"/></g>`)
	}
	b.WriteString(`</svg>`)
	return "![premium and trend](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(b.String())) + ")"
}

// sparkPoints maps values to polyline points in a w x h box over a fixed
// scale of at least 0.5 percentage points.
func sparkPoints(vals []int64, w, h int) string {
	if len(vals) < 2 {
		return ""
	}
	c := make([]int64, len(vals))
	for i, v := range vals {
		c[i] = min64(max64(v, -1_000_000), 10_000_000)
	}
	lo, hi := c[0], c[0]
	for _, v := range c {
		lo, hi = min64(lo, v), max64(hi, v)
	}
	const minSpan = 5_000
	if hi-lo < minSpan {
		mid := lo + (hi-lo)/2
		lo, hi = mid-minSpan/2, mid+minSpan/2
	}
	var b strings.Builder
	for i, v := range c {
		n, _ := kimchi.MulDiv(uint64(hi-v), uint64(h-4), uint64(hi-lo))
		b.WriteString(itoa(2+i*(w-4)/(len(c)-1)) + "," + itoa(int(n)+2) + " ")
	}
	return b.String()
}

// sparkSVG draws one small line over a fixed scale: the y axis spans at
// least 0.5 percentage points, so a 0.05% wiggle stays a wiggle.
func sparkSVG(vals []int64) string {
	pts := sparkPoints(vals, 360, 60)
	if pts == "" {
		return ""
	}
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="360" height="60" viewBox="0 0 360 60"><polyline fill="none" stroke="#d9480f" stroke-width="2" points="` + pts + `"/></svg>`
	return "![trend](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func abs64(v int64) int64 {
	if v == -9223372036854775808 {
		return 9223372036854775807
	}
	if v < 0 {
		return -v
	}
	return v
}

// esc keeps text safe inside SVG.
func esc(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	return strings.ReplaceAll(s, ">", "&gt;")
}
