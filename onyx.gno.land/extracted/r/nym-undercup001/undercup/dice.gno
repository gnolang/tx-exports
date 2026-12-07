package undercup

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// The realm draws its own dice: small SVG images inlined into the markdown
// as data URIs, so gnoweb shows them with no frontend at all.

const (
	dieSize = 28
	dieGap  = 6
)

// pip centres for each face, on a 28 by 28 die.
var pips = [7][][2]int{
	{},
	{{14, 14}},
	{{8, 8}, {20, 20}},
	{{8, 8}, {14, 14}, {20, 20}},
	{{8, 8}, {20, 8}, {8, 20}, {20, 20}},
	{{8, 8}, {20, 8}, {14, 14}, {8, 20}, {20, 20}},
	{{8, 8}, {20, 8}, {8, 14}, {20, 14}, {8, 20}, {20, 20}},
}

func svgImage(alt string, width int, body string) string {
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="` + strconv.Itoa(width) + `" height="` + strconv.Itoa(dieSize) +
		`" viewBox="0 0 ` + strconv.Itoa(width) + ` ` + strconv.Itoa(dieSize) + `">` + body + `</svg>`
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func rowWidth(n int) int {
	if n <= 0 {
		return 1
	}
	return n*(dieSize+dieGap) - dieGap
}

func dieBody(x, face int, counted bool) string {
	fill, pip := "#fbf7ee", "#2b2118"
	if counted {
		fill = "#f2b544"
	}
	var sb strings.Builder
	sb.WriteString(`<g transform="translate(` + strconv.Itoa(x) + `,0)"><rect x="1" y="1" width="26" height="26" rx="6" fill="` +
		fill + `" stroke="#2b2118" stroke-width="1.5"/>`)
	for _, p := range pips[face] {
		sb.WriteString(`<circle cx="` + strconv.Itoa(p[0]) + `" cy="` + strconv.Itoa(p[1]) + `" r="2.6" fill="` + pip + `"/>`)
	}
	sb.WriteString(`</g>`)
	return sb.String()
}

// diceImage draws a hand. If face is 1 to 6, the dice that count toward a
// bid on that face (the face itself, and 1s when face is not 1) are gold.
func diceImage(hand []int, face int) string {
	var sb strings.Builder
	alt := make([]string, len(hand))
	for i, d := range hand {
		counted := face >= 1 && (d == face || (d == 1 && face != 1))
		sb.WriteString(dieBody(i*(dieSize+dieGap), d, counted))
		alt[i] = strconv.Itoa(d)
	}
	return svgImage("dice "+strings.Join(alt, " "), rowWidth(len(hand)), sb.String())
}

// cupImage draws n dice still hidden under a cup.
func cupImage(n int) string {
	if n <= 0 {
		return "—"
	}
	var sb strings.Builder
	for i := 0; i < n; i++ {
		x := strconv.Itoa(i * (dieSize + dieGap))
		sb.WriteString(`<g transform="translate(` + x + `,0)"><rect x="1" y="1" width="26" height="26" rx="6" fill="#3a2f27" stroke="#2b2118" stroke-width="1.5"/>` +
			`<text x="14" y="19" font-family="sans-serif" font-size="14" font-weight="700" text-anchor="middle" fill="#c9b9a6">?</text></g>`)
	}
	return svgImage(strconv.Itoa(n)+" hidden dice", rowWidth(n), sb.String())
}

// faceImage draws a single die, for bids.
func faceImage(face int) string {
	return svgImage(strconv.Itoa(face)+"s", dieSize, dieBody(0, face, false))
}
