package kimchiboard

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v2"
)

// Drawing helpers for the overview. They follow how market data pages lay
// numbers out: a price header with the change next to it and a label and
// value list beside it (as on a coin page), a row of small bars per round
// (as on a status page), and a dense table per coin. Flat, left aligned,
// no decoration; every number comes from a confirmed round.

const (
	inkC   = "#16181d"
	bodyC  = "#3b4048"
	muteC  = "#6b7280"
	lineC  = "#e5e7eb"
	upC    = "#2f9e44"
	downC  = "#e03131"
	coinC  = "#d9480f"
	dollC  = "#8a94a6"
	amberC = "#f08c00"
	fontSV = `font-family="Inter,Helvetica,Arial,sans-serif"`
)

func svgImage(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func text(x, y, size int, weight, color, anchor, s string) string {
	a := ""
	if anchor != "" {
		a = ` text-anchor="` + anchor + `"`
	}
	return `<text x="` + itoa(x) + `" y="` + itoa(y) + `" font-size="` + itoa(size) + `" font-weight="` + weight + `" fill="` + color + `"` + a + `>` + esc(s) + `</text>`
}

// headerSVG is the top of the overview: BTC's premium on Upbit, its change
// since the previous confirmed round, the round's state, the split into the
// dollar and the coin, and the inputs behind it.
func headerSVG(rd, prev *Round, live bool, state string) string {
	const w, h = 900, 236
	total := rd.UpbitPPM[0]
	dollar := rd.USDTPPM
	own, _ := coinPremium(rd, 0, VenueUpbit)
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="900" height="236" viewBox="0 0 900 236" ` + fontSV + `>`)
	// left: the number
	b.WriteString(text(0, 22, 15, "600", inkC, "", "Bitcoin kimchi premium"))
	b.WriteString(text(184, 22, 15, "400", muteC, "", "Upbit against abroad"))
	b.WriteString(text(-3, 86, 58, "700", inkC, "", kimchi.FormatPPM(total)))
	if prev != nil {
		d := total - prev.UpbitPPM[0]
		color := upC
		if d < 0 {
			color = downC
		}
		b.WriteString(text(250, 84, 18, "600", color, "", fmtPts(d)+" pts"))
		b.WriteString(text(250, 104, 13, "400", muteC, "", "since round "+itoa64(prev.ID)))
	}
	dot := upC
	if !live {
		dot = amberC
	}
	b.WriteString(`<circle cx="5" cy="127" r="5" fill="` + dot + `"/>`)
	b.WriteString(text(16, 132, 14, "500", bodyC, "", state))
	// the split bar, thin, like a range bar
	ad, ao := min64(abs64(dollar), 10_000_000), min64(abs64(own), 10_000_000)
	const bw = 400
	b.WriteString(`<rect x="0" y="160" width="400" height="8" rx="2" fill="` + lineC + `"/>`)
	if (dollar >= 0) == (own >= 0) {
		span := max64(ad+ao, 1)
		dw := int(int64(bw) * ad / span)
		b.WriteString(`<rect x="0" y="160" width="` + itoa(dw) + `" height="8" rx="2" fill="` + dollC + `"/>`)
		b.WriteString(`<rect x="` + itoa(dw) + `" y="160" width="` + itoa(bw-dw) + `" height="8" rx="2" fill="` + coinC + `"/>`)
	} else {
		big, small, bigColor := ad, ao, dollC
		if ao > ad {
			big, small, bigColor = ao, ad, coinC
		}
		cw := int(int64(bw) * small / max64(big, 1))
		b.WriteString(`<rect x="0" y="160" width="400" height="8" rx="2" fill="` + bigColor + `"/>`)
		b.WriteString(`<rect x="` + itoa(bw-cw) + `" y="160" width="` + itoa(cw) + `" height="8" fill="#ffffff" stroke="` + coinC + `" stroke-width="1.5" stroke-dasharray="3 2"/>`)
	}
	b.WriteString(text(0, 190, 13, "500", bodyC, "", "the dollar "+kimchi.FormatPPM(dollar)))
	b.WriteString(text(400, 190, 13, "600", coinC, "end", "the coin "+kimchi.FormatPPM(own)))
	b.WriteString(text(0, 212, 12, "400", muteC, "", "USDT on Upbit against the USD/KRW rate, and what is left"))
	// right: label and value rows
	m := rd.Med[0]
	rows := [][2]string{
		{"BTC on Upbit", kimchi.FormatFixed(m.Upbit, kimchi.KRWScale, 0) + " won"},
		{"BTC abroad (median of 3)", "$" + kimchi.FormatFixed(m.USD, kimchi.USDScale, 2)},
		{"USD/KRW rate (median of 3)", kimchi.FormatFixed(rd.FX, kimchi.FXScale, 2)},
		{"USDT on Upbit", kimchi.FormatFixed(rd.USDT, kimchi.KRWScale, 2) + " won"},
		{"BTC premium on Bithumb", kimchi.FormatPPM(rd.BithumbPPM[0])},
	}
	for i, r := range rows {
		y := 22 + i*44
		b.WriteString(text(480, y, 14, "400", muteC, "", r[0]))
		b.WriteString(text(900, y, 15, "600", inkC, "end", r[1]))
		b.WriteString(`<line x1="480" x2="900" y1="` + itoa(y+16) + `" y2="` + itoa(y+16) + `" stroke="` + lineC + `"/>`)
	}
	b.WriteString(`</svg>`)
	return svgImage("Bitcoin's kimchi premium on Upbit, split into the dollar and the coin", b.String())
}

// healthSVG draws one bar per round for the last n rounds up to now: green
// when three or more reports were used, teal when two agreeing reports
// confirmed it, amber when reports came but did not confirm it, grey when
// no report came.
func healthSVG(now int64, n int) (string, int) {
	const w, h = 900, 64
	thisRound := now / RoundSeconds
	confirmed := 0
	gap := 3
	bwid := (w - gap*(n-1)) / n
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="900" height="64" viewBox="0 0 900 64" ` + fontSV + `>`)
	for k := 0; k < n; k++ {
		id := thisRound - int64(n-1-k)
		color := lineC
		if rd, ok := loadSummary(id); ok {
			switch {
			case rd.Confirmed && rd.NUsed >= 3:
				color = upC
				confirmed++
			case rd.Confirmed:
				color = "#0ca678"
				confirmed++
			case id == thisRound:
				color = "#c5d3e8" // the round in progress
			default:
				color = amberC
			}
		} else if id == thisRound {
			color = "#c5d3e8"
		}
		b.WriteString(`<rect x="` + itoa(k*(bwid+gap)) + `" y="10" width="` + itoa(bwid) + `" height="28" rx="2" fill="` + color + `"/>`)
	}
	b.WriteString(text(0, 58, 12, "400", muteC, "", itoa(n*int(RoundSeconds)/3600)+" hours ago"))
	b.WriteString(text(900, 58, 12, "400", muteC, "end", "now"))
	b.WriteString(`</svg>`)
	return svgImage("rounds in the last hours", b.String()), confirmed
}

// sparkSVG draws one small line over a fixed scale: the y axis spans at
// least 0.5 percentage points, so a 0.05% wiggle stays a wiggle.
func sparkSVG(vals []int64, w, h int) string {
	pts := sparkPoints(vals, w, h)
	if pts == "" {
		return ""
	}
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(w) + `" height="` + itoa(h) + `" viewBox="0 0 ` + itoa(w) + ` ` + itoa(h) + `"><polyline fill="none" stroke="` + coinC + `" stroke-width="1.5" points="` + pts + `"/></svg>`
	return svgImage("trend", svg)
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

// fmtPts formats a ppm difference as percentage points with two decimals.
func fmtPts(d int64) string {
	return strings.TrimSuffix(kimchi.FormatPPM(d), "%")
}

func itoa64(n int64) string { return strconv.FormatInt(n, 10) }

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
