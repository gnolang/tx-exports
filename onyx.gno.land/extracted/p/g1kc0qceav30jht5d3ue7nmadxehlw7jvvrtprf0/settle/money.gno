package settle

import (
	"errors"
	"strconv"
	"strings"
)

var ErrBadAmount = errors.New("settle: invalid amount")

// ParseAmount reads a decimal string like "12.5" or "1,250.00" into minor
// units with the given number of decimals ("12.5", 2 -> 1250). It rejects
// negatives, more decimals than the currency has, and anything over 1e15 minor
// units.
func ParseAmount(s string, decimals int) (int64, error) {
	s = strings.ReplaceAll(strings.TrimSpace(s), ",", "")
	if s == "" || decimals < 0 || decimals > 9 {
		return 0, ErrBadAmount
	}
	whole, frac := s, ""
	if i := strings.IndexByte(s, '.'); i >= 0 {
		whole, frac = s[:i], s[i+1:]
	}
	if whole == "" {
		whole = "0"
	}
	if len(frac) > decimals || !digits(whole) || (frac != "" && !digits(frac)) {
		return 0, ErrBadAmount
	}
	frac += strings.Repeat("0", decimals-len(frac))
	n, err := strconv.ParseInt(whole+frac, 10, 64)
	if err != nil || n > 1e15 {
		return 0, ErrBadAmount
	}
	return n, nil
}

// FormatAmount is the inverse of ParseAmount: (1250, 2) -> "12.50".
// Thousands get a comma, so 123456789 at 2 decimals is "1,234,567.89".
func FormatAmount(n int64, decimals int) string {
	neg := n < 0
	if neg {
		n = -n
	}
	s := strconv.FormatInt(n, 10)
	if len(s) <= decimals {
		s = strings.Repeat("0", decimals-len(s)+1) + s
	}
	whole, frac := s[:len(s)-decimals], s[len(s)-decimals:]

	var b strings.Builder
	if neg {
		b.WriteByte('-')
	}
	for i, r := range whole {
		if i > 0 && (len(whole)-i)%3 == 0 {
			b.WriteByte(',')
		}
		b.WriteRune(r)
	}
	if decimals > 0 {
		b.WriteByte('.')
		b.WriteString(frac)
	}
	return b.String()
}

func digits(s string) bool {
	for _, r := range s {
		if r < '0' || r > '9' {
			return false
		}
	}
	return s != ""
}
