// Package svg renders small, self-contained SVG images for gnoweb: a chess
// board from a FEN, and horizontal odds bars. All functions are pure and
// return strings; Image wraps an SVG as a markdown image with a base64 data
// URI, which gnoweb's sanitizer accepts (data:image/svg+xml).
//
// gnoweb shows these as <img>, so they cannot contain links or scripts and
// use only system fonts. Pieces are Unicode chess glyphs with the text
// presentation selector (U+FE0E) so no platform turns them into emoji.
package svg

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Colors are fixed so the images look the same in gnoweb's light and dark
// themes (an <img> does not inherit page styles).
const (
	lightSq   = "#eeeed2"
	darkSq    = "#769656"
	lastLight = "#f6f669"
	lastDark  = "#baca2b"
	coordInk  = "#555"
	fontStack = "'DejaVu Sans','Segoe UI Symbol','Apple Symbols','Noto Sans Symbols 2',sans-serif"
)

// Image wraps an SVG document as a markdown image.
func Image(alt, svgDoc string) string {
	return "![" + escapeAlt(alt) + "](" + DataURI(svgDoc) + ")"
}

// DataURI returns svgDoc as a base64 data URI.
func DataURI(svgDoc string) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svgDoc))
}

// glyph maps FEN piece letters to solid chess glyphs; color comes from fill.
var glyph = map[byte]string{
	'k': "♚", 'q': "♛", 'r': "♜", 'b': "♝", 'n': "♞", 'p': "♟",
}

// Board renders the piece-placement field of fen (white at the bottom).
// lastMove is a UCI move ("e2e4") whose squares are highlighted, or "".
// Invalid placement renders an empty board instead of failing, because
// Render must never panic.
func Board(fen, lastMove string, sq int) string {
	if sq < 8 {
		sq = 8
	}
	margin := sq / 3
	size := 8*sq + margin
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(size) + `" height="` + itoa(size) +
		`" viewBox="0 0 ` + itoa(size) + " " + itoa(size) + `" font-family="` + fontStack + `">`)
	b.WriteString(`<rect x="` + itoa(margin) + `" y="0" width="` + itoa(8*sq) + `" height="` + itoa(8*sq) + `" fill="` + lightSq + `"/>`)

	hl := map[int]bool{}
	if len(lastMove) >= 4 {
		if s, ok := squareIndex(lastMove[0:2]); ok {
			hl[s] = true
		}
		if s, ok := squareIndex(lastMove[2:4]); ok {
			hl[s] = true
		}
	}
	// squares: index = rank*8 + file, rank 0 = rank 1 (bottom)
	for rank := 0; rank < 8; rank++ {
		for file := 0; file < 8; file++ {
			dark := (rank+file)%2 == 0
			fill := ""
			switch {
			case hl[rank*8+file] && dark:
				fill = lastDark
			case hl[rank*8+file]:
				fill = lastLight
			case dark:
				fill = darkSq
			}
			if fill == "" {
				continue // light square already painted by the background
			}
			b.WriteString(`<rect x="` + itoa(margin+file*sq) + `" y="` + itoa((7-rank)*sq) + `" width="` + itoa(sq) +
				`" height="` + itoa(sq) + `" fill="` + fill + `"/>`)
		}
	}

	// coordinates
	fs := itoa(sq * 2 / 7)
	for i := 0; i < 8; i++ {
		b.WriteString(`<text x="` + itoa(margin+i*sq+sq/2) + `" y="` + itoa(8*sq+margin*3/4) + `" font-size="` + fs +
			`" fill="` + coordInk + `" text-anchor="middle">` + string(rune('a'+i)) + `</text>`)
		b.WriteString(`<text x="` + itoa(margin/2) + `" y="` + itoa((7-i)*sq+sq/2) + `" font-size="` + fs +
			`" fill="` + coordInk + `" text-anchor="middle" dominant-baseline="central">` + itoa(i+1) + `</text>`)
	}

	// pieces
	if board, ok := parsePlacement(fen); ok {
		pfs := itoa(sq * 4 / 5)
		for idx, pc := range board {
			if pc == 0 {
				continue
			}
			rank, file := idx/8, idx%8
			white := pc >= 'A' && pc <= 'Z'
			g := glyph[lower(pc)]
			style := `fill="#111"`
			if white {
				style = `fill="#fff" stroke="#111" stroke-width="` + decimal2(sq*100/40) + `"`
			}
			b.WriteString(`<text x="` + itoa(margin+file*sq+sq/2) + `" y="` + itoa((7-rank)*sq+sq/2) + `" font-size="` + pfs +
				`" text-anchor="middle" dominant-baseline="central" ` + style + `>` + g + "︎</text>")
		}
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// Bar is one row of an odds chart.
type Bar struct {
	Label     string // e.g. "Nf3"
	Bps       int64  // share in basis points (0..10000)
	Caption   string // e.g. "42.0% · 3.5 GNOT"
	Highlight bool   // drawn in the winner color
}

// Bars renders horizontal bars, one row per Bar.
func Bars(bars []Bar, width int) string {
	if width < 200 {
		width = 200
	}
	const rowH = 30
	labelW := 70
	captionW := 150
	barMax := width - labelW - captionW
	h := rowH*len(bars) + 4
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(width) + `" height="` + itoa(h) +
		`" viewBox="0 0 ` + itoa(width) + " " + itoa(h) + `" font-family="` + fontStack + `" font-size="14">`)
	for i, bar := range bars {
		y := 2 + i*rowH
		bps := bar.Bps
		if bps < 0 {
			bps = 0
		}
		if bps > 10000 {
			bps = 10000
		}
		w := int(int64(barMax) * bps / 10000)
		color := "#7a9cc6"
		if bar.Highlight {
			color = "#3fa34d"
		}
		b.WriteString(`<text x="4" y="` + itoa(y+rowH/2) + `" dominant-baseline="central" font-weight="bold" fill="#222">` +
			Escape(bar.Label) + `</text>`)
		b.WriteString(`<rect x="` + itoa(labelW) + `" y="` + itoa(y+5) + `" width="` + itoa(barMax) + `" height="` + itoa(rowH-10) +
			`" rx="4" fill="#e4e4e4"/>`)
		if w > 0 {
			b.WriteString(`<rect x="` + itoa(labelW) + `" y="` + itoa(y+5) + `" width="` + itoa(w) + `" height="` + itoa(rowH-10) +
				`" rx="4" fill="` + color + `"/>`)
		}
		b.WriteString(`<text x="` + itoa(labelW+barMax+8) + `" y="` + itoa(y+rowH/2) + `" dominant-baseline="central" fill="#222">` +
			Escape(bar.Caption) + `</text>`)
	}
	b.WriteString(`</svg>`)
	return b.String()
}

// Escape escapes s for use as SVG/XML text or attribute content.
func Escape(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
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
			b.WriteRune(r)
		}
	}
	return b.String()
}

// parsePlacement returns the 64 squares (index rank*8+file, rank 0 = rank 1)
// holding FEN piece letters or 0.
func parsePlacement(fen string) ([64]byte, bool) {
	var out [64]byte
	field := fen
	if i := strings.IndexByte(fen, ' '); i >= 0 {
		field = fen[:i]
	}
	ranks := strings.Split(field, "/")
	if len(ranks) != 8 {
		return out, false
	}
	for ri, row := range ranks {
		rank := 7 - ri
		file := 0
		for i := 0; i < len(row); i++ {
			c := row[i]
			switch {
			case c >= '1' && c <= '8':
				file += int(c - '0')
			case strings.IndexByte("kqrbnpKQRBNP", c) >= 0:
				if file > 7 {
					return out, false
				}
				out[rank*8+file] = c
				file++
			default:
				return out, false
			}
		}
		if file != 8 {
			return out, false
		}
	}
	return out, true
}

func squareIndex(s string) (int, bool) {
	if len(s) != 2 || s[0] < 'a' || s[0] > 'h' || s[1] < '1' || s[1] > '8' {
		return 0, false
	}
	return int(s[1]-'1')*8 + int(s[0]-'a'), true
}

func lower(c byte) byte {
	if c >= 'A' && c <= 'Z' {
		return c + 'a' - 'A'
	}
	return c
}

func escapeAlt(s string) string {
	r := strings.NewReplacer("[", "(", "]", ")", "\n", " ")
	return r.Replace(s)
}

func itoa(i int) string { return strconv.Itoa(i) }

// decimal2 formats hundredths as a decimal ("113" -> "1.13"); no floats.
func decimal2(h int) string {
	frac := h % 100
	pad := ""
	if frac < 10 {
		pad = "0"
	}
	return itoa(h/100) + "." + pad + itoa(frac)
}
