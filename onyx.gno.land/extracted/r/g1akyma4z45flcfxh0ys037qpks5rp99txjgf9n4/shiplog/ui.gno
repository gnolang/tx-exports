package shiplog

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// stat is one number shown in a banner or a stat strip.
type stat struct {
	value string
	label string
}

// svgImage wraps SVG markup as a markdown image.
func svgImage(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

// renderHero draws the home page banner: the name, the pitch and live totals.
// It has its own dark background, so it looks the same in light and dark mode.
func renderHero(stats []stat) string {
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="960" height="230" viewBox="0 0 960 230">`)
	b.WriteString(`<defs>`)
	b.WriteString(`<linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#1d140b"/><stop offset=".55" stop-color="#2a1a0c"/><stop offset="1" stop-color="#4a2a0d"/></linearGradient>`)
	b.WriteString(`<radialGradient id="glow" cx=".85" cy=".1" r=".6"><stop offset="0" stop-color="#f7a531" stop-opacity=".45"/><stop offset="1" stop-color="#f7a531" stop-opacity="0"/></radialGradient>`)
	b.WriteString(`<linearGradient id="gold" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#ffd58a"/><stop offset="1" stop-color="#f19a2a"/></linearGradient>`)
	b.WriteString(`</defs>`)
	b.WriteString(`<rect width="960" height="230" rx="18" fill="url(#bg)"/>`)
	b.WriteString(`<rect width="960" height="230" rx="18" fill="url(#glow)"/>`)
	// Waves along the bottom.
	b.WriteString(`<path d="M0 196 C 120 178, 240 214, 360 196 S 600 178, 720 196 S 900 214, 960 192 L960 212 Q960 230 942 230 L18 230 Q0 230 0 212 Z" fill="#f7a531" fill-opacity=".10"/>`)
	b.WriteString(`<path d="M0 210 C 140 196, 260 226, 400 210 S 660 194, 800 210 S 920 222, 960 206 L960 212 Q960 230 942 230 L18 230 Q0 230 0 212 Z" fill="#f7a531" fill-opacity=".14"/>`)
	// Title and pitch.
	b.WriteString(`<g font-family="Inter,ui-sans-serif,system-ui,-apple-system,Segoe UI,sans-serif">`)
	b.WriteString(`<text x="44" y="64" font-size="13" font-weight="600" letter-spacing="3" fill="#f7c873">ON-CHAIN CHANGELOG · GNO.LAND</text>`)
	b.WriteString(`<text x="42" y="118" font-size="54" font-weight="800" fill="url(#gold)">Shiplog</text>`)
	b.WriteString(`<text x="44" y="152" font-size="17" fill="#e8dccb">Ship in public. Every release on-chain, every streak earned.</text>`)

	// Stats on the right, two columns by two rows.
	for i, s := range stats {
		if i >= 4 {
			break
		}
		x := 612 + (i%2)*170
		y := 70 + (i/2)*76
		b.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y-34) + `" width="152" height="62" rx="12" fill="#ffffff" fill-opacity=".06" stroke="#f7c873" stroke-opacity=".18"/>`)
		b.WriteString(`<text x="` + strconv.Itoa(x+16) + `" y="` + strconv.Itoa(y) + `" font-size="26" font-weight="700" fill="#ffffff">` + xmlEscape(s.value) + `</text>`)
		b.WriteString(`<text x="` + strconv.Itoa(x+16) + `" y="` + strconv.Itoa(y+19) + `" font-size="12" fill="#c9b79f">` + xmlEscape(s.label) + `</text>`)
	}
	b.WriteString(`</g></svg>`)

	alt := "Shiplog"
	for _, s := range stats {
		alt += ", " + s.value + " " + s.label
	}
	return svgImage(alt, b.String())
}

// renderStats draws a row of stat tiles. The tiles are translucent, so they
// work on light and dark themes.
func renderStats(stats []stat) string {
	const tileW, tileH, gap = 170, 74, 12
	n := len(stats)
	width := n*tileW + (n-1)*gap
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + strconv.Itoa(width) + `" height="` + strconv.Itoa(tileH) +
		`" viewBox="0 0 ` + strconv.Itoa(width) + ` ` + strconv.Itoa(tileH) + `">`)
	b.WriteString(`<g font-family="Inter,ui-sans-serif,system-ui,-apple-system,Segoe UI,sans-serif">`)
	alt := ""
	for i, s := range stats {
		x := i * (tileW + gap)
		b.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="0" width="` + strconv.Itoa(tileW) + `" height="` + strconv.Itoa(tileH) +
			`" rx="12" fill="#a8987f" fill-opacity=".12" stroke="#a8987f" stroke-opacity=".28"/>`)
		b.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="14" width="3" height="46" rx="1.5" fill="#e9a23b"/>`)
		b.WriteString(`<text x="` + strconv.Itoa(x+18) + `" y="38" font-size="26" font-weight="700" fill="#e9a23b">` + xmlEscape(s.value) + `</text>`)
		b.WriteString(`<text x="` + strconv.Itoa(x+18) + `" y="58" font-size="12" fill="#8a7a66">` + xmlEscape(s.label) + `</text>`)
		if alt != "" {
			alt += ", "
		}
		alt += s.value + " " + s.label
	}
	b.WriteString(`</g></svg>`)
	return svgImage(alt, b.String())
}

// xmlEscape makes text safe inside SVG markup.
func xmlEscape(s string) string {
	var b strings.Builder
	for _, c := range s {
		switch c {
		case '&':
			b.WriteString("&amp;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '"':
			b.WriteString("&quot;")
		case '\'':
			b.WriteString("&#39;")
		default:
			b.WriteRune(c)
		}
	}
	return b.String()
}
