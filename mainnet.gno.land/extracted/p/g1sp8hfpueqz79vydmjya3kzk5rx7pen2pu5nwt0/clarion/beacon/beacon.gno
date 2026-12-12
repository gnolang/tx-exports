// Package beacon holds the pure, stateless randomness math behind
// r/clarion/beacon. Nothing here touches chain state, so every function
// is independently unit-testable and independently re-computable by anyone
// who wants to check a result instead of trusting it.
package beacon

import (
	"crypto/sha256"
	"encoding/binary"
)

// Combine folds any number of public entropy sources into one 32-byte
// output. Order matters and is part of the public contract: callers and
// verifiers must fold sources in the same order to get the same result.
// This is also the commitment function: a commit is Combine(secret, salt).
//
// Each source is length-prefixed before hashing. Without that, Combine("ab",
// "c") and Combine("a", "bc") would hash the same bytes and collide — a real
// gap in a commit function, not just a style nit. Gno's crypto/sha256 only
// ships Sum256 (no streaming New/Write/Sum — see go-gno-compatibility), so
// everything is built into one buffer first instead of hashed incrementally.
func Combine(sources ...[]byte) [32]byte {
	var buf []byte
	var lenBytes [8]byte
	for _, s := range sources {
		binary.BigEndian.PutUint64(lenBytes[:], uint64(len(s)))
		buf = append(buf, lenBytes[:]...)
		buf = append(buf, s...)
	}
	return sha256.Sum256(buf)
}

// VerifyCommit checks that revealing (secret, salt) matches a commitment
// made earlier as Combine(secret, salt). Anyone can call this with public
// data to check the beacon's own work instead of trusting it.
func VerifyCommit(commit [32]byte, secret, salt []byte) bool {
	return Combine(secret, salt) == commit
}
