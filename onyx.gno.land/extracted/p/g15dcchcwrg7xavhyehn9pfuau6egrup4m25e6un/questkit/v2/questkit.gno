// Package questkit holds the pure, reusable building blocks of the Tavern
// Questboard: quest status lifecycle, adventurer ranks, tag validation, GNOT
// formatting and a tiny JSON string encoder.
//
// It has no state and no realm logic, so any realm can import it to speak the
// same "quest" vocabulary (for example to show Questboard ranks next to its
// own users, or to build a guild that only admits Veteran adventurers).
package questkit

import (
	"errors"
	"strconv"
	"strings"
)

// Status is the lifecycle state of a quest.
//
//	Open ──Claim──▶ Claimed ──Submit──▶ Submitted ──Approve/ClaimReward──▶ Completed
//	  ▲               │  ▲                  │
//	  └───Abandon─────┘  └──────Reject──────┘
//	Open/Claimed ──Cancel (poster) / Expire (anyone, after deadline)──▶ Cancelled / Expired
type Status int

const (
	StatusOpen Status = iota
	StatusClaimed
	StatusSubmitted
	StatusCompleted
	StatusCancelled
	StatusExpired
)

var statusNames = []string{"open", "claimed", "submitted", "completed", "cancelled", "expired"}
var statusBadges = []string{"🟢 Open", "⚔️ Claimed", "📜 In review", "🏆 Completed", "🚫 Cancelled", "⌛ Expired"}

// String returns the lowercase machine name of the status ("open", ...).
func (s Status) String() string {
	if s < 0 || int(s) >= len(statusNames) {
		return "unknown"
	}
	return statusNames[s]
}

// Badge returns a short human label with an emoji, for markdown pages.
func (s Status) Badge() string {
	if s < 0 || int(s) >= len(statusBadges) {
		return "❔ Unknown"
	}
	return statusBadges[s]
}

// IsFinal reports whether no further transition is possible.
func (s Status) IsFinal() bool {
	return s == StatusCompleted || s == StatusCancelled || s == StatusExpired
}

// IsActive reports whether the quest still holds escrow and can progress.
func (s Status) IsActive() bool {
	return s == StatusOpen || s == StatusClaimed || s == StatusSubmitted
}

// ParseStatus is the inverse of Status.String. ok is false for unknown names.
func ParseStatus(name string) (Status, bool) {
	for i, n := range statusNames {
		if n == name {
			return Status(i), true
		}
	}
	return 0, false
}

// Rank is a tier on the adventurer ladder.
type Rank struct {
	Name  string
	Emoji string
	MinXP int64
}

// Ranks is the ladder, ordered by MinXP.
var Ranks = []Rank{
	{"Tavern Regular", "🍺", 0},
	{"Apprentice", "🗡️", 100},
	{"Journeyman", "🛡️", 300},
	{"Veteran", "⚔️", 700},
	{"Hero", "🐉", 1500},
	{"Legend", "👑", 3000},
}

// XP rewards. Kept here so every consumer agrees on the math.
const (
	XPPerQuest        = 100 // adventurer, per completed quest
	XPPerGNOT         = 10  // adventurer, per whole GNOT earned (capped per quest)
	XPPerGNOTCapQuest = 200 // max bounty XP a single quest can give
	XPPatron          = 15  // poster, per quest they approved (or that auto-paid)
)

// QuestXP returns the XP an adventurer earns for completing a quest paying
// bounty ugnot.
func QuestXP(bountyUgnot int64) int64 {
	bonus := (bountyUgnot / 1_000_000) * XPPerGNOT
	if bonus > XPPerGNOTCapQuest {
		bonus = XPPerGNOTCapQuest
	}
	if bonus < 0 {
		bonus = 0
	}
	return XPPerQuest + bonus
}

// RankFor returns the rank for xp, and the XP needed for the next rank
// (0 when already at the top).
func RankFor(xp int64) (Rank, int64) {
	cur := Ranks[0]
	var next int64
	for i, r := range Ranks {
		if xp >= r.MinXP {
			cur = r
			if i+1 < len(Ranks) {
				next = Ranks[i+1].MinXP
			} else {
				next = 0
			}
		}
	}
	return cur, next
}

// ProgressBar renders a 10-cell text bar of xp towards the next rank.
func ProgressBar(xp int64) string {
	cur, next := RankFor(xp)
	if next == 0 {
		return "██████████ MAX"
	}
	span := next - cur.MinXP
	done := (xp - cur.MinXP) * 10 / span
	if done < 0 {
		done = 0
	}
	if done > 10 {
		done = 10
	}
	return strings.Repeat("█", int(done)) + strings.Repeat("░", int(10-done)) +
		" " + strconv.FormatInt(xp, 10) + "/" + strconv.FormatInt(next, 10) + " XP"
}

const (
	MaxTags   = 5
	MaxTagLen = 20
)

var (
	ErrTooManyTags = errors.New("questkit: too many tags (max 5)")
	ErrBadTag      = errors.New("questkit: tags are 1-20 chars of a-z, 0-9 and '-'")
)

// ParseTags turns "Audit, gno ,  docs" into ["audit","gno","docs"]:
// lowercased, trimmed, de-duplicated, order kept. Empty input gives nil.
func ParseTags(csv string) ([]string, error) {
	var out []string
	seen := map[string]bool{}
	for _, raw := range strings.Split(csv, ",") {
		t := strings.ToLower(strings.TrimSpace(raw))
		t = strings.TrimPrefix(t, "#")
		if t == "" {
			continue
		}
		if !ValidTag(t) {
			return nil, ErrBadTag
		}
		if seen[t] {
			continue
		}
		seen[t] = true
		out = append(out, t)
		if len(out) > MaxTags {
			return nil, ErrTooManyTags
		}
	}
	return out, nil
}

// ValidTag reports whether t is 1-20 chars of [a-z0-9-].
func ValidTag(t string) bool {
	if len(t) == 0 || len(t) > MaxTagLen {
		return false
	}
	for _, c := range t {
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '-' {
			return false
		}
	}
	return true
}

// FormatGNOT renders a ugnot amount as GNOT, trimming trailing zeros:
// 1500000 -> "1.5 GNOT", 2000000 -> "2 GNOT", 1 -> "0.000001 GNOT".
func FormatGNOT(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac, 10)
		f = strings.Repeat("0", 6-len(f)) + f
		f = strings.TrimRight(f, "0")
		s += "." + f
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}

// JSONString returns s as a quoted JSON string literal, escaping quotes,
// backslashes and control characters so arbitrary user text is safe to embed.
func JSONString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	const hex = "0123456789abcdef"
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString(`\"`)
		case r == '\\':
			b.WriteString(`\\`)
		case r == '\n':
			b.WriteString(`\n`)
		case r == '\r':
			b.WriteString(`\r`)
		case r == '\t':
			b.WriteString(`\t`)
		case r < 0x20 || r == 0x2028 || r == 0x2029:
			b.WriteString(`\u`)
			b.WriteByte(hex[(r>>12)&0xf])
			b.WriteByte(hex[(r>>8)&0xf])
			b.WriteByte(hex[(r>>4)&0xf])
			b.WriteByte(hex[r&0xf])
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

// HumanDuration renders seconds as a compact "3d 4h" / "5h 12m" / "42m" / "<1m".
func HumanDuration(secs int64) string {
	if secs < 60 {
		return "<1m"
	}
	d := secs / 86400
	h := (secs % 86400) / 3600
	m := (secs % 3600) / 60
	switch {
	case d > 0:
		return strconv.FormatInt(d, 10) + "d " + strconv.FormatInt(h, 10) + "h"
	case h > 0:
		return strconv.FormatInt(h, 10) + "h " + strconv.FormatInt(m, 10) + "m"
	default:
		return strconv.FormatInt(m, 10) + "m"
	}
}
