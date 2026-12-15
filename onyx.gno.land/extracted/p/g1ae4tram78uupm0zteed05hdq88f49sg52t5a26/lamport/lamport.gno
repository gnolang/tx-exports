// Package lamport verifies dual-root Lamport one-time signatures: 64 one-time
// keys committed in two Merkle trees, one hashed with SHA-256 and one with
// Keccak-256. See README.md for the exact byte formats.
package lamport

import (
	"bytes"
	"crypto/keccak256"
	"crypto/sha256"
	"errors"
)

const (
	// Leaves is the number of one-time keys under one root pair.
	Leaves = 64
	// Depth is the Merkle path length (log2 Leaves).
	Depth = 6
	// Bits is the number of signed digest bits (and Lamport key pairs).
	Bits = 256
	// HashLen is the size of every hash value.
	HashLen = 32
	// SigLen is len(sig): one 32-byte preimage per digest bit.
	SigLen = Bits * HashLen
	// OtherLen is len(other): the 32-byte unrevealed public element per bit.
	OtherLen = Bits * HashLen
	// PathLen is the length of each Merkle path (Depth siblings).
	PathLen = Depth * HashLen
)

func sha(b []byte) []byte    { s := sha256.Sum256(b); return s[:] }
func keccak(b []byte) []byte { s := keccak256.Sum256(b); return s[:] }

// Digest is the 32-byte value whose bits are signed: keccak256(sha256(msg)).
func Digest(msg []byte) []byte { return keccak(sha(msg)) }

// Element is the one-way function applied to a secret preimage to form a
// public key element: keccak256(sha256(x)). Inverting it needs a preimage
// attack on BOTH hash functions (see README).
func Element(x []byte) []byte { return keccak(sha(x)) }

func digestBit(d []byte, i int) int { return int(d[i/8]>>(7-uint(i%8))) & 1 }

// Check verifies a signature and returns nil, or an error naming the failed step.
//
//	msg      the signed message (its Digest is signed)
//	leaf     index of the one-time key, 0..63 (the realm must refuse leaf reuse)
//	sig      256*32 bytes: preimage x_i of the public element selected by digest bit i
//	other    256*32 bytes: the public element NOT selected by digest bit i
//	pathSha  6*32 bytes: sibling hashes bottom-up in the SHA-256 tree
//	pathKec  6*32 bytes: sibling hashes bottom-up in the Keccak-256 tree
//	rootSha, rootKec  the 32-byte roots stored by the realm
func Check(msg []byte, leaf uint8, sig, other, pathSha, pathKec, rootSha, rootKec []byte) error {
	if leaf >= Leaves {
		return errors.New("leaf out of range")
	}
	if len(sig) != SigLen || len(other) != OtherLen {
		return errors.New("bad signature or unrevealed-element length")
	}
	if len(pathSha) != PathLen || len(pathKec) != PathLen {
		return errors.New("bad Merkle path length")
	}
	if len(rootSha) != HashLen || len(rootKec) != HashLen {
		return errors.New("bad root length")
	}
	d := Digest(msg)
	// Rebuild the one-time public key: 512 elements, element 2i+b for bit value b.
	pk := make([]byte, 2*Bits*HashLen)
	for i := 0; i < Bits; i++ {
		b := digestBit(d, i)
		copy(pk[(2*i+b)*HashLen:], Element(sig[i*HashLen:(i+1)*HashLen]))
		copy(pk[(2*i+1-b)*HashLen:], other[i*HashLen:(i+1)*HashLen])
	}
	nodeS := sha(append([]byte{0}, pk...))
	nodeK := keccak(append([]byte{0}, pk...))
	pos := int(leaf)
	for l := 0; l < Depth; l++ {
		sibS := pathSha[l*HashLen : (l+1)*HashLen]
		sibK := pathKec[l*HashLen : (l+1)*HashLen]
		if pos&1 == 0 {
			nodeS = sha(append(append([]byte{1}, nodeS...), sibS...))
			nodeK = keccak(append(append([]byte{1}, nodeK...), sibK...))
		} else {
			nodeS = sha(append(append([]byte{1}, sibS...), nodeS...))
			nodeK = keccak(append(append([]byte{1}, sibK...), nodeK...))
		}
		pos >>= 1
	}
	if !bytes.Equal(nodeS, rootSha) {
		return errors.New("SHA-256 root mismatch")
	}
	if !bytes.Equal(nodeK, rootKec) {
		return errors.New("Keccak-256 root mismatch")
	}
	return nil
}

// Verify is Check as a bool. It never panics on malformed input.
func Verify(msg []byte, leaf uint8, sig, other, pathSha, pathKec, rootSha, rootKec []byte) bool {
	return Check(msg, leaf, sig, other, pathSha, pathKec, rootSha, rootKec) == nil
}

func flatten(parts [][]byte, n int) []byte {
	if len(parts) != n {
		return nil
	}
	out := make([]byte, 0, n*HashLen)
	for _, p := range parts {
		if len(p) != HashLen {
			return nil
		}
		out = append(out, p...)
	}
	return out
}

// VerifySlices is Verify for slice-of-32-byte-values arguments:
// sig and other have 256 entries, pathSha and pathKec have 6.
func VerifySlices(msg []byte, leaf uint8, sig, other, pathSha, pathKec [][]byte, rootSha, rootKec []byte) bool {
	return Verify(msg, leaf, flatten(sig, Bits), flatten(other, Bits), flatten(pathSha, Depth), flatten(pathKec, Depth), rootSha, rootKec)
}
