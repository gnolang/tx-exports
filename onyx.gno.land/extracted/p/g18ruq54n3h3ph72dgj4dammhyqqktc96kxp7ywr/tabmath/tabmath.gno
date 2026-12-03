// Package tabmath provides the small, deterministic money helpers used by
// the On The House tavern realm: splitting a tab total between patrons and
// rendering ugnot amounts as human-readable GNOT strings.
//
// It is a pure package: it holds no state and imports only the standard
// library, so it can be unit-tested off-chain and reused by other realms.
package tabmath

import (
	"strconv"
	"strings"
)

// SplitEqual splits total into n shares that differ by at most one unit.
// The first total%n shares receive the extra unit, so the shares always
// add back up to exactly total. It panics if n <= 0 or total < 0.
func SplitEqual(total int64, n int) []int64 {
	if n <= 0 {
		panic("tabmath: number of shares must be positive")
	}
	if total < 0 {
		panic("tabmath: total must not be negative")
	}
	base := total / int64(n)
	rem := total % int64(n)
	out := make([]int64, n)
	for i := range out {
		out[i] = base
		if int64(i) < rem {
			out[i]++
		}
	}
	return out
}

// Sum returns the total of a list of amounts (0 for an empty list).
func Sum(amounts []int64) int64 {
	var total int64
	for _, a := range amounts {
		total += a
	}
	return total
}

// FormatUGNOT renders a ugnot amount as a GNOT string with up to six
// decimal places, trimming trailing zeros: 2000000 -> "2 GNOT",
// 2500000 -> "2.5 GNOT", 1 -> "0.000001 GNOT".
func FormatUGNOT(amount int64) string {
	sign := ""
	if amount < 0 {
		sign = "-"
		amount = -amount
	}
	whole := amount / 1000000
	frac := amount % 1000000
	if frac == 0 {
		return sign + strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac, 10)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	fs = strings.TrimRight(fs, "0")
	return sign + strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}
