// Package escrowkit provides deterministic, overflow-safe accounting,
// input sanitization, GnoWeb transaction links, and on-chain SVG visualizers
// for milestone-based escrow realms on Gno.land.
//
// Authored by WebinStudio for the Gnome Tavern Hackathon (Onyx testnet).
package escrowkit

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

const (
	BpsDenominator   int64 = 10000
	MaxMilestones          = 8
	MaxArbiterFeeBps int64 = 500  // 5.00% hard cap on dispute arbitration fee
	MinQuestDeposit  int64 = 1000 // 0.001 GNOT minimum to deter dust spam
	UgnotPerGnot     int64 = 1000000
)

// ParseCSV splits a comma-separated list into trimmed non-empty strings.
func ParseCSV(raw string, maxItems int) ([]string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil, errors.New("escrowkit: empty CSV input")
	}
	parts := strings.Split(raw, ",")
	if len(parts) > maxItems {
		return nil, errors.New("escrowkit: too many items")
	}
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		t := strings.TrimSpace(p)
		if t == "" {
			return nil, errors.New("escrowkit: blank item in CSV")
		}
		out = append(out, t)
	}
	return out, nil
}

// ParseAndValidateBps parses comma-separated positive basis points whose sum
// must equal BpsDenominator (10000 = 100.00%).
func ParseAndValidateBps(csv string) ([]int64, error) {
	parts, err := ParseCSV(csv, MaxMilestones)
	if err != nil {
		return nil, err
	}
	bps := make([]int64, len(parts))
	var sum int64
	for i, p := range parts {
		v, err := strconv.ParseInt(p, 10, 64)
		if err != nil || v <= 0 || v > BpsDenominator {
			return nil, errors.New("escrowkit: basis point value must be in 1..10000")
		}
		bps[i] = v
		sum += v
	}
	if sum != BpsDenominator {
		return nil, errors.New("escrowkit: basis points must sum to 10000")
	}
	return bps, nil
}

// MulDivBps computes (amount * bps) / 10000 without int64 multiplication overflow.
func MulDivBps(amount int64, bps int64) int64 {
	if amount <= 0 || bps <= 0 {
		return 0
	}
	if bps >= BpsDenominator {
		return amount
	}
	q := amount / BpsDenominator
	r := amount % BpsDenominator
	return q*bps + (r*bps)/BpsDenominator
}

// SplitByBps divides total ugnot across milestones according to bps (summing to 10000).
// Any indivisible rounding dust is assigned to the final milestone so that
// sum(out) == total holds unconditionally.
func SplitByBps(total int64, bps []int64) ([]int64, error) {
	if total <= 0 {
		return nil, errors.New("escrowkit: total must be positive")
	}
	if len(bps) == 0 || len(bps) > MaxMilestones {
		return nil, errors.New("escrowkit: invalid milestone count")
	}
	var sumBps int64
	for _, b := range bps {
		if b <= 0 || b > BpsDenominator {
			return nil, errors.New("escrowkit: invalid bps weight")
		}
		sumBps += b
	}
	if sumBps != BpsDenominator {
		return nil, errors.New("escrowkit: bps sum must equal 10000")
	}

	out := make([]int64, len(bps))
	var allocated int64
	for i := 0; i < len(bps)-1; i++ {
		share := MulDivBps(total, bps[i])
		out[i] = share
		allocated += share
	}
	out[len(bps)-1] = total - allocated
	return out, nil
}

// AllocateProportional distributes extra ugnot across active buckets using
// positive weights (e.g., original BPS weights of remaining unpaid milestones).
// Exact conservation invariant: sum(deltas) == extra.
func AllocateProportional(extra int64, weights []int64) ([]int64, error) {
	if extra <= 0 {
		return nil, errors.New("escrowkit: extra amount must be positive")
	}
	if len(weights) == 0 {
		return nil, errors.New("escrowkit: no eligible weights")
	}
	var totalWeight int64
	lastPositive := -1
	for i, w := range weights {
		if w < 0 {
			return nil, errors.New("escrowkit: negative weight")
		}
		if w > 0 {
			totalWeight += w
			lastPositive = i
		}
	}
	if totalWeight <= 0 || lastPositive == -1 {
		return nil, errors.New("escrowkit: zero total weight")
	}

	deltas := make([]int64, len(weights))
	var allocated int64
	for i, w := range weights {
		if w == 0 || i == lastPositive {
			continue
		}
		// Safe split without overflow: (extra / totalWeight)*w + ((extra % totalWeight)*w)/totalWeight
		q := extra / totalWeight
		r := extra % totalWeight
		share := q*w + (r*w)/totalWeight
		deltas[i] = share
		allocated += share
	}
	deltas[lastPositive] = extra - allocated
	return deltas, nil
}

// SplitDispute splits a disputed milestone escrow into (builderAmt, patronRefund, arbiterAmt).
// Conservation invariant: builderAmt + patronRefund + arbiterAmt == amount.
func SplitDispute(amount int64, builderShareBps int64, arbiterFeeBps int64) (int64, int64, int64, error) {
	if amount <= 0 {
		return 0, 0, 0, errors.New("escrowkit: amount must be positive")
	}
	if builderShareBps < 0 || builderShareBps > BpsDenominator {
		return 0, 0, 0, errors.New("escrowkit: builderShareBps must be 0..10000")
	}
	if arbiterFeeBps < 0 || arbiterFeeBps > MaxArbiterFeeBps {
		return 0, 0, 0, errors.New("escrowkit: arbiterFeeBps exceeds 500 bps cap")
	}

	arbiterAmt := MulDivBps(amount, arbiterFeeBps)
	net := amount - arbiterAmt
	builderAmt := MulDivBps(net, builderShareBps)
	patronRefund := net - builderAmt
	return builderAmt, patronRefund, arbiterAmt, nil
}

// FormatGNOT formats ugnot as a human-readable GNOT string with exact integer math.
func FormatGNOT(ugnot int64) string {
	neg := ""
	if ugnot < 0 {
		neg = "-"
		ugnot = -ugnot
	}
	whole := ugnot / UgnotPerGnot
	frac := ugnot % UgnotPerGnot
	if frac == 0 {
		return ufmt.Sprintf("%s%d.00 GNOT", neg, whole)
	}
	// Format 6-digit fractional part explicitly (ufmt does not zero-pad %06d).
	rawFrac := strconv.FormatInt(frac, 10)
	if len(rawFrac) < 6 {
		rawFrac = strings.Repeat("0", 6-len(rawFrac)) + rawFrac
	}
	trimmed := strings.TrimRight(rawFrac, "0")
	if len(trimmed) < 2 {
		trimmed = rawFrac[:2]
	}
	return ufmt.Sprintf("%s%d.%s GNOT", neg, whole, trimmed)
}
