package sealwax

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"strconv"
	"strings"
)

// Preimage returns the exact byte string that is hashed into a commitment.
// It is exported so that clients and tests can check their own encoder.
func Preimage(roundID string, who address, value, salt string) string {
	return Scheme + "|" + roundID + "|" + string(who) + "|" +
		strconv.Itoa(len(value)) + "|" + value + "|" + salt
}

// Commitment returns the lowercase hex SHA-256 seal of value for who in
// round roundID. Computing it on-chain (e.g. through a query) reveals the
// value to the node you query: prefer computing it locally, see package docs.
func Commitment(roundID string, who address, value, salt string) string {
	return hex.EncodeToString(sum(Preimage(roundID, who, value, salt)))
}

// Verify reports whether (value, salt) opens commitment for who in roundID.
func Verify(roundID string, who address, value, salt, commitment string) bool {
	seal, ok := normalizeSeal(commitment)
	if !ok || !ValidSalt(salt) {
		return false
	}
	return Commitment(roundID, who, value, salt) == seal
}

// ValidSalt reports whether salt has an acceptable length and charset.
// The charset is shell- and URL-safe on purpose.
func ValidSalt(salt string) bool {
	if len(salt) < MinSaltLen || len(salt) > MaxSaltLen {
		return false
	}
	for i := 0; i < len(salt); i++ {
		c := salt[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
			return false
		}
	}
	return true
}

// normalizeSeal lowercases and validates a 64-char hex commitment.
func normalizeSeal(s string) (string, bool) {
	if len(s) != 64 {
		return "", false
	}
	s = strings.ToLower(s)
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return "", false
		}
	}
	return s, true
}

func sum(s string) []byte {
	h := sha256.Sum256([]byte(s))
	return h[:]
}

// Draw returns a uniformly distributed integer in [0, n) derived from seed
// and label. Different labels give independent draws from the same seed
// (e.g. label = "die/1/" + address). Rejection sampling removes modulo bias.
// It panics if n <= 0.
func Draw(seed []byte, label string, n int) int {
	if n <= 0 {
		panic("sealwax: Draw needs n > 0")
	}
	bound := uint64(n)
	// 2^64 mod bound; values below it would bias the result.
	rem := (^uint64(0)%bound + 1) % bound
	base := string(seed) + "|" + label + "|"
	for ctr := 0; ; ctr++ {
		h := sha256.Sum256([]byte(base + strconv.Itoa(ctr)))
		x := binary.BigEndian.Uint64(h[:8])
		if x >= rem {
			return int(x % bound)
		}
	}
}

// Shuffle returns a uniformly random permutation of [0, n) derived from
// seed and label (Fisher–Yates driven by Draw).
func Shuffle(seed []byte, label string, n int) []int {
	p := make([]int, n)
	for i := range p {
		p[i] = i
	}
	for i := n - 1; i > 0; i-- {
		j := Draw(seed, label+"/"+strconv.Itoa(i), i+1)
		p[i], p[j] = p[j], p[i]
	}
	return p
}
