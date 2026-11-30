package hisaab

import (
	"errors"
	"strconv"
	"strings"
)

// Amounts are stored as int64 paise (1 rupee = 100 paise).
// The cap keeps sums of many entries far away from int64 overflow.
const maxAmount int64 = 1_000_000_000_000 // 1,000 crore rupees, in paise

var errBadAmount = errors.New("hisaab: amount must look like 250, 1,200 or 99.50 and be more than zero")

// parseAmount turns "1,200.5" or "₹99.50" into paise.
func parseAmount(s string) (int64, error) {
	s = strings.TrimSpace(s)
	s = strings.TrimPrefix(s, "₹")
	s = strings.TrimPrefix(s, "Rs.")
	s = strings.TrimPrefix(s, "Rs")
	s = strings.TrimSpace(strings.ReplaceAll(s, ",", ""))
	if s == "" {
		return 0, errBadAmount
	}
	whole, frac := s, ""
	if i := strings.IndexByte(s, '.'); i >= 0 {
		whole, frac = s[:i], s[i+1:]
	}
	if whole == "" || len(whole) > 12 || len(frac) > 2 || !allDigits(whole) || !allDigits(frac) {
		return 0, errBadAmount
	}
	for len(frac) < 2 {
		frac += "0"
	}
	r, err := strconv.ParseInt(whole, 10, 64)
	if err != nil {
		return 0, errBadAmount
	}
	p, err := strconv.ParseInt(frac, 10, 64)
	if err != nil {
		return 0, errBadAmount
	}
	total := r*100 + p
	if total <= 0 || total > maxAmount {
		return 0, errBadAmount
	}
	return total, nil
}

func allDigits(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

// formatAmount renders paise as ₹1,23,456.50 (Indian digit grouping).
// Whole-rupee values drop the ".00".
func formatAmount(paise int64) string {
	neg := paise < 0
	if neg {
		paise = -paise
	}
	rupees := strconv.FormatInt(paise/100, 10)
	out := groupIndian(rupees)
	if p := paise % 100; p != 0 {
		ps := strconv.FormatInt(p, 10)
		if len(ps) == 1 {
			ps = "0" + ps
		}
		out += "." + ps
	}
	if neg {
		return "-₹" + out
	}
	return "₹" + out
}

// groupIndian puts commas the Indian way: last three digits, then pairs.
func groupIndian(d string) string {
	if len(d) <= 3 {
		return d
	}
	head, tail := d[:len(d)-3], d[len(d)-3:]
	var parts []string
	for len(head) > 2 {
		parts = append([]string{head[len(head)-2:]}, parts...)
		head = head[:len(head)-2]
	}
	if head != "" {
		parts = append([]string{head}, parts...)
	}
	return strings.Join(parts, ",") + "," + tail
}
