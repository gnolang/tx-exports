// Package escrowmath provides deterministic escrow fee splitting, severity
// weighting, milestone distribution, and domain-separated SHA-256 commit-reveal
// verification primitives for Gno smart contracts.
package escrowmath

import (
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
)

const (
	// MaxBps represents 100.00% in basis points.
	MaxBps int64 = 10000

	// CommitDomainPrefix binds commit-reveal preimages to VeriLedger v1.
	CommitDomainPrefix = "VERILEDGER_V1"

	// SHA256HexLength is the exact length of a lowercase hex-encoded SHA-256 digest.
	SHA256HexLength = 64
)

var (
	ErrNegativeAmount    = errors.New("escrowmath: amount cannot be negative")
	ErrInvalidBps        = errors.New("escrowmath: basis points must be between 0 and 10000")
	ErrInvalidSeverity   = errors.New("escrowmath: unsupported severity tier")
	ErrEmptyWeights      = errors.New("escrowmath: weights slice cannot be empty")
	ErrInvalidWeight     = errors.New("escrowmath: weight must be positive")
	ErrEmptySalt         = errors.New("escrowmath: salt cannot be empty")
	ErrEmptyReportURI    = errors.New("escrowmath: report URI cannot be empty")
	ErrInvalidAddress    = errors.New("escrowmath: researcher address is invalid")
	ErrInvalidCommitHash = errors.New("escrowmath: commit hash must be 64 lowercase hex characters")
)

// SplitBps deterministically splits totalAmount into (netAmount, feeAmount)
// according to feeBps (0..10000). Overflow-safe for large int64 ugnot values.
// Invariant: netAmount + feeAmount == totalAmount.
func SplitBps(totalAmount, feeBps int64) (netAmount, feeAmount int64, err error) {
	if totalAmount < 0 {
		return 0, 0, ErrNegativeAmount
	}
	if feeBps < 0 || feeBps > MaxBps {
		return 0, 0, ErrInvalidBps
	}
	if totalAmount == 0 || feeBps == 0 {
		return totalAmount, 0, nil
	}
	if feeBps == MaxBps {
		return 0, totalAmount, nil
	}

	// Decompose totalAmount = q*MaxBps + r so q*feeBps never overflows int64
	// while preserving exact integer floor division.
	q := totalAmount / MaxBps
	r := totalAmount % MaxBps
	feeAmount = q*feeBps + (r*feeBps)/MaxBps
	netAmount = totalAmount - feeAmount
	return netAmount, feeAmount, nil
}

// SeverityWeightBps returns the canonical payout weight and reputation points
// for a security audit severity tier.
func SeverityWeightBps(severity string) (weightBps int64, repPoints uint64, err error) {
	switch strings.ToLower(strings.TrimSpace(severity)) {
	case "critical":
		return 10000, 100, nil
	case "high":
		return 5000, 50, nil
	case "medium":
		return 2500, 25, nil
	case "low":
		return 1000, 10, nil
	default:
		return 0, 0, ErrInvalidSeverity
	}
}

// DistributeByWeights distributes pool deterministically across weights.
// Any integer division remainder dust is assigned to the first recipient so
// sum(payouts) == pool always holds.
func DistributeByWeights(pool int64, weights []int64) ([]int64, error) {
	if pool < 0 {
		return nil, ErrNegativeAmount
	}
	if len(weights) == 0 {
		return nil, ErrEmptyWeights
	}

	var totalWeight int64
	for _, w := range weights {
		if w <= 0 {
			return nil, ErrInvalidWeight
		}
		totalWeight += w
	}

	payouts := make([]int64, len(weights))
	var distributed int64
	for i, w := range weights {
		q := pool / totalWeight
		r := pool % totalWeight
		share := q*w + (r*w)/totalWeight
		payouts[i] = share
		distributed += share
	}

	if distributed < pool {
		payouts[0] += pool - distributed
	}
	return payouts, nil
}

// BuildCommitPreimage constructs the canonical domain-separated preimage:
// VERILEDGER_V1|<bountyID>|<researcher>|<salt>|<reportURI>
func BuildCommitPreimage(bountyID uint64, researcher address, salt, reportURI string) (string, error) {
	if !researcher.IsValid() {
		return "", ErrInvalidAddress
	}
	if strings.TrimSpace(salt) == "" {
		return "", ErrEmptySalt
	}
	if strings.TrimSpace(reportURI) == "" {
		return "", ErrEmptyReportURI
	}
	return CommitDomainPrefix + "|" +
		strconv.FormatUint(bountyID, 10) + "|" +
		researcher.String() + "|" +
		salt + "|" +
		reportURI, nil
}

// ComputeCommitDigest returns the lowercase 64-char SHA-256 hex digest of the
// domain-separated commit preimage.
func ComputeCommitDigest(bountyID uint64, researcher address, salt, reportURI string) (string, error) {
	preimage, err := BuildCommitPreimage(bountyID, researcher, salt, reportURI)
	if err != nil {
		return "", err
	}
	sum := sha256.Sum256([]byte(preimage))
	return hex.EncodeToString(sum[:]), nil
}

// IsValidSHA256Hex validates that s is exactly 64 lowercase hexadecimal chars.
func IsValidSHA256Hex(s string) bool {
	if len(s) != SHA256HexLength {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isDigit := c >= '0' && c <= '9'
		isLowerHex := c >= 'a' && c <= 'f'
		if !isDigit && !isLowerHex {
			return false
		}
	}
	return true
}

// ConstantTimeEqualHex compares two 64-char hex strings without short-circuiting
// on the first differing byte, using crypto/subtle.XORBytes.
func ConstantTimeEqualHex(a, b string) bool {
	if len(a) != len(b) || len(a) == 0 {
		return false
	}
	diff := subtle.XORBytes([]byte(a), []byte(b))
	var acc byte
	for i := 0; i < len(diff); i++ {
		acc |= diff[i]
	}
	return acc == 0
}

// VerifyCommitDigest verifies that the revealed (bountyID, researcher, salt, reportURI)
// deterministically produces committedHex in constant time.
func VerifyCommitDigest(bountyID uint64, researcher address, salt, reportURI, committedHex string) (bool, error) {
	if !IsValidSHA256Hex(committedHex) {
		return false, ErrInvalidCommitHash
	}
	expected, err := ComputeCommitDigest(bountyID, researcher, salt, reportURI)
	if err != nil {
		return false, err
	}
	return ConstantTimeEqualHex(expected, committedHex), nil
}
