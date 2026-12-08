package electionlogic

import (
	"errors"
	"unicode/utf8"
)

const (
	MinSlugLen      = 3
	MaxSlugLen      = 32
	MaxNameLen      = 64
	MaxStatementLen = 280
	MaxReasonLen    = 280
)

var (
	ErrSlugLength     = errors.New("slug must be 3 to 32 characters")
	ErrSlugCharacters = errors.New("slug may only use a-z, 0-9 and -")
	ErrTextEmpty      = errors.New("text cannot be empty")
	ErrTextTooLong    = errors.New("text is too long")
	ErrTextNewline    = errors.New("text cannot contain line breaks")
	ErrTextInvalid    = errors.New("text is not valid UTF-8")
)

// ValidateSlug implements ^[a-z0-9-]{3,32}$ without regexp. Slugs are used
// in page paths and in the canonical ballot string, so the alphabet is small.
func ValidateSlug(s string) error {
	if len(s) < MinSlugLen || len(s) > MaxSlugLen {
		return ErrSlugLength
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') {
			return ErrSlugCharacters
		}
	}
	return nil
}

// ValidateText checks a one-line, non-empty text of at most max characters.
// Used for organisation names, candidate statements and cancel reasons.
func ValidateText(s string, max int) error {
	if !utf8.ValidString(s) {
		return ErrTextInvalid
	}
	n := utf8.RuneCountInString(s)
	if n == 0 {
		return ErrTextEmpty
	}
	if n > max {
		return ErrTextTooLong
	}
	for i := 0; i < len(s); i++ {
		if s[i] == '\n' || s[i] == '\r' {
			return ErrTextNewline
		}
	}
	return nil
}
