// Package escrowmath provides pure, deterministic basis-point payout splits,
// dispute fee accounting, deadline checks, and proof-hash validation for
// on-chain escrow and bounty realms on Gno.land.
package escrowmath

import (
	"errors"
	"strconv"
	"strings"
)

const (
	// MaxBps represents 100.00% in basis points.
	MaxBps int64 = 10000
	// MaxArbiterFeeBps caps arbiter dispute fees at 10.00% (1000 bps).
	MaxArbiterFeeBps int64 = 1000
)

// Status represents the lifecycle state of an escrowed quest/bounty.
type Status string

const (
	StatusOpen     Status = "OPEN"
	StatusDisputed Status = "DISPUTED"
	StatusSettled  Status = "SETTLED"
	StatusRefunded Status = "REFUNDED"
)

// DisputeSplit holds exact integer amounts (in base units, e.g. ugnot)
// guaranteed to satisfy WorkerAmount + CreatorAmount + ArbiterAmount == Total.
type DisputeSplit struct {
	WorkerAmount  int64
	CreatorAmount int64
	ArbiterAmount int64
}

// ComputeDisputeSplit calculates exact zero-dust integer payouts when an
// arbiter resolves a contested escrow.
//   - totalAmount: total escrowed base units (> 0)
//   - arbiterFeeBps: arbiter fee in bps (0..MaxArbiterFeeBps)
//   - workerShareBps: share of the remaining pool awarded to worker (0..MaxBps)
// Any integer truncation remainder stays with the creator so that:
//
//	WorkerAmount + CreatorAmount + ArbiterAmount == totalAmount.
func ComputeDisputeSplit(totalAmount, arbiterFeeBps, workerShareBps int64) (DisputeSplit, error) {
	if totalAmount <= 0 {
		return DisputeSplit{}, errors.New("totalAmount must be positive")
	}
	if arbiterFeeBps < 0 || arbiterFeeBps > MaxArbiterFeeBps {
		return DisputeSplit{}, errors.New("arbiterFeeBps out of range (0..1000)")
	}
	if workerShareBps < 0 || workerShareBps > MaxBps {
		return DisputeSplit{}, errors.New("workerShareBps out of range (0..10000)")
	}

	arbiterAmt := (totalAmount * arbiterFeeBps) / MaxBps
	distributable := totalAmount - arbiterAmt
	workerAmt := (distributable * workerShareBps) / MaxBps
	creatorAmt := distributable - workerAmt

	return DisputeSplit{
		WorkerAmount:  workerAmt,
		CreatorAmount: creatorAmt,
		ArbiterAmount: arbiterAmt,
	}, nil
}

// CanTransition checks whether a quest lifecycle transition is valid.
func CanTransition(from, to Status) bool {
	switch from {
	case StatusOpen:
		return to == StatusSettled || to == StatusDisputed || to == StatusRefunded
	case StatusDisputed:
		return to == StatusSettled || to == StatusRefunded
	default:
		return false
	}
}

// IsExpired returns true strictly after the deadline block height has passed.
func IsExpired(currentHeight, deadlineHeight int64) bool {
	return currentHeight > deadlineHeight
}

// BlocksRemaining returns max(0, deadlineHeight - currentHeight).
func BlocksRemaining(currentHeight, deadlineHeight int64) int64 {
	if currentHeight >= deadlineHeight {
		return 0
	}
	return deadlineHeight - currentHeight
}

// ValidateProofHash verifies a hex-encoded SHA-256 or Git commit digest
// (optional 0x prefix, 7..64 lowercase/uppercase hex chars).
func ValidateProofHash(h string) error {
	s := strings.TrimSpace(h)
	s = strings.TrimPrefix(s, "0x")
	if len(s) < 7 || len(s) > 64 {
		return errors.New("proofHash must be 7..64 hex characters (commit SHA or SHA-256)")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isHex := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
		if !isHex {
			return errors.New("proofHash contains non-hexadecimal character")
		}
	}
	return nil
}

// FormatUGNOT formats micro-GNOT (1 GNOT = 1,000,000 ugnot) into a clean
// human-readable string like "12.500000 GNOT (12500000 ugnot)".
func FormatUGNOT(ugnot int64) string {
	neg := ""
	v := ugnot
	if v < 0 {
		neg = "-"
		v = -v
	}
	whole := v / 1_000_000
	frac := v % 1_000_000
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	return neg + strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT (" + strconv.FormatInt(ugnot, 10) + " ugnot)"
}
