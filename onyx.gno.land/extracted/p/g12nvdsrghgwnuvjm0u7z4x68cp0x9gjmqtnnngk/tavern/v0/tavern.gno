// Package tavern holds the shared types, constants and pure helpers for
// The Gnome Tavern Quest Board realm
// (gno.land/r/g12nvdsrghgwnuvjm0u7z4x68cp0x9gjmqtnnngk/questboard).
//
// It is a pure package: no realm state, no coin movement, no imports of
// realms. The realm stores *Quest values; callers must only ever receive
// Quest by value (see the realm's GetQuest), never a stored pointer.
package tavern

import (
	"strings"
	"time"
)

// Denom is the native coin accepted as quest reward (testnet ugnot;
// on mainnet this would be ugnot as well).
const Denom = "ugnot"

// Input limits. Quests are tavern notices: short titles, bounded text.
const (
	MaxTitleLen       = 100
	MaxDescLen        = 1000
	MaxProofLen       = 500
	MinDeadlineHours  = 1
	MaxDeadlineHours  = 720 // 30 days
	MinReward         = 1   // 1 ugnot
	DeadlineUnitHours = 1
)

// Status is the lifecycle state of a quest.
type Status int

const (
	// StatusOpen: posted, reward locked, waiting for an adventurer.
	StatusOpen Status = iota
	// StatusClaimed: an adventurer took the quest, work in progress.
	StatusClaimed
	// StatusSubmitted: adventurer submitted proof, waiting for poster.
	StatusSubmitted
	// StatusDisputed: poster or adventurer opened a dispute; arbiter decides.
	StatusDisputed
	// StatusResolved: reward paid to the adventurer. Terminal.
	StatusResolved
	// StatusRefunded: reward returned to the poster. Terminal.
	StatusRefunded
	// StatusCancelled: poster cancelled before anyone claimed. Terminal.
	StatusCancelled
)

// String returns a short human-readable status name.
func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "Open"
	case StatusClaimed:
		return "Claimed"
	case StatusSubmitted:
		return "Submitted"
	case StatusDisputed:
		return "Disputed"
	case StatusResolved:
		return "Resolved"
	case StatusRefunded:
		return "Refunded"
	case StatusCancelled:
		return "Cancelled"
	default:
		return "Unknown"
	}
}

// IsTerminal reports whether no further transitions are possible.
func (s Status) IsTerminal() bool {
	return s == StatusResolved || s == StatusRefunded || s == StatusCancelled
}

// Quest is one tavern notice. All coin amounts are in ugnot.
type Quest struct {
	ID          int
	Title       string
	Description string
	Poster      address
	Adventurer  address // empty ("") while unclaimed
	Arbiter     address
	Reward      int64 // ugnot locked in escrow
	Deadline    time.Time
	Proof       string // adventurer's proof text/link; "" until submitted
	Status      Status
	CreatedAt   time.Time
}

// ValidateQuestInput checks poster-supplied fields. It returns "" when the
// input is valid, otherwise a human-readable reason.
func ValidateQuestInput(title, desc string, deadlineHours int64) string {
	if len(strings.TrimSpace(title)) == 0 {
		return "title must not be empty"
	}
	if len(title) > MaxTitleLen {
		return "title too long (max 100 chars)"
	}
	if len(desc) > MaxDescLen {
		return "description too long (max 1000 chars)"
	}
	if deadlineHours < MinDeadlineHours {
		return "deadline must be at least 1 hour"
	}
	if deadlineHours > MaxDeadlineHours {
		return "deadline must be at most 720 hours (30 days)"
	}
	return ""
}

// ValidateProof checks adventurer-submitted proof text.
func ValidateProof(proof string) string {
	if len(strings.TrimSpace(proof)) == 0 {
		return "proof must not be empty"
	}
	if len(proof) > MaxProofLen {
		return "proof too long (max 500 chars)"
	}
	return ""
}

// EscapeInline makes user-supplied text safe to embed in the realm's
// Markdown Render output: newlines become spaces and Markdown-special
// characters are backslash-escaped, so a crafted title cannot inject
// headings, links or tables into the board.
func EscapeInline(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '[', ']', '(', ')', '#', '|', '<', '>':
			b.WriteByte('\\')
			b.WriteRune(r)
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// ShortAddr renders an address truncated for the board UI.
func ShortAddr(a address) string {
	s := string(a)
	if s == "" {
		return "-"
	}
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "..." + s[len(s)-4:]
}
