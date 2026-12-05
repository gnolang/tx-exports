package heistkit

import (
	"crypto/sha256"
	"encoding/base64"
	"strconv"
	"strings"
)

// waxColors gives each cask its own wax: base, shadow.
var waxColors = [][2]string{
	{"#8b2323", "#4a1010"}, // oxblood
	{"#a8662b", "#5c3412"}, // amber
	{"#2f6f62", "#163a33"}, // verdigris
	{"#6b3a6e", "#351c37"}, // plum
	{"#9c7a2a", "#4f3d12"}, // brass
	{"#3c4f7a", "#1c263d"}, // ink
	{"#7a2e4c", "#3d1626"}, // claret
	{"#4d5a2b", "#262d14"}, // moss
}

var numerals = []string{"O", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X"}

// Numeral renders a level number as a Roman numeral (0 is "O").
func Numeral(n int) string {
	if n >= 0 && n < len(numerals) {
		return numerals[n]
	}
	return strconv.Itoa(n)
}

// Seal returns a wax-seal SVG unique to (level, player). Deterministic: the same
// inputs always give the same bytes, so the chain and the web client agree.
func Seal(level int, slug string, player address) string {
	h := sha256.Sum256([]byte(slug + "|" + player.String()))
	wax := waxColors[((level%len(waxColors))+len(waxColors))%len(waxColors)]

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120" width="120" height="120">`)
	// The wobbly wax blob: 24 points, radius jittered by the hash.
	b.WriteString(`<polygon fill="` + wax[0] + `" stroke="` + wax[1] + `" stroke-width="2" points="`)
	for i := 0; i < 24; i++ {
		r := 46 + int(h[i]%7)
		x, y := polar(60, 60, r, i*15)
		b.WriteString(strconv.Itoa(x) + "," + strconv.Itoa(y) + " ")
	}
	b.WriteString(`"/>`)
	b.WriteString(`<circle cx="60" cy="60" r="35" fill="none" stroke="` + wax[1] + `" stroke-width="3"/>`)
	b.WriteString(`<circle cx="60" cy="60" r="29" fill="none" stroke="` + wax[1] + `" stroke-width="1" stroke-dasharray="2 3"/>`)
	// The player's mark: 12 studs on the ring, set or empty by hash bits.
	for i := 0; i < 12; i++ {
		x, y := polar(60, 60, 41, i*30)
		fill := "none"
		if h[24+i/8]>>(uint(i)%8)&1 == 1 {
			fill = wax[1]
		}
		b.WriteString(`<circle cx="` + strconv.Itoa(x) + `" cy="` + strconv.Itoa(y) + `" r="2.5" fill="` + fill + `" stroke="` + wax[1] + `"/>`)
	}
	b.WriteString(`<text x="60" y="70" text-anchor="middle" font-family="Georgia,serif" font-size="28" font-weight="bold" fill="` + wax[1] + `">` + Numeral(level) + `</text>`)
	b.WriteString(`<ellipse cx="44" cy="38" rx="14" ry="6" fill="#ffffff" fill-opacity="0.14" transform="rotate(-30 44 38)"/>`)
	b.WriteString(`</svg>`)
	return b.String()
}

// CellarMap draws one cask per level; lit casks have been tapped by the player.
func CellarMap(labels []string, lit []bool) string {
	n := len(labels)
	w := 40 + n*92
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ` + strconv.Itoa(w) + ` 200" width="` + strconv.Itoa(w) + `" height="200">`)
	b.WriteString(`<defs><radialGradient id="g"><stop offset="0" stop-color="#e8b04a" stop-opacity="0.75"/><stop offset="1" stop-color="#e8b04a" stop-opacity="0"/></radialGradient></defs>`)
	b.WriteString(`<rect width="100%" height="100%" fill="#0c0a08"/>`)
	b.WriteString(`<rect y="150" width="100%" height="10" fill="#2a1f16"/>`)
	for i := 0; i < n; i++ {
		x := 30 + i*92
		cx := strconv.Itoa(x + 36)
		on := i < len(lit) && lit[i]
		body, hoop := "#3a2a1c", "#1a1410"
		if on {
			body, hoop = "#7a5230", "#c9a45a"
			b.WriteString(`<circle cx="` + cx + `" cy="95" r="58" fill="url(#g)"/>`)
		}
		xs := strconv.Itoa(x)
		b.WriteString(`<rect x="` + xs + `" y="50" width="72" height="96" rx="22" fill="` + body + `" stroke="` + hoop + `" stroke-width="2"/>`)
		for _, y := range []string{"66", "98", "130"} {
			b.WriteString(`<line x1="` + strconv.Itoa(x+4) + `" y1="` + y + `" x2="` + strconv.Itoa(x+68) + `" y2="` + y + `" stroke="` + hoop + `" stroke-width="4"/>`)
		}
		b.WriteString(`<text x="` + cx + `" y="104" text-anchor="middle" font-family="Georgia,serif" font-size="18" fill="#f1e6cf">` + Numeral(i) + `</text>`)
		b.WriteString(`<text x="` + cx + `" y="180" text-anchor="middle" font-family="Georgia,serif" font-size="11" fill="#c9b796">` + xmlEscape(labels[i]) + `</text>`)
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// Image embeds an SVG as a markdown image (gnoweb allows data:image/svg+xml).
func Image(alt, svg string) string {
	return "![" + Text(alt) + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

// polar returns the integer point at radius r and angle deg around (cx, cy),
// using a 15-degree lookup table so the output is exact and platform-free.
func polar(cx, cy, r, deg int) (int, int) {
	// sin(k*15°) * 1000 for k = 0..23
	sin := [24]int{0, 259, 500, 707, 866, 966, 1000, 966, 866, 707, 500, 259, 0, -259, -500, -707, -866, -966, -1000, -966, -866, -707, -500, -259}
	k := ((deg/15)%24 + 24) % 24
	return cx + r*sin[(k+6)%24]/1000, cy + r*sin[k]/1000
}

func xmlEscape(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&apos;")
	return r.Replace(s)
}
