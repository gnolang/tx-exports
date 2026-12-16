// Package flow holds the rules every manyhands realm agrees on: the status
// vocabulary, which status transitions are legal, and input validation.
//
// It is a pure package: it has no state of its own, so the three realms can
// share it without any of them owning the rules.
package flow

import (
	"strconv"
	"strings"
)

// Workflow statuses. A workflow is created directly in
// StatusAwaitingVerification; StatusRejected and StatusCompleted are final.
const (
	StatusAwaitingVerification = "awaiting_verification"
	StatusApproved             = "approved"
	StatusRejected             = "rejected"
	StatusCompleted            = "completed"
	// StatusReclaimed: the review deadline passed without a decision and the
	// funder took the grant back.
	StatusReclaimed = "reclaimed"
)

// Input limits, in bytes.
const (
	MinTitleLen       = 3
	MaxTitleLen       = 80
	MaxDescriptionLen = 280
	MaxNoteLen        = 280
)

// Escrow: every workflow (a grant milestone) locks its grant in Denom when
// it is created. The grant must be at least MinGrant.
const (
	Denom    = "ugnot"
	MinGrant = int64(1000)

	// Review window in days, chosen by the funder at creation. After it, if the
	// reviewer has not decided, the funder may reclaim the grant.
	MinReviewDays = 1
	MaxReviewDays = 365
)

// CanTransition reports whether a workflow may move from one status to
// another. It is the single source of truth for the state machine.
func CanTransition(from, to string) bool {
	switch from {
	case StatusAwaitingVerification:
		return to == StatusApproved || to == StatusRejected || to == StatusReclaimed
	case StatusApproved:
		return to == StatusCompleted
	}
	return false
}

// AssertTransition panics with a readable message if the transition is not
// allowed.
func AssertTransition(from, to string) {
	if !CanTransition(from, to) {
		panic("invalid transition: " + from + " -> " + to)
	}
}

// ValidateTitle returns an error message, or "" if the title is valid.
func ValidateTitle(title string) string {
	t := strings.TrimSpace(title)
	if len(t) < MinTitleLen {
		return "title must be at least " + strconv.Itoa(MinTitleLen) + " characters"
	}
	if len(title) > MaxTitleLen {
		return "title must be at most " + strconv.Itoa(MaxTitleLen) + " characters"
	}
	if hasControl(title) {
		return "title contains control characters"
	}
	return ""
}

// ValidateText validates an optional free-text field (description, note).
func ValidateText(field, s string, max int) string {
	if len(s) > max {
		return field + " must be at most " + strconv.Itoa(max) + " characters"
	}
	if hasControl(s) {
		return field + " contains control characters"
	}
	return ""
}

// MustValid panics with msg if msg is not empty. Used as
// flow.MustValid(flow.ValidateTitle(t)).
func MustValid(msg string) {
	if msg != "" {
		panic(msg)
	}
}

// FormatID renders a milestone id for humans, e.g. 7 -> "MS-0007".
func FormatID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 4 {
		s = "0" + s
	}
	return "MS-" + s
}

// JSONString returns s as a quoted JSON string.
func JSONString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString("\\\"")
		case r == '\\':
			b.WriteString("\\\\")
		case r < 0x20:
			const hex = "0123456789abcdef"
			b.WriteString("\\u00")
			b.WriteByte(hex[r>>4])
			b.WriteByte(hex[r&0xf])
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

// MarkdownEscape escapes characters that markdown would interpret, so user
// text is shown literally in Render output.
func MarkdownEscape(s string) string {
	var b strings.Builder
	for _, r := range s {
		if strings.ContainsRune("\\`*_{}[]()<>#+-.!|~", r) {
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

// hasControl reports whether s contains ASCII control characters
// (newlines included) or the DEL character.
func hasControl(s string) bool {
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return true
		}
	}
	return false
}
