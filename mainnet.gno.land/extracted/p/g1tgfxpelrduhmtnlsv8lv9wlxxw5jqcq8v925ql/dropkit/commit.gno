package dropkit

import (
	"crypto/sha256"
	"encoding/hex"
)

// CommitDomain separates Sealed Drop commitments from any other sha256 use.
const CommitDomain = "sealeddrop/v1|"

// MinSecretLen is the shortest secret the realm will accept on reveal.
// The helper page generates 32 random bytes (64 hex characters).
const MinSecretLen = 16

// Commitment returns hex(sha256(CommitDomain + secret + "|" + payout)).
func Commitment(secret string, payout address) string {
	sum := sha256.Sum256([]byte(CommitDomain + secret + "|" + payout.String()))
	return hex.EncodeToString(sum[:])
}

// CheckReveal reports whether secret, revealed by payout, opens commitment.
func CheckReveal(commitment, secret string, payout address) bool {
	if len(secret) < MinSecretLen || !IsHex32(commitment) {
		return false
	}
	return Commitment(secret, payout) == commitment
}

// HashHex returns the lowercase hex sha256 of data. Handy in tests and for
// anyone who wants to recompute a content hash from inside Gno.
func HashHex(data string) string {
	sum := sha256.Sum256([]byte(data))
	return hex.EncodeToString(sum[:])
}
