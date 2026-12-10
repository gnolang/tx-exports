// Package stoolrules is the pure validation and clock math for Stool.
// It holds no realm state. Realms import it so the same rules run in
// tests and on chain.
package stoolrules

import "strconv"

const (
	MinTopic = 8
	MaxTopic = 80
	MinNote  = 1
	MaxNote  = 240
	MinName  = 2
	MaxName  = 20

	MinSeats = 2
	MaxSeats = 8

	MinMinutes = 15
	MaxMinutes = 240

	// MaxLifeMinutes is the longest a table may stay open, measured from
	// the moment it was opened. Extensions cannot pass this.
	MaxLifeMinutes = 240

	MaxNotes       = 30
	MaxOpenPerHost = 3
	MaxTables      = 400
)

const (
	ErrTopicLen  = "topic must be 8 to 80 characters"
	ErrTopicChar = "topic can only use letters, digits, spaces, and .,'!?-:#&"
	ErrTopicEdge = "topic cannot start or end with a space"
	ErrTopicGap  = "topic cannot contain a double space"
	ErrNoteLen   = "note must be 1 to 240 characters"
	ErrNoteChar  = "note can only use letters, digits, spaces, and .,'!?-:#&"
	ErrNoteEdge  = "note cannot start or end with a space"
	ErrNoteGap   = "note cannot contain a double space"
	ErrNameLen   = "name must be 2 to 20 characters"
	ErrNameChar  = "name can only use letters, digits, spaces, hyphens, and underscores"
	ErrNameEdge  = "name cannot start or end with a space"
	ErrNameGap   = "name cannot contain a double space"
	ErrNameStart = "name must start with a letter or digit"
	ErrSeats     = "seats must be from 2 to 8, including the host"
	ErrMinutes   = "minutes must be from 15 to 240"
	ErrNotOpen   = "table is not open"
	ErrLife      = "that would pass the 240 minute life of the table"
)

// ValidateTopic reports why topic cannot be stored, or "" if it can.
func ValidateTopic(s string) string {
	return scanText(s, MinTopic, MaxTopic, topicChar, ErrTopicLen, ErrTopicChar, ErrTopicEdge, ErrTopicGap)
}

// ValidateNote reports why a table note cannot be stored, or "" if it can.
func ValidateNote(s string) string {
	return scanText(s, MinNote, MaxNote, topicChar, ErrNoteLen, ErrNoteChar, ErrNoteEdge, ErrNoteGap)
}

// ValidateName reports why a display name cannot be stored, or "" if it can.
func ValidateName(s string) string {
	err := scanText(s, MinName, MaxName, nameChar, ErrNameLen, ErrNameChar, ErrNameEdge, ErrNameGap)
	if err != "" {
		return err
	}
	r := rune(s[0])
	if !letterOrDigit(r) {
		return ErrNameStart
	}
	return ""
}

// ValidateSeats reports why a chair count is refused, or "" if it is allowed.
func ValidateSeats(n int) string {
	if n < MinSeats || n > MaxSeats {
		return ErrSeats
	}
	return ""
}

// ValidateMinutes reports why a duration is refused, or "" if it is allowed.
func ValidateMinutes(n int) string {
	if n < MinMinutes || n > MaxMinutes {
		return ErrMinutes
	}
	return ""
}

// Deadline is the unix time when a table opened at opened, for minutes, cools.
func Deadline(opened int64, minutes int) int64 {
	return opened + int64(minutes)*60
}

// LifeLimit is the latest unix time an extension may reach.
func LifeLimit(opened int64) int64 {
	return opened + int64(MaxLifeMinutes)*60
}

// Cooled reports whether a table no longer accepts seats or notes.
// A host close cools it immediately. Otherwise it cools at deadline.
func Cooled(closed bool, deadline, now int64) bool {
	if closed {
		return true
	}
	return now >= deadline
}

// ExtendDeadline returns the new deadline after adding minutes, or a reason
// to refuse. now is the block time of the extend call.
func ExtendDeadline(opened, deadline, now int64, add int) (int64, string) {
	if msg := ValidateMinutes(add); msg != "" {
		return 0, msg
	}
	if Cooled(false, deadline, now) {
		return 0, ErrNotOpen
	}
	next := deadline + int64(add)*60
	if next > LifeLimit(opened) {
		return 0, ErrLife
	}
	return next, ""
}

// CleanPath strips a leading slash and a query string from a Render path.
func CleanPath(path string) string {
	for len(path) > 0 && path[0] == '/' {
		path = path[1:]
	}
	for i := 0; i < len(path); i++ {
		if path[i] == '?' {
			return path[:i]
		}
	}
	return path
}

// HostCapMessage is the panic text when a host already has MaxOpenPerHost
// tables that are still open.
func HostCapMessage() string {
	return "you already have " + strconv.Itoa(MaxOpenPerHost) + " open tables"
}

func scanText(s string, min, max int, ok func(rune) bool, errLen, errChar, errEdge, errGap string) string {
	n := 0
	prevSpace := false
	var first, last rune
	for _, r := range s {
		n++
		if n == 1 {
			first = r
		}
		last = r
		if r > 127 || !ok(r) {
			return errChar
		}
		if r == ' ' && prevSpace {
			return errGap
		}
		prevSpace = r == ' '
	}
	if n < min || n > max {
		return errLen
	}
	if first == ' ' || last == ' ' {
		return errEdge
	}
	return ""
}

func topicChar(r rune) bool {
	if letterOrDigit(r) || r == ' ' {
		return true
	}
	switch r {
	case '.', ',', '\'', '!', '?', '-', ':', '#', '&':
		return true
	default:
		return false
	}
}

func nameChar(r rune) bool {
	return letterOrDigit(r) || r == ' ' || r == '-' || r == '_'
}

func letterOrDigit(r rune) bool {
	if r >= 'a' && r <= 'z' {
		return true
	}
	if r >= 'A' && r <= 'Z' {
		return true
	}
	return r >= '0' && r <= '9'
}
