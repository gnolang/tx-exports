// Package pactmath provides pure, deterministic financial, quorum, and
// reputation primitives for PactForge milestone escrows on Gno.land.
package pactmath

import (
	"errors"
	"strconv"
	"strings"
)

const (
	// TotalBPS represents 100.00% in basis points.
	TotalBPS int64 = 10_000
	// MaxMilestones bounds milestone count per pact to prevent gas/DoS griefing.
	MaxMilestones int = 12
	// MaxArbiters bounds jury size per pact.
	MaxArbiters int = 7

	// UgnotPerGnot is 1 GNOT expressed in ugnot (10^6).
	UgnotPerGnot int64 = 1_000_000

	// TrustScore bounds.
	MinTrustScore     int = 0
	DefaultTrustScore int = 500
	MaxTrustScore     int = 1000
)

var (
	ErrEmptyMilestones    = errors.New("pactmath: at least one milestone is required")
	ErrTooManyMilestones  = errors.New("pactmath: milestone count exceeds maximum")
	ErrInvalidBPS         = errors.New("pactmath: each milestone bps must be between 1 and 10000")
	ErrBPSSumMismatch     = errors.New("pactmath: milestone bps must sum to exactly 10000")
	ErrNonPositiveAmount  = errors.New("pactmath: total escrow amount must be positive")
	ErrZeroMilestoneShare = errors.New("pactmath: total amount too small for non-zero milestone payouts")
	ErrInvalidArbiterSet  = errors.New("pactmath: arbiter count must be odd and between 1 and 7")
	ErrInvalidCSV         = errors.New("pactmath: invalid csv input")
)

// ValidateMilestoneBPS verifies that milestone basis points are non-empty,
// bounded, strictly positive, and sum to exactly TotalBPS (10_000).
func ValidateMilestoneBPS(bps []int64) error {
	if len(bps) == 0 {
		return ErrEmptyMilestones
	}
	if len(bps) > MaxMilestones {
		return ErrTooManyMilestones
	}
	var sum int64
	for _, b := range bps {
		if b <= 0 || b > TotalBPS {
			return ErrInvalidBPS
		}
		// sum cannot overflow because len(bps) <= 12 and b <= 10_000.
		sum += b
	}
	if sum != TotalBPS {
		return ErrBPSSumMismatch
	}
	return nil
}

// ParseBPSCSV parses a comma-separated string of basis point integers
// (e.g. "3000,4000,3000") and validates that they sum to 10_000.
func ParseBPSCSV(csv string) ([]int64, error) {
	trimmed := strings.TrimSpace(csv)
	if trimmed == "" {
		return nil, ErrEmptyMilestones
	}
	parts := strings.Split(trimmed, ",")
	if len(parts) > MaxMilestones {
		return nil, ErrTooManyMilestones
	}
	out := make([]int64, 0, len(parts))
	for _, p := range parts {
		s := strings.TrimSpace(p)
		if s == "" {
			return nil, ErrInvalidCSV
		}
		v, err := strconv.ParseInt(s, 10, 64)
		if err != nil {
			return nil, ErrInvalidCSV
		}
		out = append(out, v)
	}
	if err := ValidateMilestoneBPS(out); err != nil {
		return nil, err
	}
	return out, nil
}

// ComputeMilestonePayouts splits totalAmount across milestones deterministically
// using overflow-safe quotient/remainder arithmetic. Any floor-division dust
// (< len(bps) ugnot) is added to the final milestone so that:
//
//	sum(payouts) == totalAmount (exact zero-dust conservation)
//
// Every milestone payout is guaranteed to be >= 1 ugnot.
func ComputeMilestonePayouts(totalAmount int64, bps []int64) ([]int64, error) {
	if totalAmount <= 0 {
		return nil, ErrNonPositiveAmount
	}
	if err := ValidateMilestoneBPS(bps); err != nil {
		return nil, err
	}

	// Overflow-safe decomposition: totalAmount = q*TotalBPS + r
	// Since b <= TotalBPS, q*b <= totalAmount and r*b < 10^8.
	q := totalAmount / TotalBPS
	r := totalAmount % TotalBPS

	payouts := make([]int64, len(bps))
	var allocated int64
	for i, b := range bps {
		share := q*b + (r*b)/TotalBPS
		payouts[i] = share
		allocated += share
	}

	// Assign deterministic rounding dust to the final milestone so zero ugnot is lost.
	dust := totalAmount - allocated
	payouts[len(payouts)-1] += dust

	for _, p := range payouts {
		if p <= 0 {
			return nil, ErrZeroMilestoneShare
		}
	}
	return payouts, nil
}

// ValidateArbiterCount ensures jury size is odd (no deadlocked ties) and bounded.
func ValidateArbiterCount(n int) error {
	if n < 1 || n > MaxArbiters || n%2 == 0 {
		return ErrInvalidArbiterSet
	}
	return nil
}

// QuorumThreshold returns the strict majority needed for an odd-sized arbiter jury.
func QuorumThreshold(arbiterCount int) int {
	return (arbiterCount / 2) + 1
}

// ResolveArbiterQuorum evaluates an arbiter dispute tally.
// Returns (resolved, releaseToBuilder, quorumNeeded).
func ResolveArbiterQuorum(arbiterCount, yesVotes, noVotes int) (bool, bool, int) {
	if ValidateArbiterCount(arbiterCount) != nil {
		return false, false, 0
	}
	quorum := QuorumThreshold(arbiterCount)
	if yesVotes >= quorum {
		return true, true, quorum
	}
	if noVotes >= quorum {
		return true, false, quorum
	}
	return false, false, quorum
}

// ComputeTrustScore computes a deterministic 0..1000 Builder Trust Score using
// pure integer arithmetic (zero floats, consensus-safe).
//
// Components:
//   - Cold-start baseline (0 milestones, 0 disputes): 500
//   - Active baseline: 450
//   - Completed volume bonus: +1 pt per 100_000 ugnot (0.1 GNOT), capped at +200
//   - Milestone completion bonus: +20 pts per completed milestone, capped at +100
//   - On-time delivery ratio bonus: up to +150 pts
//   - Arbiter disputes won: +25 pts each, capped at +100
//   - Arbiter disputes lost: -120 pts each (steep penalty for non-delivery)
func ComputeTrustScore(
	completedMilestones int,
	onTimeMilestones int,
	disputesWon int,
	disputesLost int,
	completedVolumeUgnot int64,
) int {
	if completedMilestones < 0 {
		completedMilestones = 0
	}
	if onTimeMilestones < 0 {
		onTimeMilestones = 0
	}
	if onTimeMilestones > completedMilestones {
		onTimeMilestones = completedMilestones
	}
	if disputesWon < 0 {
		disputesWon = 0
	}
	if disputesLost < 0 {
		disputesLost = 0
	}
	if completedVolumeUgnot < 0 {
		completedVolumeUgnot = 0
	}

	if completedMilestones == 0 && disputesWon == 0 && disputesLost == 0 {
		return DefaultTrustScore
	}

	score := 450

	// Volume bonus: 1 pt per 0.1 GNOT (100_000 ugnot), capped at 200.
	volPts := completedVolumeUgnot / 100_000
	if volPts > 200 {
		volPts = 200
	}
	score += int(volPts)

	// Completed milestones bonus: 20 pts each, capped at 100.
	compPts := completedMilestones * 20
	if compPts > 100 {
		compPts = 100
	}
	score += compPts

	// On-time ratio bonus: up to 150 pts.
	if completedMilestones > 0 {
		onTimePts := (onTimeMilestones * 150) / completedMilestones
		score += onTimePts
	}

	// Dispute outcomes.
	wonPts := disputesWon * 25
	if wonPts > 100 {
		wonPts = 100
	}
	score += wonPts
	score -= disputesLost * 120

	if score < MinTrustScore {
		return MinTrustScore
	}
	if score > MaxTrustScore {
		return MaxTrustScore
	}
	return score
}

// TrustTier maps a 0..1000 trust score to a human-readable builder tier.
func TrustTier(score int) string {
	switch {
	case score >= 850:
		return "Apex"
	case score >= 700:
		return "Verified"
	case score >= 550:
		return "Trusted"
	case score >= 400:
		return "Emerging"
	default:
		return "At Risk"
	}
}

// ProgressBar renders a deterministic Unicode progress bar for gnoweb Markdown.
// Example: "████████░░░░ 67%"
func ProgressBar(done, total, width int) string {
	if width <= 0 {
		width = 10
	}
	if total <= 0 {
		return strings.Repeat("░", width) + " 0%"
	}
	if done < 0 {
		done = 0
	}
	if done > total {
		done = total
	}
	pct := (done * 100) / total
	filled := (done * width) / total
	if filled > width {
		filled = width
	}
	return strings.Repeat("█", filled) + strings.Repeat("░", width-filled) + " " + strconv.Itoa(pct) + "%"
}

// FormatGNOT formats an integer ugnot amount into a clean GNOT string without floats.
// Example: 1_500_000 -> "1.50 GNOT", 250_000 -> "0.25 GNOT", 1_000_001 -> "1.000001 GNOT".
func FormatGNOT(ugnot int64) string {
	neg := false
	v := ugnot
	if v < 0 {
		neg = true
		v = -v
	}
	whole := v / UgnotPerGnot
	frac := v % UgnotPerGnot

	// Pad frac to 6 digits then trim trailing zeros down to at least 2 decimals.
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	for len(fracStr) > 2 && fracStr[len(fracStr)-1] == '0' {
		fracStr = fracStr[:len(fracStr)-1]
	}

	prefix := ""
	if neg {
		prefix = "-"
	}
	return prefix + strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}
