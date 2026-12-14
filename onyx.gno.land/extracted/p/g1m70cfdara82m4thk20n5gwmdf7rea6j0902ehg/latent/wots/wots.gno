// Package wots implements a pure-Gno, post-quantum Winternitz One-Time Signature
// (WOTS+, w=16, n=32) hardened with a dual hash-function family (native
// crypto/sha256 + crypto/keccak256) in alignment with Gno.land's LAWS.md
// Quantum Proof Cryptography Roadmap.
//
// Security properties:
//   - Zero elliptic-curve or pairing assumptions (immune to Shor's algorithm).
//   - Alternating SHA-256 and Keccak-256 chain steps plus a dual-family root
//     commitment (SHA-256 + Keccak-256) protect against single-family breaks.
//   - 256-bit message digest (64 nibbles) + 3-nibble Winternitz checksum
//     (67 chains total -> 2,144-byte signature, 32-byte compact public key hash).
//   - Designed for single-spend shielded pool notes, where each note is spent
//     once and permanently invalidated by its nullifier.
package wots

import (
	"crypto/keccak256"
	"crypto/sha256"
)

const (
	// HashSize is the 32-byte digest width (256-bit classical / ~128-bit Grover PQ).
	HashSize = 32
	// WinternitzW is the Winternitz parameter w = 16 (4-bit base-16 digits).
	WinternitzW = 16
	// MaxStep is w - 1 = 15.
	MaxStep = WinternitzW - 1
	// Len1 is the number of 4-bit digits in a 256-bit message digest.
	Len1 = 64
	// Len2 is the number of 4-bit digits in the Winternitz checksum (max 64*15 = 960 < 16^3).
	Len2 = 3
	// Chains is the total number of WOTS+ hash chains (67).
	Chains = Len1 + Len2
	// SigSize is the exact byte length of a WOTS+ signature (67 * 32 = 2,144 bytes).
	SigSize = Chains * HashSize
)

var (
	domainMsg   = []byte("latent-wots-msg-v1|")
	domainSK    = []byte("latent-wots-sk-v1|")
	domainStepS = []byte("latent-wots-step-sha-v1|")
	domainStepK = []byte("latent-wots-step-kec-v1|")
	domainPKS   = []byte("latent-wots-pk-sha-v1|")
	domainPKK   = []byte("latent-wots-pk-kec-v1|")
	domainPKFin = []byte("latent-wots-pk-dual-v1|")
)

// chainStep advances a single WOTS+ chain element by one step using alternating
// SHA-256 (even steps) and Keccak-256 (odd steps) with explicit domain,
// randomization pubSeed, chain index, and step counter separation.
func chainStep(pubSeed [32]byte, chainIdx byte, step byte, val [32]byte) [32]byte {
	var buf [24 + 32 + 2 + 32]byte
	if step&1 == 0 {
		copy(buf[0:24], domainStepS)
		copy(buf[24:56], pubSeed[:])
		buf[56] = chainIdx
		buf[57] = step
		copy(buf[58:90], val[:])
		return sha256.Sum256(buf[:])
	}
	copy(buf[0:24], domainStepK)
	copy(buf[24:56], pubSeed[:])
	buf[56] = chainIdx
	buf[57] = step
	copy(buf[58:90], val[:])
	return keccak256.Sum256(buf[:])
}

// chain advances val from startStep for steps iterations (startStep + steps <= MaxStep).
func chain(pubSeed [32]byte, chainIdx byte, startStep byte, steps byte, val [32]byte) [32]byte {
	cur := val
	for s := byte(0); s < steps; s++ {
		cur = chainStep(pubSeed, chainIdx, startStep+s, cur)
	}
	return cur
}

// messageDigits hashes msg with domain separation and expands it into 67 base-16
// Winternitz digits (64 digest nibbles + 3 checksum nibbles).
func messageDigits(msg []byte) [Chains]byte {
	buf := make([]byte, len(domainMsg)+len(msg))
	copy(buf, domainMsg)
	copy(buf[len(domainMsg):], msg)
	digest := sha256.Sum256(buf)

	var digits [Chains]byte
	csum := uint16(0)
	for i := 0; i < HashSize; i++ {
		hi := (digest[i] >> 4) & 0x0f
		lo := digest[i] & 0x0f
		digits[2*i] = hi
		digits[2*i+1] = lo
		csum += uint16(MaxStep-hi) + uint16(MaxStep-lo)
	}
	digits[64] = byte((csum >> 8) & 0x0f)
	digits[65] = byte((csum >> 4) & 0x0f)
	digits[66] = byte(csum & 0x0f)
	return digits
}

// commitPublicKeyEndpoints folds the 67 chain endpoints under BOTH SHA-256 and
// Keccak-256 and combines the two roots into a compact 32-byte public key hash.
func commitPublicKeyEndpoints(pubSeed [32]byte, endpoints *[Chains][32]byte) [32]byte {
	const headerLen = 22
	raw := make([]byte, headerLen+HashSize+Chains*HashSize)

	copy(raw[0:headerLen], domainPKS)
	copy(raw[headerLen:headerLen+HashSize], pubSeed[:])
	off := headerLen + HashSize
	for i := 0; i < Chains; i++ {
		copy(raw[off:off+HashSize], endpoints[i][:])
		off += HashSize
	}
	shaRoot := sha256.Sum256(raw)

	copy(raw[0:headerLen], domainPKK)
	kecRoot := keccak256.Sum256(raw)

	var fin [23 + 32 + 32]byte
	copy(fin[0:23], domainPKFin)
	copy(fin[23:55], shaRoot[:])
	copy(fin[55:87], kecRoot[:])
	return sha256.Sum256(fin[:])
}

// deriveSecretChainElement deterministically derives the secret starting value
// for chain i from a 32-byte master secret seed.
func deriveSecretChainElement(skSeed [32]byte, chainIdx byte) [32]byte {
	var buf [18 + 32 + 1]byte
	copy(buf[0:18], domainSK)
	copy(buf[18:50], skSeed[:])
	buf[50] = chainIdx
	return sha256.Sum256(buf[:])
}

// DerivePublicKeyHash derives the 32-byte dual-hash WOTS+ public key hash from
// (skSeed, pubSeed). Intended for off-chain clients and deterministic tests.
func DerivePublicKeyHash(skSeed [32]byte, pubSeed [32]byte) [32]byte {
	var endpoints [Chains][32]byte
	for i := 0; i < Chains; i++ {
		sk := deriveSecretChainElement(skSeed, byte(i))
		endpoints[i] = chain(pubSeed, byte(i), 0, MaxStep, sk)
	}
	return commitPublicKeyEndpoints(pubSeed, &endpoints)
}

// Sign produces a 2,144-byte one-time WOTS+ signature over msg using (skSeed, pubSeed).
// WARNING: Never sign two distinct messages with the same (skSeed, pubSeed).
func Sign(skSeed [32]byte, pubSeed [32]byte, msg []byte) []byte {
	digits := messageDigits(msg)
	sig := make([]byte, SigSize)
	for i := 0; i < Chains; i++ {
		sk := deriveSecretChainElement(skSeed, byte(i))
		elem := chain(pubSeed, byte(i), 0, digits[i], sk)
		copy(sig[i*HashSize:(i+1)*HashSize], elem[:])
	}
	return sig
}

// Verify checks a 2,144-byte WOTS+ signature over msg against the committed
// 32-byte dual-hash public key hash pkHash and public randomization seed pubSeed.
func Verify(pkHash [32]byte, pubSeed [32]byte, msg []byte, sig []byte) bool {
	if len(sig) != SigSize {
		return false
	}
	digits := messageDigits(msg)
	var endpoints [Chains][32]byte
	var elem [32]byte
	for i := 0; i < Chains; i++ {
		copy(elem[:], sig[i*HashSize:(i+1)*HashSize])
		remaining := MaxStep - digits[i]
		endpoints[i] = chain(pubSeed, byte(i), digits[i], remaining, elem)
	}
	got := commitPublicKeyEndpoints(pubSeed, &endpoints)
	return equal32ConstantTime(got, pkHash)
}

func equal32ConstantTime(a, b [32]byte) bool {
	var diff byte
	for i := 0; i < 32; i++ {
		diff |= a[i] ^ b[i]
	}
	return diff == 0
}
