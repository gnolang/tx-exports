package goban

import (
	"errors"
	"strconv"
	"strings"
)

const columns = "ABCDEFGHJKLMNOPQRST" // no I, as on every Go board

var ErrVertex = errors.New("goban: vertex must look like D4 or pass")

// ParseVertex reads "D4" (case-insensitive) or "pass" for a board of the given size.
func ParseVertex(s string, size int) (x, y int, pass bool, err error) {
	s = strings.ToUpper(strings.TrimSpace(s))
	if s == "PASS" {
		return 0, 0, true, nil
	}
	if len(s) < 2 || len(s) > 3 {
		return 0, 0, false, ErrVertex
	}
	x = strings.IndexByte(columns[:size], s[0])
	row, err2 := strconv.Atoi(s[1:])
	if x < 0 || err2 != nil || row < 1 || row > size {
		return 0, 0, false, ErrVertex
	}
	return x, size - row, false, nil
}

// Vertex formats (x, y) as "D4". It returns "" when off the board.
func Vertex(x, y, size int) string {
	if x < 0 || y < 0 || x >= size || y >= size || size > len(columns) {
		return ""
	}
	return string(columns[x]) + strconv.Itoa(size-y)
}

// SGF returns the game record in SGF (FF[4]), loadable by any Go program.
// RU[Chinese] names the rules this package plays: area scoring, simple ko.
// Empty player names and result are left out.
func (g *Game) SGF(blackName, whiteName, result string) string {
	var b strings.Builder
	b.WriteString("(;GM[1]FF[4]CA[UTF-8]AP[Sente]SZ[" + strconv.Itoa(g.size) + "]RU[Chinese]KM[" + halves(g.komi) + "]")
	if blackName != "" {
		b.WriteString("PB[" + sgfEscape(blackName) + "]")
	}
	if whiteName != "" {
		b.WriteString("PW[" + sgfEscape(whiteName) + "]")
	}
	if result != "" {
		b.WriteString("RE[" + sgfEscape(result) + "]")
	}
	for _, c := range []Color{Black, White} {
		tag := "AB"
		if c == White {
			tag = "AW"
		}
		first := true
		for _, m := range g.setup {
			if m.Color != c {
				continue
			}
			if first {
				b.WriteString(tag)
				first = false
			}
			b.WriteString("[" + sgfPoint(m.X, m.Y) + "]")
		}
	}
	for _, m := range g.Moves() {
		tag := ";B["
		if m.Color == White {
			tag = ";W["
		}
		b.WriteString(tag)
		if !m.Pass {
			b.WriteString(sgfPoint(m.X, m.Y))
		}
		b.WriteString("]")
	}
	b.WriteString(")")
	return b.String()
}

func sgfPoint(x, y int) string { return string(rune('a'+x)) + string(rune('a'+y)) }

func sgfEscape(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	return strings.ReplaceAll(s, "]", "\\]")
}

func halves(h int) string {
	neg := h < 0
	if neg {
		h = -h
	}
	out := strconv.Itoa(h / 2)
	if h%2 == 1 {
		out += ".5"
	}
	if neg {
		out = "-" + out
	}
	return out
}
