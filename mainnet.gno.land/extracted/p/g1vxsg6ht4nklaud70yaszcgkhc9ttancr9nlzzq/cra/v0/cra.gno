// Package commitreveal runs the commit-reveal lifecycle for any sealed choice: a commit window
// in which participants submit only a hash, then a reveal window in which they open it with the
// value and salt. Games with secret picks, sealed-bid auctions and private votes can import it
// instead of writing window checks, hashing and reveal tracking by hand.
//
// A Session holds no coins and no global state. The importing realm stores the session (for
// example inside its own round struct), passes the block time to every call, and decides what
// the revealed values mean: who wins, who pays, who forfeits.
//
//	s := commitreveal.New(now, 3600, 3600)
//	err := s.Commit(now, caller, hash)          // hash = commitreveal.Hash(value, salt), made off-chain
//	err = s.Reveal(now, caller, value, salt)    // in the reveal window
//	for _, o := range s.Revealed() { ... }      // opened values, in commit order
//	late := s.Unrevealed()                      // committed but never opened
package cra

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
)

// Phase of a session at a point in time.
type Phase int

const (
	CommitPhase Phase = iota // commits are accepted
	RevealPhase              // reveals are accepted
	ClosedPhase              // both windows are over
)

var (
	ErrCommitClosed     = errors.New("commit window closed")
	ErrBadHash          = errors.New("commit must be 64 hex chars")
	ErrAlreadyCommitted = errors.New("already committed")
	ErrNotRevealWindow  = errors.New("not in reveal window")
	ErrNotCommitted     = errors.New("not a player in this session")
	ErrAlreadyRevealed  = errors.New("already revealed")
	ErrMismatch         = errors.New("reveal does not match commit")
)

// Hash returns hex(sha256("<value>:<salt>")), the value a participant commits.
// Clients compute it off-chain so the value never appears on chain before the reveal.
func Hash(value, salt string) string {
	sum := sha256.Sum256([]byte(value + ":" + salt))
	return hex.EncodeToString(sum[:])
}

// Verify reports whether value and salt open the given commit hash.
func Verify(hash, value, salt string) bool {
	return Hash(value, salt) == hash
}


func isHex64(h string) bool {
	if len(h) != 64 {
		return false
	}
	for _, c := range h {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F') {
			return false
		}
	}
	return true
}
