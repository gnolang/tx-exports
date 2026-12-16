package kimchiboard

import (
	"encoding/base64"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v2"
)

var lineColors = []string{"#e8590c", "#4c6ef5", "#0ca678", "#ae3ec9"} // aligned with assets

const (
	chartW    = 720
	chartH    = 280
	padLeft   = 56
	padRight  = 16
	padTop    = 34
	padBottom = 30
)

// chartSVG draws the Upbit premium of every coin over the given rounds, plus
// the USDT premium as a dashed line, as a markdown image gnoweb can show.
func chartSVG(series []*Round) string {
	if len(series) < 2 {
		return ""
	}
	// the chart clamps to -100%..+1000%: a wildly wrong round still draws,
	// and the gridline loop below stays short
	clamp := func(v int64) int64 { return min64(max64(v, -1_000_000), 10_000_000) }
	// the axis fits the data (it does not start at zero), so small moves
	// around a 2% premium stay visible
	lo, hi := clamp(series[0].USDTPPM), clamp(series[0].USDTPPM)
	for _, s := range series {
		for _, v := range s.UpbitPPM {
			lo, hi = min64(lo, clamp(v)), max64(hi, clamp(v))
		}
		lo, hi = min64(lo, clamp(s.USDTPPM)), max64(hi, clamp(s.USDTPPM))
	}
	// gridline step: 0.25%, 0.5%, 1%, 2.5%, 5%, 10%, ... until at most
	// eight steps cover the range
	step := int64(2_500)
	for k := 0; (hi-lo)/step > 8; k++ {
		if k%3 == 2 {
			step = step * 5 / 2
		} else {
			step *= 2
		}
	}
	lo = floorTo(lo-1, step)
	hi = floorTo(hi, step) + step
	plotW := chartW - padLeft - padRight
	plotH := chartH - padTop - padBottom
	x := func(i int) int { return padLeft + i*plotW/(len(series)-1) }
	y := func(v int64) int {
		n, _ := kimchi.MulDiv(uint64(hi)-uint64(v), uint64(plotH), uint64(hi)-uint64(lo))
		return padTop + int(n)
	}

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(chartW) + `" height="` + itoa(chartH) + `" ` + fontSV + ` font-size="12">`)
	b.WriteString(`<rect width="100%" height="100%" fill="#ffffff"/>`)
	// gridlines, labels on the left
	for g := lo; g <= hi; g += step {
		stroke := "#e9ecef"
		if g == 0 {
			stroke = "#adb5bd"
		}
		b.WriteString(`<line x1="` + itoa(padLeft) + `" x2="` + itoa(chartW-padRight) + `" y1="` + itoa(y(g)) + `" y2="` + itoa(y(g)) + `" stroke="` + stroke + `"/>`)
		b.WriteString(`<text x="` + itoa(padLeft-6) + `" y="` + itoa(y(g)+4) + `" text-anchor="end" fill="` + muteC + `">` + kimchi.FormatPPM(g) + `</text>`)
	}
	// lines
	for i := range assets {
		b.WriteString(`<polyline fill="none" stroke-width="2" stroke="` + lineColors[i] + `" points="`)
		for k, s := range series {
			b.WriteString(itoa(x(k)) + "," + itoa(y(clamp(s.UpbitPPM[i]))) + " ")
		}
		b.WriteString(`"/>`)
	}
	b.WriteString(`<polyline fill="none" stroke-width="2" stroke="#495057" stroke-dasharray="5 4" points="`)
	for k, s := range series {
		b.WriteString(itoa(x(k)) + "," + itoa(y(clamp(s.USDTPPM))) + " ")
	}
	b.WriteString(`"/>`)
	// legend
	lx := padLeft
	for i, sym := range assets {
		b.WriteString(`<rect x="` + itoa(lx) + `" y="10" width="14" height="4" fill="` + lineColors[i] + `"/>`)
		b.WriteString(`<text x="` + itoa(lx+18) + `" y="16" fill="` + bodyC + `">` + sym + `</text>`)
		lx += 60
	}
	b.WriteString(`<line x1="` + itoa(lx) + `" x2="` + itoa(lx+14) + `" y1="12" y2="12" stroke="#495057" stroke-width="2" stroke-dasharray="5 4"/>`)
	b.WriteString(`<text x="` + itoa(lx+18) + `" y="16" fill="` + bodyC + `">USDT (the dollar itself)</text>`)
	// time axis: first and last round, KST
	first := time.Unix(series[0].Updated, 0).UTC().Add(9 * time.Hour).Format("01-02 15:04")
	last := time.Unix(series[len(series)-1].Updated, 0).UTC().Add(9 * time.Hour).Format("01-02 15:04")
	b.WriteString(`<text x="` + itoa(padLeft) + `" y="` + itoa(chartH-10) + `" fill="` + muteC + `">` + first + ` KST</text>`)
	b.WriteString(`<text x="` + itoa(chartW-padRight) + `" y="` + itoa(chartH-10) + `" text-anchor="end" fill="` + muteC + `">` + last + ` KST</text>`)
	b.WriteString(`</svg>`)
	return "![Upbit premium by round](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(b.String())) + ")"
}

func itoa(n int) string { return strconv.Itoa(n) }

func min64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}

func max64(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}

// floorTo rounds v down to a multiple of step (step > 0), also for negatives.
func floorTo(v, step int64) int64 {
	q := v / step
	if v%step != 0 && v < 0 {
		q--
	}
	return q * step
}
