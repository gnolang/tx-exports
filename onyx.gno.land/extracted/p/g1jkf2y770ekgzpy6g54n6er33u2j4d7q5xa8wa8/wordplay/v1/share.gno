package wordplay

import (
	"strconv"
	"strings"
)

// Emoji turns one mark string into squares: 🟩 hit, 🟨 present, ⬛ miss.
func Emoji(marks string) string {
	var b strings.Builder
	for i := 0; i < len(marks); i++ {
		switch marks[i] {
		case Hit:
			b.WriteString("🟩")
		case Present:
			b.WriteString("🟨")
		default:
			b.WriteString("⬛")
		}
	}
	return b.String()
}

// ShareText builds the classic spoiler-free result, e.g.
//
//	Waxword #12 3/6*
//	⬛🟨⬛⬛⬛
//	⬛🟩🟨⬛🟩
//	🟩🟩🟩🟩🟩
//
// "X/6" means not solved; a trailing * marks hard mode.
func ShareText(title string, marks []string, hard bool) string {
	score := "X"
	if n := len(marks); n > 0 && IsSolved(marks[n-1]) {
		score = strconv.Itoa(n)
	}
	head := title + " " + score + "/" + strconv.Itoa(MaxGuesses)
	if hard {
		head += "*"
	}
	lines := []string{head}
	for _, m := range marks {
		lines = append(lines, Emoji(m))
	}
	return strings.Join(lines, "\n")
}
