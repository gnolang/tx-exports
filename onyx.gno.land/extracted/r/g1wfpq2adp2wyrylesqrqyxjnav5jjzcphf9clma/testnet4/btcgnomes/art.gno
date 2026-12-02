package btcgnomes

import (
	"crypto/sha256"
	"encoding/base64"
	"strconv"
)

// The art is drawn from the Bitcoin transaction that paid for the gnome: its txid and the token
// id, hashed, pick every trait. Anyone can recompute a gnome from public data.

var (
	skies  = []string{"#1b2a4a", "#2d1b4a", "#123c3a", "#3a1f1f", "#0f2b3d", "#2b2b38"}
	hats   = []string{"#d63a2f", "#e8862a", "#2f7bd6", "#2fa66b", "#8b3fd1", "#d6b02f", "#d1457f", "#e05a1c"}
	coats  = []string{"#3b6ea5", "#5a8f3e", "#8a4b2a", "#6b4fa3", "#a0473f", "#2f6f6f"}
	skins  = []string{"#f2c9a5", "#e0a878", "#c68654", "#8d5a3b"}
	beards = []string{"#f4f1ea", "#d9d4c7", "#b8a48a", "#e7c07a", "#9a9a9a"}
)

func svg(tid, paidTx string) string {
	h := sha256.Sum256([]byte(paidTx + "/" + tid))
	b := h[:]
	pick := func(i int, list []string) string { return list[int(b[i])%len(list)] }
	sky, hat, coat, skin, beard := pick(0, skies), pick(1, hats), pick(2, coats), pick(3, skins), pick(4, beards)
	tilt := []string{"-7", "0", "6"}[int(b[5])%3]

	s := `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" width="200" height="200">`
	s += `<rect width="200" height="200" rx="16" fill="` + sky + `"/>`
	for i := 0; i < 7; i++ { // stars
		x, y := 12+int(b[6+i])%176, 10+int(b[13+i])%70
		s += `<circle cx="` + itoa(x) + `" cy="` + itoa(y) + `" r="` + itoa(1+int(b[20+i])%2) + `" fill="#fff" opacity="0.7"/>`
	}
	s += `<ellipse cx="100" cy="186" rx="78" ry="14" fill="#000" opacity="0.25"/>`
	s += `<rect x="62" y="118" width="76" height="66" rx="24" fill="` + coat + `"/>`             // body
	s += `<rect x="62" y="150" width="76" height="8" fill="#2a1d12" opacity="0.6"/>`               // belt
	s += `<rect x="94" y="149" width="12" height="10" rx="2" fill="#d6b02f"/>`                     // buckle
	s += `<circle cx="100" cy="100" r="28" fill="` + skin + `"/>`                                    // face
	s += `<path d="M70 104 Q100 168 130 104 Q118 122 100 122 Q82 122 70 104 Z" fill="` + beard + `"/>` // beard
	s += `<g transform="rotate(` + tilt + ` 100 80)"><path d="M66 86 Q100 -6 134 86 Z" fill="` + hat + `"/>`
	s += `<rect x="64" y="80" width="72" height="10" rx="5" fill="#000" opacity="0.18"/></g>`
	if b[27]%3 == 0 {
		s += `<path d="M84 96 q4 -4 8 0 M108 96 q4 -4 8 0" stroke="#2a1d12" stroke-width="2.5" fill="none" stroke-linecap="round"/>` // happy eyes
	} else {
		s += `<circle cx="88" cy="96" r="3.4" fill="#2a1d12"/><circle cx="112" cy="96" r="3.4" fill="#2a1d12"/>`
	}
	s += `<circle cx="100" cy="106" r="6" fill="#e58f7a"/>` // nose
	switch b[28] % 4 {
	case 0: // a lantern
		s += `<line x1="150" y1="118" x2="150" y2="132" stroke="#2a1d12" stroke-width="2"/><rect x="141" y="132" width="18" height="24" rx="4" fill="#f7c948"/><rect x="141" y="132" width="18" height="24" rx="4" fill="none" stroke="#2a1d12" stroke-width="2"/>`
	case 1: // a mug of ale
		s += `<rect x="140" y="134" width="20" height="24" rx="3" fill="#e8a33a"/><rect x="140" y="130" width="20" height="7" rx="3" fill="#fff8e7"/><path d="M160 140 q9 0 9 8 q0 8 -9 8" stroke="#e8a33a" stroke-width="4" fill="none"/>`
	case 2: // a pickaxe, for mining
		s += `<line x1="150" y1="112" x2="150" y2="170" stroke="#7a4b26" stroke-width="5" stroke-linecap="round"/><path d="M134 116 Q150 104 166 116" stroke="#9aa3ad" stroke-width="6" fill="none" stroke-linecap="round"/>`
	default: // an orange coin
		s += `<circle cx="150" cy="146" r="12" fill="#f7931a"/><text x="150" y="151" font-size="14" font-family="sans-serif" font-weight="700" text-anchor="middle" fill="#fff">B</text>`
	}
	s += `<text x="14" y="190" font-size="12" font-family="monospace" fill="#fff" opacity="0.8">#` + tid + `</text>`
	return s + `</svg>`
}

// imageURI is the gnome as a data URI, which gnoweb renders in Markdown images.
func imageURI(tid, paidTx string) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg(tid, paidTx)))
}

func itoa(n int) string { return strconv.Itoa(n) }
