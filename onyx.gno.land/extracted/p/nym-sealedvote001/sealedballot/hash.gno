package sealedballot

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"math"
	"strconv"
	"strings"
)

const (
	commitmentPrefix = "sealedballot:v1"
	hexHashLen       = 64

	// MaxDomainLen caps realm domain length (aligned with Gno's 256-byte pkgPath limit).
	MaxDomainLen = 256
	// MaxPollIDLen caps poll identifier byte length.
	MaxPollIDLen = 64
	// MinSaltLen is the minimum byte length required for commitment salts.
	// Note: minimum length alone does NOT guarantee entropy; clients MUST
	// generate cryptographically random salts (e.g., >= 16 random bytes).
	MinSaltLen = 8
	// MaxSaltLen caps salt byte length to bound hashing and memory allocation.
	MaxSaltLen = 256
)

func validateDomain(domain string) error {
	trimmed := strings.TrimSpace(domain)
	if trimmed == "" || trimmed != domain || len(domain) > MaxDomainLen {
		return ErrInvalidDomain
	}
	return nil
}

func validateSalt(salt string) error {
	if strings.TrimSpace(salt) == "" {
		return ErrEmptySalt
	}
	if len(salt) < MinSaltLen || len(salt) > MaxSaltLen {
		return ErrInvalidSalt
	}
	return nil
}

// ValidateHexHash verifies that h is a 64-character lowercase hexadecimal SHA-256 digest.
func ValidateHexHash(h string) error {
	if len(h) != hexHashLen {
		return ErrInvalidCommitHash
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		isDigit := c >= '0' && c <= '9'
		isLowerHex := c >= 'a' && c <= 'f'
		if !isDigit && !isLowerHex {
			return ErrInvalidCommitHash
		}
	}
	return nil
}

// ComputeCommitment computes the canonical length-prefixed SHA-256 commitment
// binding realm domain, poll ID, voter address, choice index, and secret salt.
//
// Clients MUST generate salt using a cryptographically secure random number
// generator; meeting MinSaltLen alone does not prevent brute-force attacks on
// low-entropy salts because commitments are publicly visible on-chain.
func ComputeCommitment(domain, pollID string, voter address, choice int, salt string) (string, error) {
	if err := validateDomain(domain); err != nil {
		return "", err
	}
	if pollID == "" || len(pollID) > MaxPollIDLen {
		return "", ErrInvalidPollID
	}
	if !voter.IsValid() {
		return "", ErrInvalidVoter
	}
	if choice < 0 {
		return "", ErrInvalidChoice
	}
	if err := validateSalt(salt); err != nil {
		return "", err
	}

	choiceStr := strconv.Itoa(choice)
	voterStr := voter.String()

	// Unambiguous encoding: fixed version prefix followed by uint32-BE length-prefixed fields.
	totalLen := len(commitmentPrefix) +
		4 + len(domain) +
		4 + len(pollID) +
		4 + len(voterStr) +
		4 + len(choiceStr) +
		4 + len(salt)

	buf := make([]byte, 0, totalLen)
	buf = append(buf, commitmentPrefix...)

	var err error
	for _, field := range []string{domain, pollID, voterStr, choiceStr, salt} {
		buf, err = appendLenPrefixed(buf, field)
		if err != nil {
			return "", err
		}
	}

	sum := sha256.Sum256(buf)
	return hex.EncodeToString(sum[:]), nil
}

func appendLenPrefixed(dst []byte, s string) ([]byte, error) {
	if int64(len(s)) > int64(math.MaxUint32) {
		return nil, ErrInputTooLong
	}
	var lenBuf [4]byte
	binary.BigEndian.PutUint32(lenBuf[:], uint32(len(s)))
	dst = append(dst, lenBuf[:]...)
	return append(dst, s...), nil
}
