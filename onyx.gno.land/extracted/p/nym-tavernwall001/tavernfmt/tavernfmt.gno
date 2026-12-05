// Package tavernfmt holds the pure (stateless) helpers for TavernWall:
// note validation, GNOT amount formatting and display shortening.
// It has no chain dependencies so it can be reused and unit-tested
// independently of the realm.
package tavernfmt

import (
	"errors"
	"strconv"
	"strings"
	"unicode/utf8"
)

// MaxNoteRunes is the maximum length of a wall note, in characters.
const MaxNoteRunes = 280

// UgnotPerGNOT is the number of ugnot in 1 GNOT.
const UgnotPerGNOT = 1_000_000

var (
	ErrEmptyNote   = errors.New("note is empty")
	ErrNoteTooLong = errors.New("note exceeds 280 characters")
)

// ValidateNote checks that text is a postable note: non-empty once
// trimmed and at most MaxNoteRunes characters long.
func ValidateNote(text string) error {
	trimmed := strings.TrimSpace(text)
	if trimmed == "" {
		return ErrEmptyNote
	}
	if utf8.RuneCountInString(trimmed) > MaxNoteRunes {
		return ErrNoteTooLong
	}
	return nil
}

// FormatGNOT renders a ugnot amount as a human GNOT string,
// e.g. 0 -> "0 GNOT", 1000000 -> "1 GNOT", 1500000 -> "1.5 GNOT".
func FormatGNOT(ugnot int64) string {
	if ugnot <= 0 {
		return "0 GNOT"
	}
	whole := ugnot / UgnotPerGNOT
	frac := ugnot % UgnotPerGNOT
	if frac == 0 {
		return strconv.Itoa(int(whole)) + " GNOT"
	}
	// Zero-pad the fraction to 6 digits, then trim trailing zeros.
	fracStr := strconv.Itoa(int(frac))
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.Itoa(int(whole)) + "." + fracStr + " GNOT"
}

// Shorten truncates text to at most max runes, appending "…"
// when anything was cut. Rune-safe (never splits a UTF-8 sequence).
func Shorten(text string, max int) string {
	if max <= 0 {
		return ""
	}
	if utf8.RuneCountInString(text) <= max {
		return text
	}
	out := make([]rune, 0, max)
	for _, r := range text {
		if len(out) >= max {
			break
		}
		out = append(out, r)
	}
	return string(out) + "…"
}

// ShortAddress renders an address in compact form for display,
// e.g. "g1dmt3sa5…03xc0". Short inputs are returned unchanged.
func ShortAddress(addr string) string {
	if len(addr) <= 15 {
		return addr
	}
	return addr[:9] + "…" + addr[len(addr)-5:]
}
