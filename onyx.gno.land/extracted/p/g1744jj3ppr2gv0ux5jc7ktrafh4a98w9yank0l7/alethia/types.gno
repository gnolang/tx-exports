// Package alethia provides shared types, validation, and formatting helpers
// for the Alethia Optimistic Oracle & Bonded Truth Layer on Gno.land.
//
// Other Gno realms can import this pure package to reference Assertion records,
// validate claim formatting, and build composable truth consumers.
package alethia

import (
	"errors"
	"strconv"
	"strings"
)

// Status represents the lifecycle state of an oracle assertion.
type Status uint8

const (
	// StatusOpen means the assertion is in its liveness challenge window.
	StatusOpen Status = iota
	// StatusDisputed means a challenger matched the bond and escalated to arbiter resolution.
	StatusDisputed
	// StatusSettled means the assertion has finalized with a canonical Outcome.
	StatusSettled
)

// String returns a human-readable label for Status.
func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "OPEN"
	case StatusDisputed:
		return "DISPUTED"
	case StatusSettled:
		return "SETTLED"
	default:
		return "UNKNOWN"
	}
}

// Defaults and bounds for assertions.
const (
	DefaultMinBond        int64 = 1_000_000 // 1 GNOT (1,000,000 ugnot)
	DefaultLivenessBlocks int64 = 100       // ~100 blocks default challenge window
	MinLivenessBlocks     int64 = 10
	MaxLivenessBlocks     int64 = 1_000_000
	MaxClaimLength        int   = 512
)

var (
	ErrEmptyClaim        = errors.New("alethia: claim cannot be empty")
	ErrClaimTooLong      = errors.New("alethia: claim exceeds max length")
	ErrInvalidLiveness   = errors.New("alethia: liveness blocks out of bounds")
	ErrInsufficientBond  = errors.New("alethia: bond below minimum requirement")
	ErrBondMismatch      = errors.New("alethia: dispute bond must equal proposer bond")
	ErrAssertionNotFound = errors.New("alethia: assertion not found")
	ErrNotOpen           = errors.New("alethia: assertion is not open")
	ErrNotDisputed       = errors.New("alethia: assertion is not disputed")
	ErrAlreadySettled    = errors.New("alethia: assertion already settled")
	ErrLivenessActive    = errors.New("alethia: liveness window has not expired")
	ErrLivenessExpired   = errors.New("alethia: liveness window already expired")
	ErrUnauthorized      = errors.New("alethia: unauthorized caller")
)

// Assertion represents a bonded factual claim submitted to the Alethia oracle.
type Assertion struct {
	ID             uint64
	Claim          string
	Proposer       address
	Bond           int64 // in ugnot
	LivenessBlocks int64
	CreatedHeight  int64
	ExpiryHeight   int64
	Disputer       address
	DisputeBond    int64 // in ugnot
	Status         Status
	Outcome        bool // true if claim upheld; false if refuted
	SettledHeight  int64
}

// IsTrue returns true only when the assertion is settled and its outcome is true.
func (a Assertion) IsTrue() bool {
	return a.Status == StatusSettled && a.Outcome
}

// IsFinalized returns true when the assertion has reached StatusSettled.
func (a Assertion) IsFinalized() bool {
	return a.Status == StatusSettled
}

// ValidateClaim checks that a claim string is non-empty and within MaxClaimLength.
func ValidateClaim(claim string) error {
	trimmed := strings.TrimSpace(claim)
	if len(trimmed) == 0 {
		return ErrEmptyClaim
	}
	if len(claim) > MaxClaimLength {
		return ErrClaimTooLong
	}
	return nil
}

// ValidateLiveness checks that livenessBlocks is within [MinLivenessBlocks, MaxLivenessBlocks].
func ValidateLiveness(livenessBlocks int64) error {
	if livenessBlocks < MinLivenessBlocks || livenessBlocks > MaxLivenessBlocks {
		return ErrInvalidLiveness
	}
	return nil
}

// FormatUgnot formats an amount in ugnot as a readable GNOT string (e.g., "1.50 GNOT").
func FormatUgnot(ugnot int64) string {
	if ugnot == 0 {
		return "0 GNOT"
	}
	neg := ""
	if ugnot < 0 {
		neg = "-"
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := (ugnot % 1_000_000) / 10_000 // 2 decimal places
	fracStr := strconv.FormatInt(frac, 10)
	if frac < 10 {
		fracStr = "0" + fracStr
	}
	return neg + strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

// OutcomeBadge returns a compact status badge for gnoweb Markdown rendering.
func OutcomeBadge(a Assertion) string {
	switch a.Status {
	case StatusOpen:
		return "OPEN"
	case StatusDisputed:
		return "DISPUTED"
	case StatusSettled:
		if a.Outcome {
			return "TRUE"
		}
		return "FALSE"
	default:
		return "UNKNOWN"
	}
}
