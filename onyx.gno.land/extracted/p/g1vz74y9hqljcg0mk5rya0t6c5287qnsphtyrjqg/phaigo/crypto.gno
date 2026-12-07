package phaigo

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
)

// Domain prefixes. Every hash in Phaigo is prefixed so that a value hashed for
// one purpose can never be replayed as a value of another purpose.
const (
	DomainSecret = "phaigo:v1:secret:"
	DomainCommit = "phaigo:v1:commit:"
	DomainLeaf   = "phaigo:v1:leaf:"
	DomainRand   = "phaigo:v1:rand:"

	MinSecretLen   = 16
	MaxSecretLen   = 128
	MaxProofDepth  = 32
	leafTag        = 0x00
	nodeTag        = 0x01
	hashHexLength  = 64
	commitHexBytes = 32
)

var (
	ErrSecretLength = errors.New("phaigo: secret must be 16-128 bytes")
	ErrBadHash      = errors.New("phaigo: expected 64 lowercase hex chars")
	ErrProofTooDeep = errors.New("phaigo: merkle proof deeper than 32")
)

// HashSecret returns hex(sha256(DomainSecret || secret)).
func HashSecret(secret string) (string, error) {
	if len(secret) < MinSecretLen || len(secret) > MaxSecretLen {
		return "", ErrSecretLength
	}
	sum := sha256.Sum256([]byte(DomainSecret + secret))
	return hex.EncodeToString(sum[:]), nil
}

// HashCommitment binds a claim to one claimer address, one drop and one secret:
// hex(sha256(DomainCommit || kind || ":" || dropID || ":" || claimer || ":" || secret)).
// Publishing the commitment reveals nothing about the secret, and a commitment
// made by one address is useless to any other address.
func HashCommitment(kind string, dropID uint64, claimer string, secret string) string {
	s := DomainCommit + kind + ":" + strconv.FormatUint(dropID, 10) + ":" + claimer + ":" + secret
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

// HashMerkleLeaf returns sha256(0x00 || DomainLeaf || index || ":" || addr || ":" || amount).
// The 0x00 tag (vs 0x01 for inner nodes) prevents an inner node from being
// presented as a leaf.
func HashMerkleLeaf(index uint64, addr string, amount int64) [32]byte {
	s := DomainLeaf + strconv.FormatUint(index, 10) + ":" + addr + ":" + strconv.FormatInt(amount, 10)
	buf := make([]byte, 0, 1+len(s))
	buf = append(buf, leafTag)
	buf = append(buf, s...)
	return sha256.Sum256(buf)
}

// HashMerklePair returns sha256(0x01 || min(a,b) || max(a,b)). Sorting the pair
// means proofs need no left/right flags.
func HashMerklePair(a, b [32]byte) [32]byte {
	buf := make([]byte, 0, 65)
	buf = append(buf, nodeTag)
	if compare32(a, b) <= 0 {
		buf = append(buf, a[:]...)
		buf = append(buf, b[:]...)
	} else {
		buf = append(buf, b[:]...)
		buf = append(buf, a[:]...)
	}
	return sha256.Sum256(buf)
}

// VerifyMerkleProof folds leaf with each sibling in proof and compares the
// result with rootHex. Inputs that are not canonical lowercase hex fail.
func VerifyMerkleProof(rootHex string, leaf [32]byte, proof []string) bool {
	if len(proof) > MaxProofDepth {
		return false
	}
	root, err := DecodeHash(rootHex)
	if err != nil {
		return false
	}
	acc := leaf
	for _, p := range proof {
		sib, err := DecodeHash(p)
		if err != nil {
			return false
		}
		acc = HashMerklePair(acc, sib)
	}
	return acc == root
}

// ParseProof splits a comma-separated list of hex hashes. An empty string is a
// valid, empty proof (single-leaf tree).
func ParseProof(s string) ([]string, error) {
	if s == "" {
		return []string{}, nil
	}
	parts := strings.Split(s, ",")
	if len(parts) > MaxProofDepth {
		return nil, ErrProofTooDeep
	}
	for i, p := range parts {
		p = strings.TrimSpace(p)
		if !IsHash(p) {
			return nil, ErrBadHash
		}
		parts[i] = p
	}
	return parts, nil
}

// IsHash reports whether s is exactly 64 lowercase hex characters.
func IsHash(s string) bool {
	if len(s) != hashHexLength {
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

// DecodeHash decodes a canonical 64-char lowercase hex string.
func DecodeHash(s string) ([32]byte, error) {
	var out [32]byte
	if !IsHash(s) {
		return out, ErrBadHash
	}
	b, err := hex.DecodeString(s)
	if err != nil || len(b) != commitHexBytes {
		return out, ErrBadHash
	}
	copy(out[:], b)
	return out, nil
}

func compare32(a, b [32]byte) int {
	for i := 0; i < 32; i++ {
		if a[i] < b[i] {
			return -1
		}
		if a[i] > b[i] {
			return 1
		}
	}
	return 0
}
