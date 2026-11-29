// Package streammath provides pure, deterministic, overflow-safe int64 math
// and rendering helpers for per-second payment streaming, cliff vesting, and
// stepped milestone releases on Gno.land.
//
// Any Gno realm (DAO payroll, grant distributor, contributor treasury) can
// import this stateless package directly with zero side effects.
package streammath

import (
	"math"
	"math/bits"
	"strconv"
	"strings"
)

const (
	// UgnotPerGnot is the number of ugnot in 1 GNOT (10^6).
	UgnotPerGnot int64 = 1_000_000
	// MaxBps represents 100.00% in basis points.
	MaxBps int64 = 10_000
)

// ValidateSchedule verifies schedule bounds and returns an empty string if
// valid, or a human-readable error message otherwise.
//
// Rules:
//   - deposit > 0
//   - start >= 0
//   - end > start
//   - cliff >= start && cliff <= end
//   - steps >= 0 && (steps <= 1 || steps <= end-start)
func ValidateSchedule(deposit, start, cliff, end, steps int64) string {
	if deposit <= 0 {
		return "deposit must be positive"
	}
	if start < 0 {
		return "start time must be non-negative"
	}
	if end <= start {
		return "end time must be greater than start time"
	}
	if cliff < start {
		return "cliff time cannot precede start time"
	}
	if cliff > end {
		return "cliff time cannot exceed end time"
	}
	if steps < 0 {
		return "steps must be non-negative"
	}
	if steps > 1 && steps > end-start {
		return "steps cannot exceed stream duration in seconds"
	}
	return ""
}

// MulDiv computes floor((a * b) / d) using exact 128-bit intermediate
// arithmetic via math/bits, preventing int64 overflow even at math.MaxInt64.
// Panics if a < 0, b < 0, d <= 0, or if the quotient overflows int64.
func MulDiv(a, b, d int64) int64 {
	if a < 0 || b < 0 {
		panic("streammath: MulDiv requires non-negative operands")
	}
	if d <= 0 {
		panic("streammath: MulDiv requires positive divisor")
	}
	if a == 0 || b == 0 {
		return 0
	}
	if b == d {
		return a
	}
	if a == d {
		return b
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	ud := uint64(d)
	if hi >= ud {
		panic("streammath: MulDiv quotient overflow")
	}
	q, _ := bits.Div64(hi, lo, ud)
	if q > uint64(math.MaxInt64) {
		panic("streammath: MulDiv int64 overflow")
	}
	return int64(q)
}

// VestedAmount returns the exact integer amount vested at unix timestamp `now`.
//
// Schedule semantics:
//   - If now < start or now < cliff: returns 0.
//   - If now >= end: returns deposit.
//   - If steps <= 1: continuous per-second linear vesting floor(deposit * (now - start) / (end - start)).
//   - If steps >= 2: discrete stepped milestone vesting with `steps` equal intervals
//     across [start, end]; completed = floor(steps * (now - start) / (end - start)),
//     vested = floor(deposit * completed / steps).
//
// Panics if schedule bounds are invalid.
func VestedAmount(deposit, start, cliff, end, steps, now int64) int64 {
	if msg := ValidateSchedule(deposit, start, cliff, end, steps); msg != "" {
		panic("streammath: " + msg)
	}
	if now < start || now < cliff {
		return 0
	}
	if now >= end {
		return deposit
	}

	elapsed := now - start
	duration := end - start

	if steps <= 1 {
		return MulDiv(deposit, elapsed, duration)
	}

	completed := MulDiv(steps, elapsed, duration)
	return MulDiv(deposit, completed, steps)
}

// WithdrawableAmount returns the currently claimable amount (vested - withdrawn),
// clamped to zero if already fully withdrawn up to `now`.
func WithdrawableAmount(deposit, withdrawn, start, cliff, end, steps, now int64) int64 {
	if withdrawn < 0 || withdrawn > deposit {
		panic("streammath: withdrawn out of bounds")
	}
	vested := VestedAmount(deposit, start, cliff, end, steps, now)
	if vested <= withdrawn {
		return 0
	}
	return vested - withdrawn
}

// SplitOnCancel atomically partitions the remaining unwithdrawn balance on
// cancellation at timestamp `now` into (recipientPayout, senderRefund).
//
// Zero-dust conservation invariant (holds for all valid inputs and timestamps):
//
//	withdrawn + recipientPayout + senderRefund == deposit
//	recipientPayout >= 0 && senderRefund >= 0
func SplitOnCancel(deposit, withdrawn, start, cliff, end, steps, now int64) (recipientPayout int64, senderRefund int64) {
	if withdrawn < 0 || withdrawn > deposit {
		panic("streammath: withdrawn out of bounds")
	}
	vested := VestedAmount(deposit, start, cliff, end, steps, now)
	if vested < withdrawn {
		vested = withdrawn
	}
	recipientPayout = vested - withdrawn
	senderRefund = deposit - vested
	return recipientPayout, senderRefund
}

// ScheduleKind returns a canonical human-readable schedule label.
func ScheduleKind(start, cliff, steps int64) string {
	hasCliff := cliff > start
	if steps >= 2 {
		if hasCliff {
			return "Cliff + Stepped"
		}
		return "Stepped"
	}
	if hasCliff {
		return "Cliff + Linear"
	}
	return "Linear"
}

// ProgressBps returns progress in basis points [0, 10000].
func ProgressBps(part, total int64) int64 {
	if total <= 0 || part <= 0 {
		return 0
	}
	if part >= total {
		return MaxBps
	}
	return MulDiv(part, MaxBps, total)
}

// FormatBps formats basis points (0..10000) as a percentage string like "42.50%".
func FormatBps(bps int64) string {
	if bps < 0 {
		bps = 0
	}
	if bps > MaxBps {
		bps = MaxBps
	}
	whole := bps / 100
	frac := bps % 100
	fracStr := strconv.FormatInt(frac, 10)
	if frac < 10 {
		fracStr = "0" + fracStr
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + "%"
}

// RenderBar renders a fixed-width Markdown progress bar with percentage,
// e.g. "[████████░░░░░░░░░░░░] 40.00%".
func RenderBar(vested, deposit int64, width int) string {
	if width <= 0 {
		width = 20
	}
	bps := ProgressBps(vested, deposit)
	filled := int(MulDiv(int64(width), bps, MaxBps))
	if filled > width {
		filled = width
	}
	var sb strings.Builder
	sb.WriteByte('[')
	for i := 0; i < width; i++ {
		if i < filled {
			sb.WriteString("█")
		} else {
			sb.WriteString("░")
		}
	}
	sb.WriteString("] ")
	sb.WriteString(FormatBps(bps))
	return sb.String()
}

// RenderSparkline renders a compact Unicode sparkline of the vesting curve
// across `samples` buckets (default 16), marking the current bucket with '|'.
func RenderSparkline(deposit, start, cliff, end, steps, now int64, samples int) string {
	if samples < 4 {
		samples = 16
	}
	if ValidateSchedule(deposit, start, cliff, end, steps) != "" {
		return ""
	}
	blocks := []string{"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}
	duration := end - start

	nowIdx := -1
	if now >= start && now <= end {
		nowIdx = int(MulDiv(int64(samples-1), now-start, duration))
	}

	var sb strings.Builder
	for i := 0; i < samples; i++ {
		t := start + MulDiv(duration, int64(i), int64(samples-1))
		v := VestedAmount(deposit, start, cliff, end, steps, t)
		level := int(MulDiv(int64(len(blocks)-1), v, deposit))
		if i == nowIdx {
			sb.WriteByte('|')
		}
		sb.WriteString(blocks[level])
	}
	if now > end {
		sb.WriteByte('|')
	}
	return sb.String()
}

// FormatUgnot formats an integer ugnot balance into exact GNOT notation without
// floating-point imprecision (e.g., 1500000 -> "1.500000 GNOT").
func FormatUgnot(ugnot int64) string {
	neg := false
	u := ugnot
	if u < 0 {
		neg = true
		u = -u
	}
	whole := u / UgnotPerGnot
	rem := u % UgnotPerGnot

	remStr := strconv.FormatInt(rem, 10)
	for len(remStr) < 6 {
		remStr = "0" + remStr
	}

	var sb strings.Builder
	if neg {
		sb.WriteByte('-')
	}
	sb.WriteString(strconv.FormatInt(whole, 10))
	sb.WriteByte('.')
	sb.WriteString(remStr)
	sb.WriteString(" GNOT")
	return sb.String()
}

// EscapeJSON escapes arbitrary UTF-8 strings for safe embedding inside JSON
// string literals per RFC 8259.
func EscapeJSON(s string) string {
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			sb.WriteString(`\"`)
		case '\\':
			sb.WriteString(`\\`)
		case '\n':
			sb.WriteString(`\n`)
		case '\r':
			sb.WriteString(`\r`)
		case '\t':
			sb.WriteString(`\t`)
		case '\b':
			sb.WriteString(`\b`)
		case '\f':
			sb.WriteString(`\f`)
		default:
			if c < 0x20 {
				hex := strconv.FormatInt(int64(c), 16)
				if len(hex) == 1 {
					sb.WriteString(`\u000` + hex)
				} else {
					sb.WriteString(`\u00` + hex)
				}
			} else {
				sb.WriteByte(c)
			}
		}
	}
	return sb.String()
}
