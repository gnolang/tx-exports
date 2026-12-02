package btcgnomes

import (
	"crypto/sha256"
	"encoding/base64"
	"strconv"
)

// The art is drawn from the Bitcoin transaction that paid for the gnome: sha256(txid + "/" + token
// id) picks every trait, one byte each, so anyone can recompute a gnome from public data. The web
// app draws the same traits in 3D (web/src/lib/gnome-traits.ts uses this byte map):
//
//	0 sky, 1 hat, 2 coat, 3 skin, 4 beard, 5 ground, 6 hat lean, 7 hat pattern, 8 item, 9 moon,
//	10 eyes, 11 mushrooms, 12..29 stars.

var (
	skies   = [][2]string{{"#1d2b53", "#3b4a8a"}, {"#2a1b3d", "#6a3d7a"}, {"#0f3b3a", "#2f7a6d"}, {"#3d1f2b", "#a0524f"}, {"#10243e", "#2c5d8a"}, {"#22223b", "#4a4e69"}}
	hats    = [][2]string{{"#e63946", "#a4161a"}, {"#f4a261", "#c8691d"}, {"#3a86ff", "#1f4fb0"}, {"#2a9d8f", "#1b6b61"}, {"#9b5de5", "#6930c3"}, {"#ffb703", "#c98a00"}, {"#ef476f", "#b02e50"}, {"#43aa8b", "#2b7a62"}}
	coats   = [][2]string{{"#457b9d", "#2f5a75"}, {"#6a994e", "#4a7034"}, {"#bc6c25", "#8a4d18"}, {"#7b2cbf", "#57208a"}, {"#c1121f", "#8c0d16"}, {"#2b9348", "#1d6b33"}}
	skins   = []string{"#f6d5b8", "#eab894", "#d49a6a", "#a8714a", "#7b4f32"}
	beards  = [][2]string{{"#ffffff", "#d9dde3"}, {"#f1ece2", "#cfc6b4"}, {"#e9c46a", "#c9a043"}, {"#bdbdbd", "#9a9a9a"}, {"#d4a373", "#b07f4f"}}
	grounds = [][2]string{{"#2d6a4f", "#1b4332"}, {"#386641", "#264d2e"}, {"#3a5a40", "#283e2c"}, {"#52796f", "#354f52"}}
)

func svg(tid, paidTx string) string {
	h := sha256.Sum256([]byte(paidTx + "/" + tid))
	b := h[:]
	at := func(i, n int) int { return int(b[i]) % n }
	sky, hat, coat := skies[at(0, len(skies))], hats[at(1, len(hats))], coats[at(2, len(coats))]
	skin, beard, ground := skins[at(3, len(skins))], beards[at(4, len(beards))], grounds[at(5, len(grounds))]
	lean := -1
	if b[6]%2 == 1 {
		lean = 1
	}
	pattern, item, eyes, shrooms := at(7, 4), at(8, 6), at(10, 3), at(11, 3)

	s := `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" width="200" height="200"><defs>` +
		`<linearGradient id="sk" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="` + sky[0] + `"/><stop offset="1" stop-color="` + sky[1] + `"/></linearGradient>` +
		`<linearGradient id="ht" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="` + hat[0] + `"/><stop offset="1" stop-color="` + hat[1] + `"/></linearGradient>` +
		`<linearGradient id="ct" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="` + coat[0] + `"/><stop offset="1" stop-color="` + coat[1] + `"/></linearGradient>` +
		`<linearGradient id="bd" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="` + beard[0] + `"/><stop offset="1" stop-color="` + beard[1] + `"/></linearGradient>` +
		`<radialGradient id="ns" cx="0.35" cy="0.35" r="0.7"><stop offset="0" stop-color="#ffb4a2"/><stop offset="1" stop-color="#e07a5f"/></radialGradient>` +
		`<radialGradient id="gl" cx="0.5" cy="0.5" r="0.5"><stop offset="0" stop-color="#ffe066" stop-opacity="0.75"/><stop offset="1" stop-color="#ffe066" stop-opacity="0"/></radialGradient>` +
		`</defs><rect width="200" height="200" rx="18" fill="url(#sk)"/>`
	for i := 0; i < 9; i++ { // stars
		x, y := 10+int(b[12+i])%180, 8+int(b[21+i])%70
		r := "1"
		if b[12+i]%3 == 0 {
			r = "1.6"
		}
		s += `<circle cx="` + itoa(x) + `" cy="` + itoa(y) + `" r="` + r + `" fill="#fff" opacity="0.` + itoa(5+int(b[13+i])%5) + `"/>`
	}
	if b[9]%3 == 0 { // a crescent moon
		s += `<circle cx="160" cy="34" r="13" fill="#fdf0c4"/><circle cx="166" cy="30" r="12" fill="` + sky[0] + `"/>`
	}
	s += `<path d="M0 150 Q50 136 100 146 T200 142 V200 H0 Z" fill="` + ground[0] + `"/><path d="M0 170 Q60 160 120 170 T200 166 V200 H0 Z" fill="` + ground[1] + `"/>`
	if shrooms > 0 {
		s += `<rect x="24" y="158" width="5" height="10" rx="2" fill="#f1e3c8"/><path d="M18 160 Q26.5 146 35 160 Z" fill="#d62828"/><circle cx="23" cy="155" r="1.5" fill="#fff"/><circle cx="29" cy="154" r="1.2" fill="#fff"/>`
	}
	if shrooms == 2 {
		s += `<rect x="170" y="160" width="4" height="8" rx="2" fill="#f1e3c8"/><path d="M165 162 Q172 151 179 162 Z" fill="#d62828"/><circle cx="170" cy="158" r="1.1" fill="#fff"/>`
	}
	if item == 0 || item == 5 { // a lantern or candle glows
		s += `<circle cx="150" cy="140" r="30" fill="url(#gl)"/>`
	}
	s += `<ellipse cx="100" cy="182" rx="46" ry="7" fill="#000" opacity="0.3"/>` +
		`<ellipse cx="84" cy="176" rx="15" ry="8" fill="#3d2b1f"/><ellipse cx="116" cy="176" rx="15" ry="8" fill="#3d2b1f"/>` +
		`<path d="M66 172 Q64 128 82 116 L118 116 Q136 128 134 172 Q100 180 66 172 Z" fill="url(#ct)"/>` +
		`<rect x="66" y="150" width="68" height="8" fill="#2b1d14" opacity="0.75"/><rect x="94" y="148" width="12" height="12" rx="2" fill="none" stroke="#ffd166" stroke-width="2.5"/>` +
		`<path d="M72 124 Q56 136 60 150" stroke="url(#ct)" stroke-width="13" fill="none" stroke-linecap="round"/><circle cx="60" cy="152" r="7" fill="` + hat[1] + `"/>` +
		`<path d="M128 124 Q144 132 146 142" stroke="url(#ct)" stroke-width="13" fill="none" stroke-linecap="round"/><circle cx="147" cy="144" r="7" fill="` + hat[1] + `"/>` +
		`<ellipse cx="100" cy="98" rx="27" ry="25" fill="` + skin + `"/>` +
		`<circle cx="80" cy="102" r="6" fill="#ff8fa3" opacity="0.45"/><circle cx="120" cy="102" r="6" fill="#ff8fa3" opacity="0.45"/>` +
		`<path d="M72 100 Q70 132 84 146 Q90 152 96 146 Q100 154 104 146 Q110 152 116 146 Q130 132 128 100 Q122 116 100 118 Q78 116 72 100 Z" fill="url(#bd)"/>` +
		`<path d="M86 116 Q93 122 100 118 Q107 122 114 116 Q108 126 100 124 Q92 126 86 116 Z" fill="` + beard[1] + `"/>`
	switch eyes {
	case 0:
		s += `<circle cx="89" cy="94" r="3.6" fill="#1b1b1b"/><circle cx="111" cy="94" r="3.6" fill="#1b1b1b"/><circle cx="90.2" cy="92.8" r="1.2" fill="#fff"/><circle cx="112.2" cy="92.8" r="1.2" fill="#fff"/>`
	case 1:
		s += `<path d="M84 95 q5 -6 10 0 M106 95 q5 -6 10 0" stroke="#1b1b1b" stroke-width="2.6" fill="none" stroke-linecap="round"/>`
	default:
		s += `<path d="M84 94 q5 4 10 0 M106 94 q5 4 10 0" stroke="#1b1b1b" stroke-width="2.6" fill="none" stroke-linecap="round"/>`
	}
	s += `<ellipse cx="100" cy="106" rx="9" ry="8" fill="url(#ns)"/><ellipse cx="97" cy="103" rx="2.5" ry="2" fill="#fff" opacity="0.5"/>`
	tip := 100 + lean*34
	s += `<path d="M68 84 Q74 50 92 32 Q100 22 ` + itoa(100+lean*14) + ` 18 Q` + itoa(tip) + ` 22 ` + itoa(tip) + ` 40 Q` + itoa(100+lean*22) + ` 30 ` + itoa(100+lean*10) + ` 36 Q124 54 132 84 Z" fill="url(#ht)"/>`
	switch pattern {
	case 1:
		s += `<path d="M74 66 Q100 58 126 66 L128 74 Q100 66 72 74 Z" fill="#fff" opacity="0.85"/>`
	case 2:
		s += `<g fill="#fff" opacity="0.85"><circle cx="88" cy="60" r="3"/><circle cx="108" cy="50" r="2.5"/><circle cx="114" cy="70" r="3"/><circle cx="96" cy="42" r="2"/></g>`
	case 3:
		s += `<path d="M100 54 l3.5 7 7.5 1 -5.5 5 1.5 7.5 -7 -3.5 -7 3.5 1.5 -7.5 -5.5 -5 7.5 -1 z" fill="#ffd166"/>`
	}
	s += `<circle cx="` + itoa(tip) + `" cy="42" r="5" fill="#fff"/>` +
		`<path d="M64 84 Q100 74 136 84 Q138 92 132 92 Q100 84 68 92 Q62 92 64 84 Z" fill="` + hat[1] + `"/>`
	switch item {
	case 0: // a lantern
		s += `<line x1="147" y1="136" x2="147" y2="142" stroke="#3d2b1f" stroke-width="2"/><rect x="139" y="142" width="16" height="22" rx="4" fill="#ffd166" stroke="#3d2b1f" stroke-width="2.5"/><rect x="143" y="147" width="8" height="12" rx="2" fill="#fff3b0"/>`
	case 1: // a mug of ale
		s += `<rect x="140" y="138" width="18" height="22" rx="3" fill="#e9a03b"/><rect x="140" y="134" width="18" height="7" rx="3.5" fill="#fffaf0"/><path d="M158 144 q8 0 8 7 q0 7 -8 7" stroke="#e9a03b" stroke-width="4" fill="none"/>`
	case 2: // a pickaxe, for mining
		s += `<line x1="150" y1="112" x2="146" y2="170" stroke="#7f5539" stroke-width="5" stroke-linecap="round"/><path d="M132 118 Q150 102 168 114" stroke="#adb5bd" stroke-width="6" fill="none" stroke-linecap="round"/>`
	case 3: // a bitcoin
		s += `<circle cx="150" cy="146" r="13" fill="#f7931a" stroke="#c46f0c" stroke-width="2"/><text x="150" y="151.5" font-size="15" font-family="Arial,sans-serif" font-weight="700" text-anchor="middle" fill="#fff">&#8383;</text>`
	case 4: // a mushroom
		s += `<rect x="146" y="140" width="6" height="16" rx="2" fill="#f1e3c8"/><path d="M138 143 Q149 124 160 143 Z" fill="#d62828"/><circle cx="145" cy="136" r="2" fill="#fff"/><circle cx="153" cy="137" r="1.6" fill="#fff"/>`
	default: // a candle
		s += `<rect x="143" y="132" width="9" height="20" rx="2" fill="#fefae0"/><path d="M147.5 124 q4 5 0 8 q-4 -3 0 -8 z" fill="#ffb703"/><ellipse cx="147.5" cy="153" rx="9" ry="3" fill="#bc6c25"/>`
	}
	s += `<text x="12" y="192" font-size="11" font-family="ui-monospace,monospace" fill="#fff" opacity="0.75">#` + tid + `</text>`
	return s + `</svg>`
}

// imageURI is the gnome as a data URI, which gnoweb renders in Markdown images.
func imageURI(tid, paidTx string) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg(tid, paidTx)))
}

func itoa(n int) string { return strconv.Itoa(n) }
