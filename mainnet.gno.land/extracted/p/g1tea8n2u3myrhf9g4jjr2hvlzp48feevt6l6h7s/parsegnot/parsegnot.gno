// Package parsegnot parses human-readable GNOT amounts into ugnot.
package parsegnot

import (
	"errors"
	"strings"
)

var (
	errSyntax   = errors.New("invalid GNOT amount")
	errDecimals = errors.New("more than 6 decimal places")
	errNegative = errors.New("negative amounts are not allowed")
	errTooLarge = errors.New("amount too large")
)

// 1 GNOT = 1,000,000 ugnot. MaxInt64 ugnot is 9223372036854 GNOT plus
// 775807 ugnot, so anything past that cannot be represented.
const (
	maxWhole = uint64(9223372036854)
	maxFrac  = uint64(775807)
)

// ParseGNOT converts a decimal GNOT string like "1", "0.5" or "2.000001"
// into ugnot. Surrounding whitespace is ignored. A leading "+" and a
// trailing "." are accepted ("+1", "1." and ".5" all parse); a negative
// sign, more than six decimal places, a second dot, or anything that is
// not a digit is rejected, as is any amount past the int64 ugnot range.
func ParseGNOT(s string) (int64, error) {
	t := strings.TrimSpace(s)
	if t == "" {
		return 0, errSyntax
	}
	if t[0] == '+' || t[0] == '-' {
		if t[0] == '-' {
			return 0, errNegative
		}
		t = t[1:]
	}
	whole, frac := t, ""
	if i := strings.IndexByte(t, '.'); i >= 0 {
		whole, frac = t[:i], t[i+1:]
		if strings.IndexByte(frac, '.') >= 0 {
			return 0, errSyntax
		}
	}
	if whole == "" && frac == "" {
		return 0, errSyntax
	}
	if len(frac) > 6 {
		return 0, errDecimals
	}
	if len(whole) > 13 {
		return 0, errTooLarge
	}
	w := uint64(0)
	for i := 0; i < len(whole); i++ {
		c := whole[i]
		if c < '0' || c > '9' {
			return 0, errSyntax
		}
		w = w*10 + uint64(c-'0')
	}
	f := uint64(0)
	for i := 0; i < len(frac); i++ {
		c := frac[i]
		if c < '0' || c > '9' {
			return 0, errSyntax
		}
		f = f*10 + uint64(c-'0')
	}
	for i := len(frac); i < 6; i++ {
		f *= 10
	}
	if w > maxWhole || (w == maxWhole && f > maxFrac) {
		return 0, errTooLarge
	}
	return int64(w)*1_000_000 + int64(f), nil
}
