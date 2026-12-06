// Package bountymath provides pure, deterministic, overflow-safe financial math,
// SHA-256 proof validation, M-of-N arbiter consensus aggregation, and finite-state
// transition verification for the BountyForge on-chain milestone escrow protocol.
package bountymath

import (
	"math"
	"strconv"
	"strings"
)

const (
	// BpsDenominator represents 100.00% in basis points.
	BpsDenominator int64 = 10000
	// MaxArbiterFeeBps caps arbiter fees at 20.00% (2000 bps) to protect participants.
	MaxArbiterFeeBps int64 = 2000
	// MaxMilestones bounds milestone count per bounty to keep gas deterministic.
	MaxMilestones = 16
	// MaxArbiters bounds arbiter panel size per bounty.
	MaxArbiters = 9
	// UgnotPerGnot is the native denomination precision (1 GNOT = 1,000,000 ugnot).
	UgnotPerGnot int64 = 1_000_000

	// Bounty lifecycle states.
	BountyOpen    = "open"
	BountyClaimed = "claimed"
	BountySettled = "settled"
	BountyExpired = "expired"

	// Milestone lifecycle states.
	MilestonePending    = "pending"
	MilestoneSubmitted  = "submitted"
	MilestoneApproved   = "approved"
	MilestoneDisputed   = "disputed"
	MilestoneResolved   = "resolved"
	MilestoneClawedBack = "clawed_back"
)

// MulDivBps computes floor(amount * bps / 10000) without int64 overflow across
// the entire range amount in [0, math.MaxInt64] and bps in [0, BpsDenominator].
func MulDivBps(amount int64, bps int64) int64 {
	if amount < 0 {
		panic("bountymath: negative amount")
	}
	if bps < 0 || bps > BpsDenominator {
		panic("bountymath: bps out of range [0, 10000]")
	}
	if amount == 0 || bps == 0 {
		return 0
	}
	if bps == BpsDenominator {
		return amount
	}
	q := amount / BpsDenominator
	r := amount % BpsDenominator
	return q*bps + (r*bps)/BpsDenominator
}

// ValidateSplitParams returns an error description if split inputs are invalid,
// or an empty string when valid.
func ValidateSplitParams(amount int64, contributorBps int64, arbiterFeeBps int64) string {
	if amount < 0 {
		return "amount must be non-negative"
	}
	if contributorBps < 0 || contributorBps > BpsDenominator {
		return "contributorBps must be between 0 and 10000"
	}
	if arbiterFeeBps < 0 || arbiterFeeBps > MaxArbiterFeeBps {
		return "arbiterFeeBps must be between 0 and 2000"
	}
	return ""
}

// SplitBps splits a milestone escrow amount across contributor, sponsor refund,
// and arbiter fee pool with exact zero-dust conservation:
//
//	contributor + sponsor + fee == amount
//
// Arbiter fee is taken from the gross milestone amount first; the remaining
// distributable pool is partitioned by contributorBps, and any fractional
// remainder stays with sponsor so no ugnot is ever lost or created.
func SplitBps(amount int64, contributorBps int64, arbiterFeeBps int64) (contributor int64, sponsor int64, fee int64) {
	if msg := ValidateSplitParams(amount, contributorBps, arbiterFeeBps); msg != "" {
		panic("bountymath: " + msg)
	}
	fee = MulDivBps(amount, arbiterFeeBps)
	distributable := amount - fee
	contributor = MulDivBps(distributable, contributorBps)
	sponsor = distributable - contributor
	return contributor, sponsor, fee
}

// DistributeArbiterFee splits an arbiter fee pool across `voters` participating
// arbiters with exact zero-dust conservation (sum(payouts) == fee). Any remainder
// of 1 ugnot each is assigned deterministically to the earliest voters.
func DistributeArbiterFee(fee int64, voters int) []int64 {
	if fee < 0 {
		panic("bountymath: negative fee pool")
	}
	if voters <= 0 {
		panic("bountymath: voters must be positive")
	}
	out := make([]int64, voters)
	base := fee / int64(voters)
	rem := int(fee % int64(voters))
	for i := 0; i < voters; i++ {
		out[i] = base
		if i < rem {
			out[i]++
		}
	}
	return out
}

// ValidateSHA256Hex returns true iff `hash` is a strict 64-character lowercase
// hexadecimal SHA-256 digest and is not the all-zero null sentinel hash.
func ValidateSHA256Hex(hash string) bool {
	if len(hash) != 64 {
		return false
	}
	allZero := true
	for i := 0; i < 64; i++ {
		c := hash[i]
		isDigit := c >= '0' && c <= '9'
		isLowerHex := c >= 'a' && c <= 'f'
		if !isDigit && !isLowerHex {
			return false
		}
		if c != '0' {
			allZero = false
		}
	}
	return !allZero
}

// ParseMilestoneAmounts parses a comma-separated list of positive ugnot amounts,
// verifying count bounds [1, MaxMilestones] and overflow-safe cumulative sum.
func ParseMilestoneAmounts(csv string) (amounts []int64, total int64, errMsg string) {
	trimmed := strings.TrimSpace(csv)
	if trimmed == "" {
		return nil, 0, "milestone amounts CSV cannot be empty"
	}
	parts := strings.Split(trimmed, ",")
	if len(parts) > MaxMilestones {
		return nil, 0, "milestone count exceeds maximum of 16"
	}
	amounts = make([]int64, 0, len(parts))
	for _, raw := range parts {
		tok := strings.TrimSpace(raw)
		if tok == "" {
			return nil, 0, "milestone amount entry cannot be empty"
		}
		v, err := strconv.ParseInt(tok, 10, 64)
		if err != nil || v <= 0 {
			return nil, 0, "every milestone amount must be a positive integer ugnot"
		}
		if total > math.MaxInt64-v {
			return nil, 0, "milestone total overflows int64"
		}
		total += v
		amounts = append(amounts, v)
	}
	return amounts, total, ""
}

// ValidateArbiterConfig validates M-of-N arbiter panel size, quorum threshold, and fee BPS.
func ValidateArbiterConfig(numArbiters int, threshold int, feeBps int64) string {
	if numArbiters < 1 || numArbiters > MaxArbiters {
		return "arbiter count must be between 1 and 9"
	}
	if threshold < 1 || threshold > numArbiters {
		return "arbiter threshold must be between 1 and arbiter count"
	}
	if feeBps < 0 || feeBps > MaxArbiterFeeBps {
		return "arbiter fee bps must be between 0 and 2000"
	}
	return ""
}

// ResolveArbiterVotes aggregates submitted contributor BPS votes once quorum
// (`len(votes) >= threshold`) is reached. It computes the exact Byzantine-tolerant
// median across all cast votes (matching any strict majority vote and deterministically
// bisecting even-count ties via integer midpoint).
func ResolveArbiterVotes(votes []int64, threshold int) (consensusBps int64, reached bool) {
	if threshold <= 0 {
		panic("bountymath: threshold must be positive")
	}
	for _, v := range votes {
		if v < 0 || v > BpsDenominator {
			panic("bountymath: vote bps out of range [0, 10000]")
		}
	}
	n := len(votes)
	if n < threshold {
		return 0, false
	}

	sorted := make([]int64, n)
	copy(sorted, votes)
	// Deterministic insertion sort (n <= MaxArbiters).
	for i := 1; i < n; i++ {
		key := sorted[i]
		j := i - 1
		for j >= 0 && sorted[j] > key {
			sorted[j+1] = sorted[j]
			j--
		}
		sorted[j+1] = key
	}

	mid := n / 2
	if n%2 == 1 {
		return sorted[mid], true
	}
	return (sorted[mid-1] + sorted[mid]) / 2, true
}

// CanTransitionBounty validates allowed bounty-level state transitions.
func CanTransitionBounty(from string, to string) bool {
	switch from {
	case BountyOpen:
		return to == BountyClaimed || to == BountyExpired
	case BountyClaimed:
		return to == BountySettled || to == BountyExpired
	default:
		return false
	}
}

// CanTransitionMilestone validates allowed milestone-level state transitions.
func CanTransitionMilestone(from string, to string) bool {
	switch from {
	case MilestonePending:
		return to == MilestoneSubmitted || to == MilestoneClawedBack
	case MilestoneSubmitted:
		return to == MilestoneApproved || to == MilestoneDisputed || to == MilestoneClawedBack
	case MilestoneDisputed:
		return to == MilestoneResolved
	default:
		return false
	}
}

// CanClawbackMilestone returns true iff the bounty deadline has elapsed and
// the milestone is still eligible for sponsor clawback (pending or un-disputed submitted).
// Disputed milestones are explicitly shielded from unilateral clawback until arbiters rule.
func CanClawbackMilestone(nowUnix int64, deadlineUnix int64, status string) bool {
	if nowUnix < deadlineUnix {
		return false
	}
	return status == MilestonePending || status == MilestoneSubmitted
}

// FormatUgnot renders an int64 ugnot balance as a deterministic human-readable
// GNOT string with 6 fractional digits (e.g. 1500000 -> "1.500000 GNOT").
func FormatUgnot(ugnot int64) string {
	neg := ugnot < 0
	var abs uint64
	if neg {
		abs = uint64(-(ugnot + 1)) + 1
	} else {
		abs = uint64(ugnot)
	}
	whole := abs / uint64(UgnotPerGnot)
	frac := abs % uint64(UgnotPerGnot)
	fracStr := strconv.FormatUint(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	prefix := ""
	if neg {
		prefix = "-"
	}
	return prefix + strconv.FormatUint(whole, 10) + "." + fracStr + " GNOT"
}
