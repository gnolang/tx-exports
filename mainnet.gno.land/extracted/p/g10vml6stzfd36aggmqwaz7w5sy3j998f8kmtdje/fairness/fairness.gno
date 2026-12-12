// Package fairness implements the provably fair primitives of Tavern Royale.
// It is stateless and can be reused by any game or raffle on Gno.
//
// Scheme (commit-reveal with a per-player client seed):
//
//  1. Before a round opens, the house picks a secret 32-byte seed S and
//     publishes Commit(S) = sha256(S).
//  2. Each player contributes a client seed when betting.
//  3. After the round closes, the house reveals S. Anyone can check
//     VerifyCommit(S, commit), and each player's outcome is
//     Derive(S, roundID, player, clientSeed, modulus).
//
// The house cannot change S after committing, and does not know the client
// seeds when it commits. Players cannot predict S from its hash. Each
// player's outcome depends only on S and that player's own data, so nobody
// can influence another player's result by adding bets.
//
// Encoding of the derivation input (unambiguous, fixed-size fields first):
//
//	seed (32 bytes) || roundID (uint64 big-endian) || len(player) (1 byte) ||
//	player (UTF-8) || clientSeed (UTF-8)
//
// The outcome is the first 8 bytes of sha256(input), read as a big-endian
// uint64, modulo the modulus. For small moduli (37 for roulette, 52 for
// cards) the modulo bias is below 1e-17 and is ignored.
package fairness

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
)

const (
	// SeedSize is the size in bytes of a house seed.
	SeedSize = 32
	// MaxPlayerLen is the longest player identifier Derive accepts.
	MaxPlayerLen = 255
)

// Commit returns sha256(seed), the value the house publishes before a round.
func Commit(seed []byte) [32]byte {
	return sha256.Sum256(seed)
}

// VerifyCommit reports whether seed is SeedSize bytes long and hashes to
// commit.
func VerifyCommit(seed []byte, commit [32]byte) bool {
	if len(seed) != SeedSize {
		return false
	}
	return equal32(sha256.Sum256(seed), commit)
}

// VerifyChainLink reports whether sha256(link) == prev. It checks one step
// of a hash chain s_{k-1} = sha256(s_k), used to reveal values one by one
// (for example, card by card).
func VerifyChainLink(link []byte, prev [32]byte) bool {
	if len(link) != SeedSize {
		return false
	}
	return equal32(sha256.Sum256(link), prev)
}

// DeriveHash returns sha256 of the encoded derivation input (see package
// documentation). It panics if seed is not SeedSize bytes or player is
// longer than MaxPlayerLen bytes.
func DeriveHash(seed []byte, roundID uint64, player, clientSeed string) [32]byte {
	if len(seed) != SeedSize {
		panic("fairness: seed must be 32 bytes")
	}
	if len(player) > MaxPlayerLen {
		panic("fairness: player too long")
	}
	buf := make([]byte, 0, SeedSize+8+1+len(player)+len(clientSeed))
	buf = append(buf, seed...)
	var r [8]byte
	binary.BigEndian.PutUint64(r[:], roundID)
	buf = append(buf, r[:]...)
	buf = append(buf, byte(len(player)))
	buf = append(buf, player...)
	buf = append(buf, clientSeed...)
	return sha256.Sum256(buf)
}

// Derive returns the outcome in [0, modulus) for one player in one round.
// It panics if modulus is zero (and in the cases DeriveHash panics).
func Derive(seed []byte, roundID uint64, player, clientSeed string, modulus uint64) uint64 {
	if modulus == 0 {
		panic("fairness: modulus must be positive")
	}
	h := DeriveHash(seed, roundID, player, clientSeed)
	return binary.BigEndian.Uint64(h[:8]) % modulus
}

// ParseHex32 decodes a 64-character hex string into 32 bytes.
func ParseHex32(s string) ([32]byte, error) {
	var out [32]byte
	if len(s) != 64 {
		return out, errInvalidHex32
	}
	b, err := hex.DecodeString(s)
	if err != nil {
		return out, errInvalidHex32
	}
	copy(out[:], b)
	return out, nil
}

// Hex returns the lowercase hex encoding of b.
func Hex(b []byte) string {
	return hex.EncodeToString(b)
}

type fairnessError string

func (e fairnessError) Error() string { return string(e) }

const errInvalidHex32 = fairnessError("fairness: expected 64 hex characters")

func equal32(a, b [32]byte) bool {
	var diff byte
	for i := 0; i < 32; i++ {
		diff |= a[i] ^ b[i]
	}
	return diff == 0
}
