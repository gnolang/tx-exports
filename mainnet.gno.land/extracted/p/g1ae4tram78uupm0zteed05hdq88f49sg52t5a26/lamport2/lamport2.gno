// Package lamport2 verifies dual-tree Lamport one-time signatures.
//
// An account owns two independent Merkle trees of 64 one-time Lamport keys.
// The SHA-256 tree uses SHA-256 and nothing else for the signed digest, the
// key elements, the leaves and the inner nodes; the Keccak-256 tree uses
// Keccak-256 and nothing else. A signature is two single-tree signatures of
// the same message by the same leaf index, and both must verify, so breaking
// one hash function is not enough to forge.
//
// Single-tree signature of a message m by leaf L (H is the tree's hash):
//
//	d       = H(m)                              the 256 signed bits, MSB first
//	secret  = x[i][v]                           32 random bytes, i<256, v in {0,1}
//	element = H(x[i][v])                        public key element
//	pk      = element[0][0] || element[0][1] || element[1][0] || ...   (512 x 32 bytes)
//	leaf    = H(0x00 || pk)
//	node    = H(0x01 || left || right)          6 levels up to the root
//
// The signature reveals x[i][d_i] for every bit i, the public element of the
// other value, and the six Merkle siblings. Proof bytes, in this order:
//
//	SHA-256 tree:     sig (256x32) | other (256x32) | path (6x32)
//	Keccak-256 tree:  sig (256x32) | other (256x32) | path (6x32)
//
// 33,152 bytes in all. See gno/BUILD_V4.md for a worked example.
package lamport2

import (
	"crypto/keccak256"
	"crypto/sha256"
	"errors"
)

const (
	// Leaves is the number of one-time keys under one root pair.
	Leaves = 64
	// Depth is the Merkle path length (log2 Leaves).
	Depth = 6
	// Bits is the number of signed digest bits.
	Bits = 256
	// HashLen is the size of every hash value.
	HashLen = 32
	// SigLen is the revealed secrets of one tree: 32 bytes per bit.
	SigLen = Bits * HashLen
	// OtherLen is the unrevealed public elements of one tree: 32 bytes per bit.
	OtherLen = Bits * HashLen
	// PathLen is the Merkle siblings of one tree.
	PathLen = Depth * HashLen
	// TreeLen is the proof bytes of one tree.
	TreeLen = SigLen + OtherLen + PathLen
	// ProofLen is the length of a full proof: the SHA-256 tree, then the Keccak-256 tree.
	ProofLen = 2 * TreeLen
)

// Hash is SHA-256 (kec false) or Keccak-256 (kec true) of b.
func Hash(kec bool, b []byte) []byte {
	if kec {
		s := keccak256.Sum256(b)
		return s[:]
	}
	s := sha256.Sum256(b)
	return s[:]
}

// Digest is the 32 bytes whose bits a tree signs: H(msg).
func Digest(kec bool, msg []byte) []byte { return Hash(kec, msg) }

// Element is the public key element of a secret: H(x).
func Element(kec bool, x []byte) []byte { return Hash(kec, x) }

// verifyTree checks one tree's part t (TreeLen bytes) against its root.
func verifyTree(kec bool, d []byte, leaf int, t []byte, root []byte) error {
	sig := t[:SigLen]
	other := t[SigLen : SigLen+OtherLen]
	path := t[SigLen+OtherLen:]
	// Rebuild the one-time public key; byte 0 is the leaf domain tag 0x00.
	pk := make([]byte, 1+2*Bits*HashLen)
	for i := 0; i < Bits; i++ {
		b := int(d[i>>3]>>(7-uint(i&7))) & 1
		j := i * HashLen
		o := 1 + (2*i+b)*HashLen
		copy(pk[o:o+HashLen], Hash(kec, sig[j:j+HashLen]))
		o = 1 + (2*i+1-b)*HashLen
		copy(pk[o:o+HashLen], other[j:j+HashLen])
	}
	node := Hash(kec, pk)
	buf := make([]byte, 1+2*HashLen)
	buf[0] = 1
	pos := leaf
	for l := 0; l < Depth; l++ {
		sib := path[l*HashLen : (l+1)*HashLen]
		if pos&1 == 0 {
			copy(buf[1:1+HashLen], node)
			copy(buf[1+HashLen:], sib)
		} else {
			copy(buf[1:1+HashLen], sib)
			copy(buf[1+HashLen:], node)
		}
		node = Hash(kec, buf)
		pos >>= 1
	}
	if string(node) != string(root) {
		return errors.New("root mismatch")
	}
	return nil
}

// Check verifies a dual-tree signature and returns nil, or an error naming
// the failed step. It never panics on malformed input.
//
//	msg      the signed message
//	leaf     index of the one-time key, 0..63 (the caller must refuse leaf reuse)
//	proof    ProofLen bytes: SHA-256 tree part, then Keccak-256 tree part
//	rootSha  the 32-byte SHA-256 Merkle root
//	rootKec  the 32-byte Keccak-256 Merkle root
func Check(msg []byte, leaf int, proof []byte, rootSha, rootKec []byte) error {
	if leaf < 0 || leaf >= Leaves {
		return errors.New("leaf out of range")
	}
	if len(proof) != ProofLen {
		return errors.New("proof must be exactly 33152 bytes")
	}
	if len(rootSha) != HashLen || len(rootKec) != HashLen {
		return errors.New("bad root length")
	}
	if err := verifyTree(false, Hash(false, msg), leaf, proof[:TreeLen], rootSha); err != nil {
		return errors.New("SHA-256 tree: " + err.Error())
	}
	if err := verifyTree(true, Hash(true, msg), leaf, proof[TreeLen:], rootKec); err != nil {
		return errors.New("Keccak-256 tree: " + err.Error())
	}
	return nil
}

// Verify is Check as a bool.
func Verify(msg []byte, leaf int, proof []byte, rootSha, rootKec []byte) bool {
	return Check(msg, leaf, proof, rootSha, rootKec) == nil
}
