// Package policymath provides pure, deterministic treasury security primitives
// for M-of-N multisig validation, value-scaled timelock queues, and weighted
// two-bucket rolling epoch spending caps on Gno.land.
//
// All arithmetic uses exact 128-bit unsigned intermediate multiplication and
// division so callers are protected against int64 overflow across [0, MaxInt64].
package policymath

import (
	"math"
	"strconv"
	"strings"
)

const (
	// MaxSigners bounds signer sets to guarantee O(1)-bounded gas and storage.
	MaxSigners = 32
	// BpsDenominator represents 100.00% in basis points.
	BpsDenominator int64 = 10_000
	// MicroGnotPerGnot is the native denomination divisor (1 GNOT = 1,000,000 ugnot).
	MicroGnotPerGnot int64 = 1_000_000
)

// EpochState stores the O(1) weighted two-bucket rolling spending-cap window.
// Keeping PrevSpent alongside CurrentSpent prevents epoch-boundary double-drain
// bursts without unbounded per-transaction timestamp arrays.
type EpochState struct {
	WindowStart  int64
	CurrentSpent int64
	PrevSpent    int64
}

// ParseAndCanonicalizeSigners parses a comma-separated list of Bech32 Gno addresses,
// rejects empty/invalid/duplicate addresses and oversized sets, and returns the
// lexicographically sorted canonical signer list.
func ParseAndCanonicalizeSigners(csv string) ([]address, string) {
	trimmed := strings.TrimSpace(csv)
	if trimmed == "" {
		return nil, "signers list cannot be empty"
	}

	rawParts := strings.Split(trimmed, ",")
	if len(rawParts) > MaxSigners {
		return nil, "signers count exceeds maximum of 32"
	}

	signers := make([]address, 0, len(rawParts))
	for _, part := range rawParts {
		token := strings.TrimSpace(part)
		if token == "" {
			return nil, "signer address cannot be empty"
		}
		addr := address(token)
		if !addr.IsValid() {
			return nil, "invalid signer address: " + token
		}
		signers = append(signers, addr)
	}

	// Canonical ascending insertion sort (n <= 32, zero external deps).
	for i := 1; i < len(signers); i++ {
		key := signers[i]
		j := i - 1
		for j >= 0 && string(signers[j]) > string(key) {
			signers[j+1] = signers[j]
			j--
		}
		signers[j+1] = key
	}

	// Reject duplicates in canonical sorted order.
	for i := 1; i < len(signers); i++ {
		if signers[i] == signers[i-1] {
			return nil, "duplicate signer address: " + string(signers[i])
		}
	}

	return signers, ""
}

// ValidatePolicy verifies an M-of-N signer set, threshold, rolling epoch window,
// and value-scaled timelock bounds. Returns "" when valid, or an actionable error.
func ValidatePolicy(
	signers []address,
	threshold int,
	epochCapUgnot int64,
	epochDurationSec int64,
	minDelaySec int64,
	maxDelaySec int64,
) string {
	n := len(signers)
	if n == 0 {
		return "signers list cannot be empty"
	}
	if n > MaxSigners {
		return "signers count exceeds maximum of 32"
	}

	for i := 0; i < n; i++ {
		if signers[i] == "" {
			return "signer address cannot be empty"
		}
		if !signers[i].IsValid() {
			return "invalid signer address: " + string(signers[i])
		}
		for j := i + 1; j < n; j++ {
			if signers[i] == signers[j] {
				return "duplicate signer address: " + string(signers[i])
			}
		}
	}

	if threshold < 1 {
		return "threshold must be at least 1"
	}
	if threshold > n {
		return "threshold cannot exceed signer count"
	}
	if epochCapUgnot < 0 {
		return "epoch cap cannot be negative"
	}
	if epochDurationSec <= 0 {
		return "epoch duration must be positive"
	}
	if minDelaySec < 0 {
		return "min delay cannot be negative"
	}
	if maxDelaySec < minDelaySec {
		return "max delay cannot be less than min delay"
	}
	return ""
}

// RequiredDelaySec computes the deterministic value-scaled timelock delay in seconds.
//   - Small operational payouts (amount <= 0) execute at minDelaySec.
//   - Large payouts (amount >= epochCapUgnot) scale up to maxDelaySec.
//   - Intermediate payouts scale monotonically:
//     minDelaySec + floor((maxDelaySec - minDelaySec) * amountUgnot / epochCapUgnot).
//   - Uncapped vaults (epochCapUgnot <= 0) conservatively apply maxDelaySec for positive payouts.
func RequiredDelaySec(amountUgnot, epochCapUgnot, minDelaySec, maxDelaySec int64) int64 {
	if minDelaySec < 0 {
		minDelaySec = 0
	}
	if maxDelaySec < minDelaySec {
		maxDelaySec = minDelaySec
	}
	if amountUgnot <= 0 || maxDelaySec == minDelaySec {
		return minDelaySec
	}
	if epochCapUgnot <= 0 || amountUgnot >= epochCapUgnot {
		return maxDelaySec
	}

	span := maxDelaySec - minDelaySec
	extra := MulDivFloor(span, amountUgnot, epochCapUgnot)
	return minDelaySec + extra
}

// EffectiveEpochSpent advances the two-bucket rolling epoch state to `now` and returns
// the conservative effective rolling spend over the trailing `epochDurationSec` seconds.
//
// Carry-over from PrevSpent decays linearly across the current bucket using ceiling
// rounding so attackers cannot split transfers across an epoch boundary to exceed the cap.
func EffectiveEpochSpent(state EpochState, epochDurationSec int64, now int64) (int64, EpochState) {
	if epochDurationSec <= 0 {
		return addSaturating(state.PrevSpent, state.CurrentSpent), state
	}

	next := state
	if next.WindowStart == 0 {
		next.WindowStart = now
		next.CurrentSpent = 0
		next.PrevSpent = 0
		return 0, next
	}

	if now < next.WindowStart {
		// Defensive non-monotonic clock guard: retain full prior+current spend conservatively.
		return addSaturating(next.PrevSpent, next.CurrentSpent), next
	}

	elapsed := now - next.WindowStart
	if elapsed >= epochDurationSec {
		steps := elapsed / epochDurationSec
		if steps >= 2 {
			next.PrevSpent = 0
			next.CurrentSpent = 0
			// Advance aligned to epochDurationSec without overflowing int64.
			if steps <= (math.MaxInt64-next.WindowStart)/epochDurationSec {
				next.WindowStart += steps * epochDurationSec
			} else {
				next.WindowStart = now
			}
			return 0, next
		}
		// Exactly one epoch step elapsed: shift CurrentSpent into PrevSpent.
		next.PrevSpent = next.CurrentSpent
		next.CurrentSpent = 0
		next.WindowStart += epochDurationSec
		elapsed = now - next.WindowStart
	}

	prevWeight := epochDurationSec - elapsed // strictly in (0, epochDurationSec]
	carryOver := MulDivCeil(next.PrevSpent, prevWeight, epochDurationSec)
	effective := addSaturating(carryOver, next.CurrentSpent)
	return effective, next
}

// RemainingEpochCap returns how many ugnot can still be spent immediately at `now`
// under the vault's rolling epoch spending cap. Returns math.MaxInt64 when uncapped (epochCapUgnot == 0).
func RemainingEpochCap(state EpochState, epochCapUgnot int64, epochDurationSec int64, now int64) int64 {
	if epochCapUgnot < 0 {
		return 0
	}
	if epochCapUgnot == 0 {
		return math.MaxInt64
	}
	effective, _ := EffectiveEpochSpent(state, epochDurationSec, now)
	if effective >= epochCapUgnot {
		return 0
	}
	return epochCapUgnot - effective
}

// CheckAndConsumeEpochCap validates whether `amountUgnot` fits within the rolling epoch
// spending cap at `now`, returning the updated EpochState when allowed.
// When `epochCapUgnot == 0`, the cap is disabled (tracking still advances cleanly).
func CheckAndConsumeEpochCap(
	state EpochState,
	amountUgnot int64,
	epochCapUgnot int64,
	epochDurationSec int64,
	now int64,
) (EpochState, bool, string) {
	if amountUgnot <= 0 {
		return state, false, "transfer amount must be positive"
	}
	if epochCapUgnot < 0 {
		return state, false, "epoch cap cannot be negative"
	}
	if epochDurationSec <= 0 {
		return state, false, "epoch duration must be positive"
	}

	effective, advanced := EffectiveEpochSpent(state, epochDurationSec, now)

	if epochCapUgnot > 0 {
		if effective >= epochCapUgnot || amountUgnot > epochCapUgnot-effective {
			return state, false, "rolling epoch spending cap exceeded"
		}
	}

	if advanced.CurrentSpent > math.MaxInt64-amountUgnot {
		return state, false, "epoch spend counter overflow"
	}
	advanced.CurrentSpent += amountUgnot
	return advanced, true, ""
}

// HasQuorum returns true iff threshold is positive and approvals >= threshold.
func HasQuorum(approvals int, threshold int) bool {
	return threshold > 0 && approvals >= threshold
}

// UtilizationBps returns used/limit scaled to basis points [0, 10000].
func UtilizationBps(used int64, limit int64) int64 {
	if used <= 0 || limit <= 0 {
		return 0
	}
	if used >= limit {
		return BpsDenominator
	}
	return MulDivFloor(used, BpsDenominator, limit)
}

// MulDivFloor computes floor(a * b / d) for non-negative int64 values without intermediate
// int64 overflow, saturating at math.MaxInt64 if the true quotient exceeds MaxInt64.
func MulDivFloor(a, b, d int64) int64 {
	if a <= 0 || b <= 0 || d <= 0 {
		return 0
	}
	q, _, overflow := mulDivUint128(uint64(a), uint64(b), uint64(d))
	if overflow || q > uint64(math.MaxInt64) {
		return math.MaxInt64
	}
	return int64(q)
}

// MulDivCeil computes ceil(a * b / d) for non-negative int64 values without intermediate
// int64 overflow, saturating at math.MaxInt64 if the true quotient exceeds MaxInt64.
func MulDivCeil(a, b, d int64) int64 {
	if a <= 0 || b <= 0 || d <= 0 {
		return 0
	}
	q, rem, overflow := mulDivUint128(uint64(a), uint64(b), uint64(d))
	if overflow || q > uint64(math.MaxInt64) {
		return math.MaxInt64
	}
	if rem > 0 {
		if q == uint64(math.MaxInt64) {
			return math.MaxInt64
		}
		q++
	}
	return int64(q)
}

// mulDivUint128 computes exact 128-bit (a * b) / d and remainder using pure 32-bit
// partial products and binary long division (zero external dependencies).
func mulDivUint128(a, b, d uint64) (q uint64, rem uint64, overflow bool) {
	const loMask = uint64(0xffffffff)
	a0, a1 := a&loMask, a>>32
	b0, b1 := b&loMask, b>>32

	p00 := a0 * b0
	p01 := a0 * b1
	p10 := a1 * b0
	p11 := a1 * b1

	mid := (p00 >> 32) + (p01 & loMask) + (p10 & loMask)
	lo := (p00 & loMask) | (mid << 32)
	hi := p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32)

	if hi >= d {
		return 0, 0, true
	}

	rem = hi
	for i := 63; i >= 0; i-- {
		bit := (lo >> uint(i)) & 1
		carry := (rem >> 63) == 1
		rem = (rem << 1) | bit
		if carry || rem >= d {
			rem -= d
			q |= uint64(1) << uint(i)
		}
	}
	return q, rem, false
}

func addSaturating(a, b int64) int64 {
	if a < 0 {
		a = 0
	}
	if b < 0 {
		b = 0
	}
	if a > math.MaxInt64-b {
		return math.MaxInt64
	}
	return a + b
}

// FormatUgnot formats ugnot as a human-readable GNOT string (6 decimal places).
func FormatUgnot(ugnot int64) string {
	neg := ugnot < 0
	var abs uint64
	if neg {
		abs = uint64(-(ugnot + 1)) + 1
	} else {
		abs = uint64(ugnot)
	}
	whole := abs / uint64(MicroGnotPerGnot)
	frac := abs % uint64(MicroGnotPerGnot)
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

// FormatDuration renders a duration in seconds as a compact human-readable label.
func FormatDuration(sec int64) string {
	if sec <= 0 {
		return "0s"
	}
	days := sec / 86400
	rem := sec % 86400
	hours := rem / 3600
	rem %= 3600
	mins := rem / 60
	secs := rem % 60

	var parts []string
	if days > 0 {
		parts = append(parts, strconv.FormatInt(days, 10)+"d")
	}
	if hours > 0 {
		parts = append(parts, strconv.FormatInt(hours, 10)+"h")
	}
	if mins > 0 {
		parts = append(parts, strconv.FormatInt(mins, 10)+"m")
	}
	if secs > 0 || len(parts) == 0 {
		parts = append(parts, strconv.FormatInt(secs, 10)+"s")
	}
	return strings.Join(parts, " ")
}

// RenderBar renders a compact monospace ASCII progress bar with percentage.
func RenderBar(current, limit int64, width int) string {
	if width < 4 {
		width = 10
	}
	bps := UtilizationBps(current, limit)
	filled := int(MulDivFloor(bps, int64(width), BpsDenominator))
	if filled > width {
		filled = width
	}
	var sb strings.Builder
	sb.WriteByte('[')
	for i := 0; i < width; i++ {
		if i < filled {
			sb.WriteByte('#')
		} else {
			sb.WriteByte('-')
		}
	}
	sb.WriteByte(']')
	pctWhole := bps / 100
	pctFrac := bps % 100
	sb.WriteByte(' ')
	sb.WriteString(strconv.FormatInt(pctWhole, 10))
	sb.WriteByte('.')
	if pctFrac < 10 {
		sb.WriteByte('0')
	}
	sb.WriteString(strconv.FormatInt(pctFrac, 10))
	sb.WriteByte('%')
	return sb.String()
}
