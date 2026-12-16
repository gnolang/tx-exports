// Package hearthcore holds the pure, stateless logic behind
// HearthLedger: text sanitization, UTC streak math, tavern rank
// titles, time formatting, and AVL key padding.
//
// On-chain path:
//
//	gno.land/p/g1dcd0hl0k0l3hhvqn5lxst3zfdc835g0ur82mhe/hearthcore
//
// Everything here is deterministic and side-effect free, so other
// realms can import it without inheriting any state.
package hearthcore

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/md/v0"
)

// SanitizeText normalizes user text for safe storage and rendering.
// It trims, collapses every run of whitespace (including CR, LF, and
// TAB) into a single space, and panics on control characters, empty
// text, or text longer than maxBytes. The result is safe to embed in
// Markdown after EscapeForRender.
func SanitizeText(raw string, maxBytes int) string {
	var b strings.Builder
	pendingSpace := false
	for i := 0; i < len(raw); i++ {
		c := raw[i]
		if c < 32 || c == 127 {
			if c == '\n' || c == '\r' || c == '\t' {
				pendingSpace = true
				continue
			}
			panic("control character not allowed")
		}
		if c == ' ' {
			pendingSpace = true
			continue
		}
		if pendingSpace && b.Len() > 0 {
			b.WriteByte(' ')
		}
		pendingSpace = false
		b.WriteByte(c)
	}
	out := b.String()
	if out == "" {
		panic("empty text")
	}
	if len(out) > maxBytes {
		panic("text too long")
	}
	return out
}

// EscapeForRender escapes sanitized text for Markdown output so user
// content can never inject headings, links, or images into a realm
// page.
func EscapeForRender(text string) string {
	return md.EscapeText(text)
}

// ComputeStreak returns the new streak after a check-in on
// currentDay, given the previous check-in day and streak. A second
// check-in on the same day reports duplicate=true and keeps the
// streak unchanged; consecutive days extend it; any gap resets it
// to 1. lastDay == 0 means the user never checked in.
func ComputeStreak(lastDay, currentDay int64, currentStreak int) (newStreak int, duplicate bool) {
	if lastDay == currentDay {
		return currentStreak, true
	}
	if lastDay == currentDay-1 {
		return currentStreak + 1, false
	}
	return 1, false
}

// RankTitle maps lifetime activity to a tavern title. The score
// rewards showing up (visits), consistency (best streak), and being
// appreciated by others (cheers received).
func RankTitle(totalVisits, bestStreak, cheersReceived int) string {
	score := totalVisits + 2*bestStreak + cheersReceived
	switch {
	case score >= 120:
		return "Guild Legend"
	case score >= 60:
		return "Tavern Keeper"
	case score >= 25:
		return "Pathfinder"
	case score >= 7:
		return "Regular"
	default:
		return "Wanderer"
	}
}

// FormatUTC renders a Unix timestamp as "2006-01-02 15:04 UTC".
func FormatUTC(unixSec int64) string {
	return time.Unix(unixSec, 0).UTC().Format("2006-01-02 15:04 UTC")
}

// PadID zero-pads an id to 10 digits so lexicographic AVL iteration
// is chronological.
func PadID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

// ValidCategory reports whether category is one of the notice
// categories HearthLedger accepts.
func ValidCategory(category string) bool {
	switch category {
	case "QUEST", "BOUNTY", "RUMOR", "NOTE":
		return true
	}
	return false
}
