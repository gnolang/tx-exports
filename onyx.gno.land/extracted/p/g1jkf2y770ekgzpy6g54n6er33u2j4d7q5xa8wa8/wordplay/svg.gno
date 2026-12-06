package wordplay

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Palette of the boards: dark tavern wood, wax red, candle amber.
const (
	ColorBG      = "#1e1410"
	ColorHit     = "#4f9a3c"
	ColorPresent = "#d19a1d"
	ColorMiss    = "#4a3d36"
	ColorEmpty   = "#5b4536"
	ColorPending = "#9d6bd1"
	ColorWax     = "#a3201c"
	ColorText    = "#fbf3e2"
)

const (
	tile   = 52
	gap    = 6
	margin = 14
	header = 34
)

// Board draws a 5x6 game board as SVG.
//
// guesses[i] is shown with marks[i]; a "" mark means the guess is waiting
// for a verdict (duels) and is drawn with a purple outline. With hide set,
// letters are left out so the board can be shown to people who have not
// solved the puzzle yet (colors only, like a share grid).
func Board(title string, guesses, marks []string, hide bool) string {
	w := margin*2 + WordLen*tile + (WordLen-1)*gap
	h := header + margin + MaxGuesses*tile + (MaxGuesses-1)*gap
	var b strings.Builder
	b.WriteString(svgOpen(w, h))
	b.WriteString(`<rect width="100%" height="100%" rx="14" fill="` + ColorBG + `"/>`)
	b.WriteString(`<circle cx="` + itoa(w-24) + `" cy="19" r="9" fill="` + ColorWax + `"/>`)
	b.WriteString(`<text x="` + itoa(margin) + `" y="24" font-size="15" font-weight="bold" fill="` + ColorText + `">` + XMLEscape(title) + `</text>`)
	for r := 0; r < MaxGuesses; r++ {
		for c := 0; c < WordLen; c++ {
			x := margin + c*(tile+gap)
			y := header + r*(tile+gap)
			fill, stroke, letter := "none", ColorEmpty, ""
			if r < len(guesses) {
				letter = strings.ToUpper(guesses[r][c : c+1])
				m := ""
				if r < len(marks) {
					m = marks[r]
				}
				switch {
				case m == "":
					stroke = ColorPending
				case m[c] == Hit:
					fill, stroke = ColorHit, ColorHit
				case m[c] == Present:
					fill, stroke = ColorPresent, ColorPresent
				default:
					fill, stroke = ColorMiss, ColorMiss
				}
			}
			b.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(y) + `" width="` + itoa(tile) + `" height="` + itoa(tile) +
				`" rx="6" fill="` + fill + `" stroke="` + stroke + `" stroke-width="2"/>`)
			if letter != "" && !hide {
				b.WriteString(`<text x="` + itoa(x+tile/2) + `" y="` + itoa(y+tile/2+10) +
					`" font-size="28" font-weight="bold" text-anchor="middle" fill="` + ColorText + `">` + letter + `</text>`)
			}
		}
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// MiniBoard draws a tiny, letter-free 5x6 grid of marks (a share grid as
// an image), for leaderboards.
func MiniBoard(marks []string) string {
	const cell, g, pad = 11, 2, 3
	w := pad*2 + WordLen*cell + (WordLen-1)*g
	h := pad*2 + MaxGuesses*cell + (MaxGuesses-1)*g
	var b strings.Builder
	b.WriteString(svgOpen(w, h))
	b.WriteString(`<rect width="100%" height="100%" rx="4" fill="` + ColorBG + `"/>`)
	for r := 0; r < MaxGuesses; r++ {
		for c := 0; c < WordLen; c++ {
			fill := "#33271f"
			if r < len(marks) && len(marks[r]) == WordLen {
				switch marks[r][c] {
				case Hit:
					fill = ColorHit
				case Present:
					fill = ColorPresent
				default:
					fill = ColorMiss
				}
			}
			b.WriteString(`<rect x="` + itoa(pad+c*(cell+g)) + `" y="` + itoa(pad+r*(cell+g)) + `" width="` + itoa(cell) + `" height="` + itoa(cell) + `" rx="2" fill="` + fill + `"/>`)
		}
	}
	b.WriteString(`</svg>`)
	return b.String()
}

var keyRows = []string{"qwertyuiop", "asdfghjkl", "zxcvbnm"}

// Keyboard draws the QWERTY keyboard colored by what is known about every
// letter (see the Keyboard function for the state).
func KeyboardSVG(k [26]byte) string {
	const kw, kh, kg = 30, 40, 5
	w := 10*kw + 9*kg + 2*margin
	h := 3*kh + 2*kg + 2*margin
	var b strings.Builder
	b.WriteString(svgOpen(w, h))
	b.WriteString(`<rect width="100%" height="100%" rx="12" fill="` + ColorBG + `"/>`)
	for r, row := range keyRows {
		off := margin + (10-len(row))*(kw+kg)/2
		for i := 0; i < len(row); i++ {
			c := row[i]
			fill := ColorEmpty
			switch k[c-'a'] {
			case Hit:
				fill = ColorHit
			case Present:
				fill = ColorPresent
			case Miss:
				fill = "#2a211c"
			}
			x := off + i*(kw+kg)
			y := margin + r*(kh+kg)
			b.WriteString(`<rect x="` + itoa(x) + `" y="` + itoa(y) + `" width="` + itoa(kw) + `" height="` + itoa(kh) + `" rx="5" fill="` + fill + `"/>`)
			b.WriteString(`<text x="` + itoa(x+kw/2) + `" y="` + itoa(y+kh/2+6) + `" font-size="16" font-weight="bold" text-anchor="middle" fill="` + ColorText + `">` + strings.ToUpper(string(c)) + `</text>`)
		}
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// Histogram draws a guess distribution: dist[i] games solved in i+1 guesses,
// plus fails. highlight (1-6, or 0) colors one bar, e.g. today's result.
func Histogram(dist [MaxGuesses]int, fails, highlight int) string {
	const rowH, labelW, barMax = 22, 26, 220
	w := labelW + barMax + 60
	h := (MaxGuesses+1)*rowH + 2*margin
	top := fails
	for _, n := range dist {
		if n > top {
			top = n
		}
	}
	if top == 0 {
		top = 1
	}
	var b strings.Builder
	b.WriteString(svgOpen(w, h))
	b.WriteString(`<rect width="100%" height="100%" rx="12" fill="` + ColorBG + `"/>`)
	for i := 0; i <= MaxGuesses; i++ {
		n, label, fill := fails, "X", ColorWax
		if i < MaxGuesses {
			n, label, fill = dist[i], itoa(i+1), ColorMiss
			if i+1 == highlight {
				fill = ColorHit
			}
		}
		y := margin + i*rowH
		bw := 18 + n*barMax/top
		b.WriteString(`<text x="` + itoa(margin) + `" y="` + itoa(y+15) + `" font-size="14" fill="` + ColorText + `">` + label + `</text>`)
		b.WriteString(`<rect x="` + itoa(labelW+6) + `" y="` + itoa(y+2) + `" width="` + itoa(bw) + `" height="` + itoa(rowH-5) + `" rx="3" fill="` + fill + `"/>`)
		b.WriteString(`<text x="` + itoa(labelW+bw) + `" y="` + itoa(y+15) + `" font-size="12" text-anchor="end" fill="` + ColorText + `">` + itoa(n) + `</text>`)
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// Image wraps an SVG as a Markdown image with a base64 data URI, which
// gnoweb renders inline.
func Image(alt, svg string) string {
	return "![" + mdAlt(alt) + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

// XMLEscape escapes text for SVG/HTML.
func XMLEscape(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", "\"", "&quot;", "'", "&#39;")
	return r.Replace(s)
}

func mdAlt(s string) string {
	return strings.NewReplacer("[", "", "]", "", "(", "", ")", "", "\n", " ").Replace(s)
}

func svgOpen(w, h int) string {
	return `<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(w) + `" height="` + itoa(h) +
		`" viewBox="0 0 ` + itoa(w) + ` ` + itoa(h) + `" font-family="Georgia, serif">`
}

func itoa(n int) string { return strconv.Itoa(n) }
