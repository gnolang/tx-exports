// Package commitments provides salted SHA-256 commitments for commit-reveal flows.
package commitments

import (
	"crypto/sha256"
	"encoding/binary"
)

type Digest [32]byte

// Commit binds the opening to a domain such as a realm, round, and wallet.
// The caller chooses a random salt offchain and keeps it private until reveal.
func Commit(domain string, payload []byte, salt [32]byte) (Digest, bool) {
	if domain == "" {
		return Digest{}, false
	}
	var size [8]byte
	binary.BigEndian.PutUint64(size[:], uint64(len(domain)))
	input := append([]byte("realm-kit/commitment/v1\x00"), size[:]...)
	input = append(input, []byte(domain)...)
	input = append(input, salt[:]...)
	input = append(input, payload...)
	return Digest(sha256.Sum256(input)), true
}

func Verify(expected Digest, domain string, payload []byte, salt [32]byte) bool {
	actual, ok := Commit(domain, payload, salt)
	return ok && actual == expected
}
