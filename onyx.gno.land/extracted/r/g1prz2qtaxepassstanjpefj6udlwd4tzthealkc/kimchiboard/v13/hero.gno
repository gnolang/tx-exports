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
// no decoration; every number comes from a confirmed round. The neutrals
// and the green follow an exchange's public design notes (Kraken's text,
// grey and divider colours, without its brand purple); colour only marks a
// state (up, down, a round's health), numbers use tabular figures.

const (
	inkC   = "#101114"
	bodyC  = "#484b5e"
	muteC  = "#686b82"
	lineC  = "#dedee5"
	upC    = "#149e61"
	downC  = "#d4342c"
	amberC = "#c77700"
	fontSV = `font-family="Inter,'IBM Plex Sans',Helvetica,Arial,sans-serif" style="font-variant-numeric:tabular-nums"`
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
	const w, h = 900, 176
	total := rd.UpbitPPM[0]
	dollar := rd.USDTPPM
	own, _ := coinPremium(rd, 0, VenueUpbit)
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="900" height="176" viewBox="0 0 900 176" ` + fontSV + `>`)
	// left: the number
	b.WriteString(text(0, 22, 14, "600", inkC, "", "Bitcoin kimchi premium"))
	b.WriteString(text(172, 22, 14, "400", muteC, "", "Upbit against abroad"))
	b.WriteString(text(-3, 84, 56, "600", inkC, "", kimchi.FormatPPM(total)))
	if prev != nil {
		d := total - prev.UpbitPPM[0]
		color := upC
		if d < 0 {
			color = downC
		} else if d == 0 {
			color = muteC
		}
		// after the big number, however many characters it has (about 33px each at 56px)
		x := len(kimchi.FormatPPM(total))*30 + 16
		b.WriteString(text(x, 84, 17, "600", color, "", fmtPts(d)+" pts"))
		b.WriteString(text(x+88, 84, 14, "400", muteC, "", "since last round"))
	}
	dot := upC
	if !live {
		dot = amberC
	}
	// the round's state and the split sit on the baselines of the third and
	// fourth rows on the right
	// state is one or two lines, split at "\n"
	b.WriteString(`<circle cx="5" cy="105" r="5" fill="` + dot + `"/>`)
	lines := strings.SplitN(state, "\n", 2)
	b.WriteString(text(16, 110, 14, "400", bodyC, "", lines[0]))
	if len(lines) == 2 {
		b.WriteString(text(16, 130, 14, "400", bodyC, "", lines[1]))
	}
	b.WriteString(text(0, 154, 14, "400", bodyC, "", "Dollar part "+kimchi.FormatPPM(dollar)+", coin part "+kimchi.FormatPPM(own)))
	// right: label and value rows
	m := rd.Med[0]
	rows := [][2]string{
		{"BTC on Upbit", kimchi.FormatFixed(m.Upbit, kimchi.KRWScale, 0) + " won"},
		{"BTC abroad (median of " + itoa(rd.NUsed) + ")", "$" + kimchi.FormatFixed(m.USD, kimchi.USDScale, 2)},
		{"USD/KRW rate (median of " + itoa(rd.NUsed) + ")", kimchi.FormatFixed(rd.FX, kimchi.FXScale, 2)},
		{"USDT on Upbit", kimchi.FormatFixed(rd.USDT, kimchi.KRWScale, 2) + " won"},
	}
	for i, r := range rows {
		y := 22 + i*44
		b.WriteString(text(480, y, 14, "400", muteC, "", r[0]))
		b.WriteString(text(900, y, 14, "400", inkC, "end", r[1]))
		b.WriteString(`<line x1="480" x2="900" y1="` + itoa(y+16) + `" y2="` + itoa(y+16) + `" stroke="` + lineC + `"/>`)
	}
	b.WriteString(`</svg>`)
	return svgImage("Bitcoin's kimchi premium on Upbit, split into the dollar and the coin", b.String())
}

// roundCounts sorts the last n rounds up to now: confirmed with three or
// more reports used, confirmed by two agreeing reports, reports that did not
// agree, too few reports, and rounds no report reached. The round in
// progress is left out.
// roundCounts sorts the last n finished rounds, never counting rounds from before the first report.
func roundCounts(now int64, n int) (three, two, split, few, none, total int) {
	thisRound := now / RoundSeconds
	for k := 1; k <= n; k++ {
		if firstRound == 0 || thisRound-int64(k) < firstRound {
			break
		}
		total++
		rd, ok := loadSummary(thisRound - int64(k))
		switch {
		case !ok:
			none++
		case rd.Confirmed && rd.NUsed >= 3:
			three++
		case rd.Confirmed:
			two++
		case rd.NUsed < quorum:
			few++
		default:
			split++
		}
	}
	return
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
