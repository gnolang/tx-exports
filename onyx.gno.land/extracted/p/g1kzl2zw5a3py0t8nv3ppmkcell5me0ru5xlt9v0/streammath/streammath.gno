// Package streammath provides pure, overflow-safe integer math for deterministic
// token streaming, cliff + linear vesting, cancellation settlement splits,
// milestone bounty tranches, and M-of-N arbiter dispute quorum resolution on gno.land.
package streammath

import (
	"strconv"
	"strings"
)

// Verdict represents the outcome of an arbiter dispute vote.
type Verdict int

const (
	VerdictNone Verdict = iota
	VerdictReleaseBuilder
	VerdictRefundSponsor
	VerdictSplit5050
)

func (v Verdict) String() string {
	switch v {
	case VerdictReleaseBuilder:
		return "RELEASE_BUILDER"
	case VerdictRefundSponsor:
		return "REFUND_SPONSOR"
	case VerdictSplit5050:
		return "SPLIT_50_50"
	default:
		return "PENDING"
	}
}

// ComputeVested returns the total cumulative amount vested at timestamp now
// for a linear stream with optional cliff.
//
// Invariants:
//   - Returns 0 if totalAmount <= 0, endTime <= startTime, or now < cliffTime (or now <= startTime).
//   - Returns totalAmount if now >= endTime.
//   - Uses division-safe 64-bit math (quotient + remainder scaling) to prevent int64 overflow
//     even for large ugnot balances (> 10^15 ugnot) over multi-year durations.
//   - Strictly monotonic in now and bounded in [0, totalAmount].
func ComputeVested(totalAmount, startTime, cliffTime, endTime, now int64) int64 {
	if totalAmount <= 0 || endTime <= startTime {
		return 0
	}
	if cliffTime < startTime {
		cliffTime = startTime
	}
	if now < cliffTime || now <= startTime {
		return 0
	}
	if now >= endTime {
		return totalAmount
	}

	elapsed := now - startTime
	duration := endTime - startTime

	// Overflow-safe floor(totalAmount * elapsed / duration):
	// totalAmount = q*duration + r  =>  totalAmount*elapsed/duration = q*elapsed + (r*elapsed)/duration
	q := totalAmount / duration
	r := totalAmount % duration
	vested := q*elapsed + mulDivOverflowSafe(r, elapsed, duration)
	if vested > totalAmount {
		return totalAmount
	}
	if vested < 0 {
		return 0
	}
	return vested
}

// mulDivOverflowSafe computes floor(a * b / d) for non-negative int64 values where a < d and b < d,
// avoiding signed 64-bit multiplication overflow via binary long multiplication / Russian peasant reduction.
func mulDivOverflowSafe(a, b, d int64) int64 {
	if a == 0 || b == 0 || d <= 0 {
		return 0
	}
	// Fast path when product fits safely in int64.
	const maxSafe = 1 << 30
	if a <= maxSafe && b <= maxSafe {
		return (a * b) / d
	}

	// Exact 64-bit modular binary accumulation: computes floor(a*b/d) without exceeding int64.
	var quot int64
	var rem int64
	// invariant: a*b == (quot*d + rem) + (curA * b)
	curA := a
	curB := b
	for curB > 0 {
		if curB&1 == 1 {
			// Add curA to rem, carrying into quot whenever rem + curA >= d.
			if rem >= d-curA {
				quot++
				rem -= d - curA
			} else {
				rem += curA
			}
		}
		curB >>= 1
		if curB > 0 {
			// Double curA modulo d, adding quotient carry into quot * curB.
			if curA >= d-curA {
				quot += curB
				curA -= d - curA
			} else {
				curA <<= 1
			}
		}
	}
	return quot
}

// ComputeClaimable returns the amount currently withdrawable by the recipient:
// max(0, vested - alreadyClaimed), capped at remaining locked balance.
func ComputeClaimable(totalAmount, alreadyClaimed, startTime, cliffTime, endTime, now int64) int64 {
	if alreadyClaimed < 0 {
		alreadyClaimed = 0
	}
	if alreadyClaimed >= totalAmount {
		return 0
	}
	vested := ComputeVested(totalAmount, startTime, cliffTime, endTime, now)
	if vested <= alreadyClaimed {
		return 0
	}
	claimable := vested - alreadyClaimed
	remaining := totalAmount - alreadyClaimed
	if claimable > remaining {
		return remaining
	}
	return claimable
}

// ComputeCancellationSplit splits the remaining locked funds upon stream cancellation at `now`.
//
// Conservation invariant:
//   alreadyClaimed + toRecipient + toSponsor == totalAmount
func ComputeCancellationSplit(totalAmount, alreadyClaimed, startTime, cliffTime, endTime, now int64) (toRecipient int64, toSponsor int64) {
	if totalAmount <= 0 || alreadyClaimed >= totalAmount {
		return 0, 0
	}
	if alreadyClaimed < 0 {
		alreadyClaimed = 0
	}
	toRecipient = ComputeClaimable(totalAmount, alreadyClaimed, startTime, cliffTime, endTime, now)
	remaining := totalAmount - alreadyClaimed
	if toRecipient > remaining {
		toRecipient = remaining
	}
	toSponsor = remaining - toRecipient
	return toRecipient, toSponsor
}

// ComputeDisputeSplit computes the exact payout to builder and refund to sponsor for a resolved dispute.
// For VerdictSplit5050, odd 1-ugnot remainder goes to sponsor (protocol-conservative rounding).
//
// Conservation invariant:
//   toBuilder + toSponsor == lockedAmount
func ComputeDisputeSplit(lockedAmount int64, verdict Verdict) (toBuilder int64, toSponsor int64) {
	if lockedAmount <= 0 {
		return 0, 0
	}
	switch verdict {
	case VerdictReleaseBuilder:
		return lockedAmount, 0
	case VerdictRefundSponsor:
		return 0, lockedAmount
	case VerdictSplit5050:
		toBuilder = lockedAmount / 2
		toSponsor = lockedAmount - toBuilder
		return toBuilder, toSponsor
	default:
		return 0, 0
	}
}

// TallyQuorum evaluates an arbiter vote tally against the required quorum threshold.
// Returns (verdict, reached). If no single verdict reaches quorum yet, returns (VerdictNone, false).
func TallyQuorum(votesRelease, votesRefund, votesSplit, quorum int) (Verdict, bool) {
	if quorum <= 0 {
		return VerdictNone, false
	}
	if votesRelease >= quorum {
		return VerdictReleaseBuilder, true
	}
	if votesRefund >= quorum {
		return VerdictRefundSponsor, true
	}
	if votesSplit >= quorum {
		return VerdictSplit5050, true
	}
	return VerdictNone, false
}

// ProgressBps returns integer basis points [0, 10000] representing part / total.
func ProgressBps(part, total int64) int64 {
	if total <= 0 || part <= 0 {
		return 0
	}
	if part >= total {
		return 10000
	}
	return mulDivOverflowSafe(part, 10000, total)
}

// RenderProgressBar renders a fixed-width ASCII/Unicode progress bar plus percentage string,
// suitable for gnoweb Markdown rendering.
func RenderProgressBar(part, total int64, width int) string {
	if width <= 0 {
		width = 16
	}
	bps := ProgressBps(part, total)
	filled := int((bps * int64(width)) / 10000)
	if filled > width {
		filled = width
	}
	var sb strings.Builder
	sb.WriteString("[")
	for i := 0; i < width; i++ {
		if i < filled {
			sb.WriteString("█")
		} else {
			sb.WriteString("░")
		}
	}
	sb.WriteString("] ")
	whole := bps / 100
	frac := bps % 100
	sb.WriteString(strconv.FormatInt(whole, 10))
	sb.WriteString(".")
	if frac < 10 {
		sb.WriteString("0")
	}
	sb.WriteString(strconv.FormatInt(frac, 10))
	sb.WriteString("%")
	return sb.String()
}

// FormatGNOT formats an integer ugnot amount (1 GNOT = 1,000,000 ugnot) into human-readable GNOT.
func FormatGNOT(ugnot int64) string {
	neg := false
	if ugnot < 0 {
		neg = true
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	// Trim trailing zeros while keeping at least 2 decimal places for clean visual display.
	for len(fracStr) > 2 && fracStr[len(fracStr)-1] == '0' {
		fracStr = fracStr[:len(fracStr)-1]
	}
	prefix := ""
	if neg {
		prefix = "-"
	}
	return prefix + strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}
