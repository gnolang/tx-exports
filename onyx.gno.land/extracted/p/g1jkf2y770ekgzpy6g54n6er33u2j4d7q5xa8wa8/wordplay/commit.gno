package wordplay

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strings"
)

// CommitDomain prefixes every commitment, so a hash made for this scheme
// can never be replayed as a hash for another one.
const CommitDomain = "waxword:v1:"

// Salts must be long enough that nobody can brute-force the answer: with
// only a few thousand five-letter words, an unsalted hash of a word is no
// secret at all.
const (
	MinSaltLen = 12
	MaxSaltLen = 64
)

var (
	ErrSalt       = errors.New("salt must be 12-64 characters from a-z A-Z 0-9 - _")
	ErrCommitment = errors.New("commitment must be 64 lowercase hex characters (sha256)")
)

// Commit returns hex(sha256("waxword:v1:" + word + ":" + salt)).
//
// Compute it off-chain, e.g.
//
//	printf 'waxword:v1:%s:%s' crane my-long-secret-salt | sha256sum
func Commit(word, salt string) string {
	h := sha256.Sum256([]byte(CommitDomain + word + ":" + salt))
	return hex.EncodeToString(h[:])
}

// ValidSalt checks a reveal salt.
func ValidSalt(s string) error {
	if len(s) < MinSaltLen || len(s) > MaxSaltLen {
		return ErrSalt
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_'
		if !ok {
			return ErrSalt
		}
	}
	return nil
}

// NormalizeCommitment lowercases and validates a hex sha256 string.
func NormalizeCommitment(c string) (string, error) {
	c = strings.ToLower(strings.TrimSpace(c))
	if len(c) != 64 {
		return "", ErrCommitment
	}
	for i := 0; i < len(c); i++ {
		if !((c[i] >= '0' && c[i] <= '9') || (c[i] >= 'a' && c[i] <= 'f')) {
			return "", ErrCommitment
		}
	}
	return c, nil
}

// Opens reports whether word+salt open the commitment.
func Opens(commitment, word, salt string) bool {
	return Commit(word, salt) == commitment
}

// Audit replays a commit-reveal game: given the revealed answer, it
// recomputes the marks for every guess and returns the index of the first
// round whose claimed marks differ, or -1 if the setter was honest
// throughout. Claimed marks that are "" (not answered yet) are skipped.
func Audit(answer string, guesses, claimed []string) int {
	for r := range guesses {
		if r >= len(claimed) || claimed[r] == "" {
			continue
		}
		if Score(guesses[r], answer) != claimed[r] {
			return r
		}
	}
	return -1
}
