// Package merkle verifies ordered SHA-256 proofs for allowlists and claims.
package merkle

import "crypto/sha256"

type Digest [32]byte

// Leaf hashes the canonical leaf bytes with the leaf domain separator.
func Leaf(data []byte) Digest {
	input := make([]byte, 1+len(data))
	copy(input[1:], data)
	return Digest(sha256.Sum256(input))
}

// Parent hashes two ordered children with the branch domain separator.
func Parent(left, right Digest) Digest {
	var input [65]byte
	input[0] = 1
	copy(input[1:33], left[:])
	copy(input[33:], right[:])
	return Digest(sha256.Sum256(input[:]))
}

// Verify walks siblings from the leaf to the root using the low bits of index
// to determine child order. A proof must account for every set bit in index.
func Verify(root, leaf Digest, index uint64, siblings []Digest) bool {
	if len(siblings) > 64 {
		return false
	}
	for _, sibling := range siblings {
		if index&1 == 0 {
			leaf = Parent(leaf, sibling)
		} else {
			leaf = Parent(sibling, leaf)
		}
		index >>= 1
	}
	return index == 0 && leaf == root
}
