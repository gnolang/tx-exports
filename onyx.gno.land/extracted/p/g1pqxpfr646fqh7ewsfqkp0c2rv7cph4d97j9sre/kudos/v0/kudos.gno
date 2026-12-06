// Package kudos holds the shared rules of the KudosLeague tipping game:
// the achievement-badge catalogue, season calendar math, user-text
// validation and GNOT amount formatting. It is a pure package: it keeps
// no state and moves no coins, so any realm can import it to read the
// same rules the KudosLeague realm enforces.
package kudos

import (
	"strconv"
	"strings"
)

// Denom is the native coin denomination tips are paid in.
const Denom = "ugnot"

// UgnotPerGNOT is the number of ugnot in one GNOT.
const UgnotPerGNOT int64 = 1_000_000

// SeasonLenSeconds is the length of one KudosLeague season: 7 days.
// Seasons are aligned to the Unix epoch, so every client computes the
// same season boundaries without trusting the realm.
const SeasonLenSeconds int64 = 7 * 24 * 3600

// DaySeconds is the length of one streak day.
const DaySeconds int64 = 24 * 3600

// SeasonOf returns the season index containing the given Unix time.
func SeasonOf(unix int64) int64 {
	return unix / SeasonLenSeconds
}

// SeasonStart returns the Unix time at which a season starts.
func SeasonStart(season int64) int64 {
	return season * SeasonLenSeconds
}

// SeasonEnd returns the Unix time at which a season ends (exclusive):
// the first second of the next season.
func SeasonEnd(season int64) int64 {
	return (season + 1) * SeasonLenSeconds
}

// DayOf returns the streak-day index containing the given Unix time.
func DayOf(unix int64) int64 {
	return unix / DaySeconds
}

// Badge is one soulbound achievement in the catalogue. Badges are
// records kept by the realm: they cannot be transferred, sold or
// revoked, only earned.
type Badge struct {
	ID          string
	Name        string
	Description string
}

// Badge IDs. These strings are part of the realm's public API
// (HasBadge, BadgesJSON) and must never change once deployed.
const (
	BadgeFirstTip  = "first-tip"
	BadgeTipper10  = "tipper-10"
	BadgeTipper100 = "tipper-100"
	BadgeWhale     = "whale"
	BadgeBeloved   = "beloved"
	BadgeStreak3   = "streak-3"
	BadgeStreak7   = "streak-7"
	BadgeSocial    = "social"
	BadgeChampion  = "champion"
)

// Badge thresholds, in ugnot unless noted.
const (
	WhaleUgnot   int64 = 10 * UgnotPerGNOT // total sent for the Whale badge
	BelovedUgnot int64 = 10 * UgnotPerGNOT // total received for the Beloved badge

	Tipper10Count  = 10  // tips sent
	Tipper100Count = 100 // tips sent
	SocialCount    = 10  // distinct recipients tipped
	Streak3Days    = 3   // consecutive tip days
	Streak7Days    = 7   // consecutive tip days
)

// Badges is the full catalogue, in display order.
var Badges = []Badge{
	{BadgeFirstTip, "First Tip", "Send your first tip."},
	{BadgeTipper10, "Regular", "Send 10 tips."},
	{BadgeTipper100, "Patron", "Send 100 tips."},
	{BadgeWhale, "Whale", "Send 10 GNOT in tips, all time."},
	{BadgeBeloved, "Beloved", "Receive 10 GNOT in tips, all time."},
	{BadgeStreak3, "Warming Up", "Tip on 3 consecutive days."},
	{BadgeStreak7, "On Fire", "Tip on 7 consecutive days."},
	{BadgeSocial, "Social Butterfly", "Tip 10 different people."},
	{BadgeChampion, "Season Champion", "Finish a season as its top tipper."},
}

// BadgeByID looks a badge up by ID.
func BadgeByID(id string) (Badge, bool) {
	for _, b := range Badges {
		if b.ID == id {
			return b, true
		}
	}
	return Badge{}, false
}

// ValidText reports whether s is safe user text for names and tip
// messages: between min and max runes, using only letters, digits,
// spaces and a small punctuation set. Markdown and HTML metacharacters
// are excluded by whitelist, so stored text can be embedded in gnoweb
// pages and JSON without escaping surprises.
func ValidText(s string, min, max int) bool {
	return TextError("text", s, min, max) == ""
}

// TextError returns "" when s passes ValidText, else a human-readable
// reason naming the field. Realms panic with this message.
func TextError(field, s string, min, max int) string {
	n := len([]rune(s))
	if n < min || n > max {
		return field + " must be " + strconv.Itoa(min) + " to " + strconv.Itoa(max) + " characters"
	}
	for _, r := range s {
		if !validRune(r) {
			return field + " may only use letters, digits, spaces and . , ! ? ' - & : ; ( )"
		}
	}
	return ""
}

func validRune(r rune) bool {
	switch {
	case r >= 'a' && r <= 'z':
		return true
	case r >= 'A' && r <= 'Z':
		return true
	case r >= '0' && r <= '9':
		return true
	}
	switch r {
	case ' ', '.', ',', '!', '?', '\'', '-', '&', ':', ';', '(', ')':
		return true
	}
	return false
}

// FormatGNOT renders an ugnot amount as a GNOT string with up to 6
// decimal places, trailing zeros trimmed: 1500000 -> "1.5 GNOT".
func FormatGNOT(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / UgnotPerGNOT
	frac := ugnot % UgnotPerGNOT
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		fs := strconv.FormatInt(frac+UgnotPerGNOT, 10)[1:] // zero-padded 6 digits
		fs = strings.TrimRight(fs, "0")
		s += "." + fs
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}
