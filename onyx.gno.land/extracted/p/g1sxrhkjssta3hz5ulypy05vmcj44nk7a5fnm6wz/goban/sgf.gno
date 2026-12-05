package goban

import (
	"strconv"
	"strings"
)

// SGFInfo carries optional header properties for SGF export.
type SGFInfo struct {
	BlackName string
	WhiteName string
	Date      string // YYYY-MM-DD
	Place     string
}

const sgfLetters = "abcdefghijklmnopqrs"

func sgfEscape(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	return strings.ReplaceAll(s, "]", `\]`)
}

// SGF exports the game record in Smart Game Format (FF[4]), which any
// Go client (Sabaki, KGS, OGS, KaTrain…) can open and analyse.
func (g *Game) SGF(info SGFInfo) string {
	var sb strings.Builder
	sb.WriteString("(;GM[1]FF[4]CA[UTF-8]AP[Kosumi:1]RU[Chinese]")
	sb.WriteString("SZ[" + strconv.Itoa(g.Board.Size) + "]")
	sb.WriteString("KM[" + FormatHalf(g.KomiHalf) + "]")
	if info.BlackName != "" {
		sb.WriteString("PB[" + sgfEscape(info.BlackName) + "]")
	}
	if info.WhiteName != "" {
		sb.WriteString("PW[" + sgfEscape(info.WhiteName) + "]")
	}
	if info.Date != "" {
		sb.WriteString("DT[" + sgfEscape(info.Date) + "]")
	}
	if info.Place != "" {
		sb.WriteString("PC[" + sgfEscape(info.Place) + "]")
	}
	if r := g.Result(); r != "" {
		sb.WriteString("RE[" + r + "]")
	}
	for _, m := range g.Moves {
		sb.WriteString(";" + m.Color.Short() + "[")
		if !m.Pass {
			sb.WriteByte(sgfLetters[m.X])
			sb.WriteByte(sgfLetters[m.Y])
		}
		sb.WriteString("]")
	}
	sb.WriteString(")")
	return sb.String()
}
