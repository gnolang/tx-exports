package rule

// Package rule holds the pure, stateless pieces of BreakIt:
// the Check type every bounty uses, the seal (commit) hash, input
// validation and the escaping helpers that keep untrusted text safe
// in markdown pages and JSON replies.

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

// Check returns true when the input BREAKS the rule.
// It must be deterministic: it must not read time, height, caller or
// any state. Write it in a /p/ package so it has no realm authority.
type Check func(input string) bool

// SealVersion is the fixed prefix inside every seal message.
const SealVersion = "breakit/v1"

// SaltLen is the exact length of a salt: 32 random bytes as lowercase hex.
const SaltLen = 64

// SealMessage builds the exact bytes that get hashed into a seal.
// Every field before input has no "|" in it, input is preceded by its
// exact byte length, and the salt is fixed-length hex at the end, so two
// different tuples can never give the same message.
func SealMessage(chainID, hubPath string, bountyID uint64, hunter, input, saltHex string) string {
	return SealVersion + "|" + chainID + "|" + hubPath + "|" +
		strconv.FormatUint(bountyID, 10) + "|" + hunter + "|" +
		strconv.Itoa(len(input)) + "|" + input + "|" + saltHex
}

// SealHash returns lowercase hex(sha256(SealMessage(...))).
// Compute it locally (Studio or gno run), never through a public RPC.
func SealHash(chainID, hubPath string, bountyID uint64, hunter, input, saltHex string) string {
	sum := sha256.Sum256([]byte(SealMessage(chainID, hubPath, bountyID, hunter, input, saltHex)))
	return hex.EncodeToString(sum[:])
}

// IsLowerHex reports whether s has exactly n lowercase hex characters.
func IsLowerHex(s string, n int) bool {
	if len(s) != n {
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

// ValidSalt reports whether s is exactly 64 lowercase hex characters.
func ValidSalt(s string) bool { return IsLowerHex(s, SaltLen) }

// ValidSeal reports whether s looks like a seal (64 lowercase hex characters).
func ValidSeal(s string) bool { return IsLowerHex(s, 64) }
