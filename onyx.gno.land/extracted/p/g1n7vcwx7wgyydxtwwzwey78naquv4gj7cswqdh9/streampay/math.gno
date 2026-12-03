// Package streampay provides pure, deterministic, overflow-safe math,
// multi-recipient BPS splitting, and on-chain SVG chart rendering primitives
// for continuous ugnot streaming and cliff-vesting protocols on Gno.land.
package streampay

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

const (
	// MaxBPS represents 100.00% in basis points.
	MaxBPS int64 = 10_000
	// MicroPerGNOT is the number of ugnot in 1 GNOT.
	MicroPerGNOT int64 = 1_000_000
)

// MulDivFloor computes floor(a * b / d) for non-negative int64 values without
// overflowing int64 intermediate products. Panics if a < 0, b < 0, or d <= 0.
func MulDivFloor(a, b, d int64) int64 {
	if a < 0 || b < 0 || d <= 0 {
		panic("streampay: invalid MulDivFloor arguments")
	}
	if a == 0 || b == 0 {
		return 0
	}
	// Fast path when a*b fits in int64.
	if a <= (1<<62)/b {
		return (a * b) / d
	}
	// Overflow-safe decomposition: a = q*d + r
	q := a / d
	r := a % d
	// q*b + (r*b)/d; guard against final overflow if result exceeds int64.
	if q > 0 && b > (1<<63-1)/q {
		panic("streampay: MulDivFloor overflow")
	}
	part1 := q * b
	var part2 int64
	if r == 0 {
		part2 = 0
	} else if r <= (1<<62)/b {
		part2 = (r * b) / d
	} else {
		// Split b similarly when both r and b are huge.
		qb := b / d
		rb := b % d
		part2 = r*qb + (r*rb)/d
	}
	if part1 > (1<<63-1)-part2 {
		panic("streampay: MulDivFloor result overflow")
	}
	return part1 + part2
}

// VestedAmount calculates the exact total ugnot vested at timestamp nowUnix
// for a linear stream with optional cliff.
//
// Invariants:
//   - Always returns a value in [0, total].
//   - Monotonically non-decreasing in nowUnix.
//   - Returns 0 while nowUnix < cliffUnix (or nowUnix <= startUnix).
//   - Returns total once nowUnix >= endUnix.
func VestedAmount(total, startUnix, cliffUnix, endUnix, nowUnix int64) int64 {
	if total <= 0 {
		return 0
	}
	if endUnix <= startUnix {
		if nowUnix >= startUnix {
			return total
		}
		return 0
	}
	if nowUnix <= startUnix {
		return 0
	}
	if cliffUnix > startUnix && nowUnix < cliffUnix {
		return 0
	}
	if nowUnix >= endUnix {
		return total
	}
	elapsed := nowUnix - startUnix
	duration := endUnix - startUnix
	vested := MulDivFloor(total, elapsed, duration)
	if vested > total {
		return total
	}
	return vested
}

// SplitAmounts divides total across weightsBps (which must sum to MaxBPS = 10000).
// Every share is floored and any rounding remainder (at most len(weightsBps)-1 ugnot)
// is distributed 1 ugnot at a time starting from the largest weight so that
// sum(result) == total with zero dust loss.
func SplitAmounts(total int64, weightsBps []int64) []int64 {
	if total <= 0 {
		panic("streampay: split total must be positive")
	}
	n := len(weightsBps)
	if n == 0 {
		panic("streampay: empty split weights")
	}
	var sumBps int64
	maxIdx := 0
	for i, w := range weightsBps {
		if w <= 0 {
			panic("streampay: each split weight must be positive")
		}
		sumBps += w
		if w > weightsBps[maxIdx] {
			maxIdx = i
		}
	}
	if sumBps != MaxBPS {
		panic(ufmt.Sprintf("streampay: split weights must sum to %d bps, got %d", MaxBPS, sumBps))
	}

	out := make([]int64, n)
	var allocated int64
	for i, w := range weightsBps {
		share := MulDivFloor(total, w, MaxBPS)
		out[i] = share
		allocated += share
	}
	rem := total - allocated
	// Distribute remainder deterministically starting from maxIdx so sum == total.
	for i := 0; rem > 0; i++ {
		out[(maxIdx+i)%n]++
		rem--
	}
	return out
}

// TopUpNewEndTime computes the new end timestamp when adding addedAmount ugnot
// to an active stream while preserving the original flow rate (total / duration).
// Always extends endUnix by at least 1 second if addedAmount > 0.
func TopUpNewEndTime(oldTotal, oldStartUnix, oldEndUnix, addedAmount int64) int64 {
	if oldTotal <= 0 || addedAmount <= 0 || oldEndUnix <= oldStartUnix {
		panic("streampay: invalid top-up parameters")
	}
	oldDur := oldEndUnix - oldStartUnix
	extraSec := MulDivFloor(oldDur, addedAmount, oldTotal)
	if extraSec < 1 {
		extraSec = 1
	}
	return oldEndUnix + extraSec
}

// FormatGNOT formats a ugnot amount into a clean human-readable GNOT string.
func FormatGNOT(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / MicroPerGNOT
	frac := ugnot % MicroPerGNOT
	prefix := ""
	if neg {
		prefix = "-"
	}
	if frac == 0 {
		return ufmt.Sprintf("%s%d GNOT", prefix, whole)
	}
	// Pad to 6 digits and trim trailing zeros.
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	return ufmt.Sprintf("%s%d.%s GNOT", prefix, whole, fracStr)
}

// ProgressPercent returns an integer percentage in [0, 100].
func ProgressPercent(part, total int64) int64 {
	if total <= 0 || part <= 0 {
		return 0
	}
	if part >= total {
		return 100
	}
	return MulDivFloor(part, 100, total)
}

// EncodeSVGDataURI encodes a raw SVG string as a gnoweb-compatible Markdown image.
func EncodeSVGDataURI(alt, svg string) string {
	b64 := base64.StdEncoding.EncodeToString([]byte(svg))
	return ufmt.Sprintf("![%s](data:image/svg+xml;base64,%s)", alt, b64)
}
