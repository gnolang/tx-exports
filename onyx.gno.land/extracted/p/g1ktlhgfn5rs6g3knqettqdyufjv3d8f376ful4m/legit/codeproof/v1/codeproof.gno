// Package codeproof holds pure helpers for Legit: code hashing, Merkle
// leaf/verify (sorted-pair, odd node promoted) and commit-reveal.
// No state, no panics on malformed input: Verify returns false.
package codeproof

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

const (
	MaxLeaves = 131072
	maxDepth  = 17 // 2^17 = 131072
)

func sum(b []byte) []byte {
	s := sha256.Sum256(b)
	return s[:]
}

// HashCode returns lowercase hex of sha256(code).
func HashCode(code string) string {
	return hex.EncodeToString(sum([]byte(code)))
}

// LeafHash returns sha256("legit/v1|" + batchID + "|" + index + "|" + hHex) (32 raw bytes).
func LeafHash(batchID string, index int, hHex string) []byte {
	return sum([]byte("legit/v1|" + batchID + "|" + strconv.Itoa(index) + "|" + hHex))
}

func less(a, b []byte) bool {
	for i := 0; i < len(a) && i < len(b); i++ {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return len(a) < len(b)
}

func equal(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func parent(a, b []byte) []byte {
	if less(b, a) {
		a, b = b, a
	}
	buf := make([]byte, 0, len(a)+len(b))
	buf = append(buf, a...)
	buf = append(buf, b...)
	return sum(buf)
}

// IsHashHex reports whether s is exactly 64 lowercase hex characters.
func IsHashHex(s string) bool {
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

// Verify checks that the leaf for (batchID, index, hHex) is in the tree with
// rootHex, given proofHex (sibling hashes, leaf level first, concatenated hex).
// Malformed input returns false and never panics.
func Verify(rootHex, batchID string, index int, hHex, proofHex string) bool {
	if index < 0 || index >= MaxLeaves {
		return false
	}
	if !IsHashHex(rootHex) || !IsHashHex(hHex) {
		return false
	}
	if len(proofHex)%64 != 0 || len(proofHex) > maxDepth*64 {
		return false
	}
	root, err := hex.DecodeString(rootHex)
	if err != nil {
		return false
	}
	proof, err := hex.DecodeString(proofHex)
	if err != nil {
		return false
	}
	node := LeafHash(batchID, index, hHex)
	for i := 0; i < len(proof); i += 32 {
		node = parent(node, proof[i:i+32])
	}
	return equal(node, root)
}

// Commit returns hex(sha256("legit/commit|" + code + "|" + callerAddr + "|" + nonce)).
func Commit(code, callerAddr, nonce string) string {
	return hex.EncodeToString(sum([]byte("legit/commit|" + code + "|" + callerAddr + "|" + nonce)))
}
