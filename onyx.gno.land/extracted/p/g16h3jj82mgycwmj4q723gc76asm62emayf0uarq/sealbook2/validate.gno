package sealbook2

import (
	"errors"
	"strings"
	"unicode"
	"unicode/utf8"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Limits on user-supplied text, in bytes.
const (
	HashLen     = 64  // sha256 as lowercase hex
	MaxNoteLen  = 140 // Record note
	MaxClaimLen = 80  // Attest claim
)

// SubjectKind tells what an attestation is about.
type SubjectKind int

const (
	SubjectHash    SubjectKind = iota + 1 // a sha256 hex digest
	SubjectAddress                        // a g1... account address
)

func (k SubjectKind) String() string {
	switch k {
	case SubjectHash:
		return "hash"
	case SubjectAddress:
		return "address"
	}
	return "unknown"
}

var (
	ErrBadHash        = errors.New("hash must be 64 lowercase hex characters (sha256)")
	ErrBadSubject     = errors.New("subject must be a g1 address or a sha256 hex hash")
	ErrNoteTooLong    = errors.New("note is too long (max 140 bytes)")
	ErrClaimEmpty     = errors.New("claim must not be empty")
	ErrClaimTooLong   = errors.New("claim is too long (max 80 bytes)")
	ErrControlChars   = errors.New("text must be a single line without control characters")
	ErrInvisibleChars = errors.New("text must not contain invisible, bidi or line-separator characters")
	ErrBadUTF8        = errors.New("text must be valid UTF-8")
	ErrDuplicate      = errors.New("you already recorded this hash")
	ErrDuplicateClaim = errors.New("you already have an active attestation with this claim on this subject")
	ErrUnknownID      = errors.New("unknown attestation id")
	ErrNotIssuer      = errors.New("only the original issuer can revoke this attestation")
	ErrAlreadyRevoked = errors.New("attestation is already revoked")
	ErrBadCaller      = errors.New("invalid caller address")
)

// ValidateHash reports whether h is a sha256 digest written as exactly 64
// lowercase hex characters. Uppercase is rejected on purpose so the same
// document always maps to the same key.
func ValidateHash(h string) error {
	if len(h) != HashLen {
		return ErrBadHash
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return ErrBadHash
		}
	}
	return nil
}

// IsHash is ValidateHash as a bool.
func IsHash(h string) bool { return ValidateHash(h) == nil }

// ParseSubject classifies an attestation subject.
func ParseSubject(s string) (SubjectKind, error) {
	if IsHash(s) {
		return SubjectHash, nil
	}
	if strings.HasPrefix(s, "g1") && address(s).IsValid() {
		return SubjectAddress, nil
	}
	return 0, ErrBadSubject
}

// cleanLine trims s and rejects anything that could make stored text render
// differently from what it says:
//
//   - invalid UTF-8;
//   - control characters (category Cc: ASCII controls, DEL, U+0080-U+009F
//     including NEL U+0085), so text can never break out of its line;
//   - line and paragraph separators (U+2028, U+2029);
//   - format characters (category Cf): bidi embeddings, overrides and
//     isolates (U+202A-U+202E, U+2066-U+2069), zero-width characters
//     (U+200B-U+200F), the BOM U+FEFF, soft hyphen and the rest of Cf.
//
// A notary must store exactly what it displays, so these are rejected rather
// than silently stripped.
func cleanLine(s string) (string, error) {
	if !utf8.ValidString(s) {
		return "", ErrBadUTF8
	}
	s = strings.TrimSpace(s)
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return "", ErrControlChars
		}
		if r < 0x80 {
			continue
		}
		if unicode.Is(unicode.Cc, r) {
			return "", ErrControlChars
		}
		if r == 0x2028 || r == 0x2029 || unicode.Is(unicode.Cf, r) {
			return "", ErrInvisibleChars
		}
	}
	return s, nil
}

// ValidateNote trims and checks a Record note. Empty notes are allowed.
func ValidateNote(note string) (string, error) {
	n, err := cleanLine(note)
	if err != nil {
		return "", err
	}
	if len(n) > MaxNoteLen {
		return "", ErrNoteTooLong
	}
	return n, nil
}

// ValidateClaim trims and checks an attestation claim. It must not be empty.
func ValidateClaim(claim string) (string, error) {
	c, err := cleanLine(claim)
	if err != nil {
		return "", err
	}
	if c == "" {
		return "", ErrClaimEmpty
	}
	if len(c) > MaxClaimLen {
		return "", ErrClaimTooLong
	}
	return c, nil
}

// Inline makes user text safe for an inline Markdown slot in gnoweb.
//
// It runs sanitize.InlineText (escapes inline-active CommonMark punctuation,
// strips bidi/zero-width characters, folds line breaks) and then defuses
// gnoweb's mention autolinker, which would otherwise turn "@name" into a
// /u/name link and " g1..." into an address link:
//
//   - every '@' becomes "\@" (a CommonMark escape that renders as '@');
//   - a space directly before "g1" becomes a no-break space (U+00A0), which
//     does not trigger the address parser.
//
// The result reads the same as the input but contains no links, images,
// mentions or formatting. Wrap each user string once.
func Inline(s string) string {
	s = sanitize.InlineText(s)
	s = strings.ReplaceAll(s, "@", "\\@")
	s = strings.ReplaceAll(s, " g1", "\u00a0g1")
	return s
}
