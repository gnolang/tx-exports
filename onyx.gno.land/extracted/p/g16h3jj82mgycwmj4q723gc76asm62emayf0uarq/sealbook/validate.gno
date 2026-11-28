package sealbook

import (
	"errors"
	"strings"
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

// cleanLine trims s and rejects control characters (newlines included), so a
// note or claim can never break out of its Markdown line.
func cleanLine(s string) (string, error) {
	s = strings.TrimSpace(s)
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return "", ErrControlChars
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

// EscapeMarkdown backslash-escapes characters that Markdown or gnoweb would
// interpret, so user text renders literally (no injected links or images).
func EscapeMarkdown(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '<', '>', '#', '+', '-', '.', '!', '|', '~', '$', '&':
			b.WriteRune('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}
