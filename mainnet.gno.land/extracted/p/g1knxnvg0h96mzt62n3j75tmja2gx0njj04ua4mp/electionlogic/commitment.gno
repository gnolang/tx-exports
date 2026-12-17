package electionlogic

import (
	"crypto/sha256"
	"errors"
	"strings"
)

// CommitmentVersion prefixes every canonical ballot string. Changing the
// format means changing this prefix, so old and new commitments never collide.
const CommitmentVersion = "chapter/v1"

const (
	MinSaltLen = 16
	MaxSaltLen = 128
)

var (
	ErrSaltTooShort   = errors.New("salt must be at least 16 characters")
	ErrSaltTooLong    = errors.New("salt must be at most 128 characters")
	ErrSaltCharacters = errors.New("salt may only use letters, digits, - and _")
)

// Canonical builds the exact string that is hashed for a sealed ballot:
// chapter/v1|<orgSlug>|<electionID>|<voterAddress>|<candidateAddress>|<salt>
func Canonical(orgSlug, electionID, voter, candidate, salt string) string {
	return strings.Join([]string{CommitmentVersion, orgSlug, electionID, voter, candidate, salt}, "|")
}

// Commitment returns the lowercase hex sha256 of the canonical string.
func Commitment(orgSlug, electionID, voter, candidate, salt string) string {
	return HashHex(Canonical(orgSlug, electionID, voter, candidate, salt))
}

// HashHex hashes s with sha256 and returns 64 lowercase hex characters.
func HashHex(s string) string {
	sum := sha256.Sum256([]byte(s))
	return HexEncode(sum[:])
}

const hexDigits = "0123456789abcdef"

// HexEncode is a small local lowercase hex encoder, kept here so the hash
// format does not depend on any other package.
func HexEncode(b []byte) string {
	out := make([]byte, len(b)*2)
	for i, c := range b {
		out[i*2] = hexDigits[c>>4]
		out[i*2+1] = hexDigits[c&0x0f]
	}
	return string(out)
}

// ValidateSalt enforces length and an alphabet without "|", so the canonical
// string can never be split two ways.
func ValidateSalt(salt string) error {
	if len(salt) < MinSaltLen {
		return ErrSaltTooShort
	}
	if len(salt) > MaxSaltLen {
		return ErrSaltTooLong
	}
	for i := 0; i < len(salt); i++ {
		c := salt[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_'
		if !ok {
			return ErrSaltCharacters
		}
	}
	return nil
}

// IsCommitmentFormat reports whether s is exactly 64 lowercase hex characters.
func IsCommitmentFormat(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}
