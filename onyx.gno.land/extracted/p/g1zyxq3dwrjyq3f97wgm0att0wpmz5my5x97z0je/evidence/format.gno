package evidence

import (
	"strconv"
	"strings"
)

// IsValidUTF8 validates s strictly against RFC 3629 (rejects overlong sequences,
// UTF-16 surrogates U+D800..U+DFFF, truncated sequences, and codepoints > U+10FFFF).
func IsValidUTF8(s string) bool {
	n := len(s)
	for i := 0; i < n; {
		b0 := s[i]
		if b0 < 0x80 {
			i++
			continue
		}
		if b0 >= 0xC2 && b0 <= 0xDF {
			if i+1 >= n {
				return false
			}
			b1 := s[i+1]
			if b1 < 0x80 || b1 > 0xBF {
				return false
			}
			i += 2
			continue
		}
		if b0 >= 0xE0 && b0 <= 0xEF {
			if i+2 >= n {
				return false
			}
			b1, b2 := s[i+1], s[i+2]
			if b1 < 0x80 || b1 > 0xBF || b2 < 0x80 || b2 > 0xBF {
				return false
			}
			// Reject overlong 3-byte (E0 80..9F) and UTF-16 surrogates (ED A0..BF).
			if (b0 == 0xE0 && b1 < 0xA0) || (b0 == 0xED && b1 >= 0xA0) {
				return false
			}
			i += 3
			continue
		}
		if b0 >= 0xF0 && b0 <= 0xF4 {
			if i+3 >= n {
				return false
			}
			b1, b2, b3 := s[i+1], s[i+2], s[i+3]
			if b1 < 0x80 || b1 > 0xBF || b2 < 0x80 || b2 > 0xBF || b3 < 0x80 || b3 > 0xBF {
				return false
			}
			// Reject overlong 4-byte (F0 80..8F) and > U+10FFFF (F4 90..BF).
			if (b0 == 0xF0 && b1 < 0x90) || (b0 == 0xF4 && b1 >= 0x90) {
				return false
			}
			i += 4
			continue
		}
		return false
	}
	return true
}

// IsValidSlug checks that s is 1..48 lowercase ASCII [a-z0-9-], starting and ending with [a-z0-9],
// and containing no consecutive hyphens. Safe for URL paths and Markdown links.
func IsValidSlug(s string) bool {
	if len(s) == 0 || len(s) > 48 {
		return false
	}
	prevHyphen := false
	for i := 0; i < len(s); i++ {
		c := s[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		isHyphen := c == '-'
		if !isLower && !isDigit && !isHyphen {
			return false
		}
		if isHyphen {
			if i == 0 || i == len(s)-1 || prevHyphen {
				return false
			}
			prevHyphen = true
		} else {
			prevHyphen = false
		}
	}
	return true
}

// IsSafeHTTPURL validates that u is an absolute http:// or https:// URL with a valid
// non-empty ASCII hostname (and optional numeric port), rejecting userinfo (@),
// whitespace, quotes, angle brackets, and control bytes.
func IsSafeHTTPURL(u string) bool {
	if len(u) < 10 || len(u) > 256 || !IsValidUTF8(u) {
		return false
	}
	var rest string
	if strings.HasPrefix(u, "https://") {
		rest = u[8:]
	} else if strings.HasPrefix(u, "http://") {
		rest = u[7:]
	} else {
		return false
	}
	for i := 0; i < len(u); i++ {
		c := u[i]
		if c <= 0x20 || c == 0x7f || c == '"' || c == '\'' || c == '<' || c == '>' || c == '\\' {
			return false
		}
	}
	// Extract authority before first '/', '?', or '#'.
	authEnd := len(rest)
	for i := 0; i < len(rest); i++ {
		if rest[i] == '/' || rest[i] == '?' || rest[i] == '#' {
			authEnd = i
			break
		}
	}
	authority := rest[:authEnd]
	if authority == "" || strings.Contains(authority, "@") {
		return false
	}

	host := authority
	if colon := strings.IndexByte(authority, ':'); colon >= 0 {
		host = authority[:colon]
		portStr := authority[colon+1:]
		if len(portStr) == 0 || len(portStr) > 5 {
			return false
		}
		port := 0
		for i := 0; i < len(portStr); i++ {
			c := portStr[i]
			if c < '0' || c > '9' {
				return false
			}
			port = port*10 + int(c-'0')
		}
		if port < 1 || port > 65535 {
			return false
		}
	}

	// Host validation aligned with WHATWG URL §3.5:
	// - Must have at least 2 dot-separated non-empty labels (total <= 253 bytes).
	// - If the final label is numeric (all digits or 0x hex), browsers invoke IPv4 parsing:
	//   accept ONLY canonical 4-octet decimal IPv4 (0..255, no leading zeros, not 0.0.0.0).
	// - Otherwise require a standard DNS hostname whose final TLD label starts with [A-Za-z]
	//   and has length >= 2 (supports standard TLDs and punycode xn--...).
	if len(host) < 3 || len(host) > 253 || !strings.Contains(host, ".") {
		return false
	}
	labels := strings.Split(host, ".")
	for _, lbl := range labels {
		if len(lbl) == 0 || len(lbl) > 63 {
			return false
		}
		if lbl[0] == '-' || lbl[len(lbl)-1] == '-' {
			return false
		}
		for i := 0; i < len(lbl); i++ {
			c := lbl[i]
			ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-'
			if !ok {
				return false
			}
		}
	}

	lastLabel := labels[len(labels)-1]
	if isWHATWGNumericLabel(lastLabel) {
		return isCanonicalIPv4Labels(labels)
	}
	if len(lastLabel) < 2 {
		return false
	}
	first := lastLabel[0]
	if !((first >= 'a' && first <= 'z') || (first >= 'A' && first <= 'Z')) {
		return false
	}
	return true
}

func isWHATWGNumericLabel(lbl string) bool {
	if len(lbl) == 0 {
		return false
	}
	allDigits := true
	for i := 0; i < len(lbl); i++ {
		if lbl[i] < '0' || lbl[i] > '9' {
			allDigits = false
			break
		}
	}
	if allDigits {
		return true
	}
	if len(lbl) >= 2 && lbl[0] == '0' && (lbl[1] == 'x' || lbl[1] == 'X') {
		for i := 2; i < len(lbl); i++ {
			c := lbl[i]
			isHex := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
			if !isHex {
				return false
			}
		}
		return true
	}
	return false
}

func isCanonicalIPv4Labels(labels []string) bool {
	if len(labels) != 4 {
		return false
	}
	allZero := true
	for _, lbl := range labels {
		if len(lbl) == 0 || len(lbl) > 3 {
			return false
		}
		if len(lbl) > 1 && lbl[0] == '0' {
			return false // reject octal / leading-zero ambiguity
		}
		val := 0
		for i := 0; i < len(lbl); i++ {
			c := lbl[i]
			if c < '0' || c > '9' {
				return false
			}
			val = val*10 + int(c-'0')
		}
		if val > 255 {
			return false
		}
		if val != 0 {
			allZero = false
		}
	}
	return !allZero
}

// IsValidRFC3339UTC strictly validates canonical UTC timestamps: YYYY-MM-DDTHH:MM:SSZ.
func IsValidRFC3339UTC(s string) bool {
	if len(s) != 20 {
		return false
	}
	if s[4] != '-' || s[7] != '-' || s[10] != 'T' || s[13] != ':' || s[16] != ':' || s[19] != 'Z' {
		return false
	}
	year, ok1 := parseDigits(s[0:4])
	month, ok2 := parseDigits(s[5:7])
	day, ok3 := parseDigits(s[8:10])
	hour, ok4 := parseDigits(s[11:13])
	minute, ok5 := parseDigits(s[14:16])
	sec, ok6 := parseDigits(s[17:19])
	if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 || !ok6 {
		return false
	}
	if year < 2000 || year > 2999 || month < 1 || month > 12 || hour > 23 || minute > 59 || sec > 59 {
		return false
	}
	maxDay := daysInMonth(year, month)
	return day >= 1 && day <= maxDay
}

func parseDigits(s string) (int, bool) {
	v := 0
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		v = v*10 + int(c-'0')
	}
	return v, true
}

func daysInMonth(year, month int) int {
	switch month {
	case 1, 3, 5, 7, 8, 10, 12:
		return 31
	case 4, 6, 9, 11:
		return 30
	case 2:
		if (year%4 == 0 && year%100 != 0) || year%400 == 0 {
			return 29
		}
		return 28
	default:
		return 0
	}
}

// absUint64 safely computes |x| as uint64 without overflowing on math.MinInt64.
func absUint64(x int64) (uint64, bool) {
	if x < 0 {
		return uint64(-(x+1)) + 1, true
	}
	return uint64(x), false
}

// FormatUSD formats an integer USD amount with thousands separators (e.g. 293748014 -> "$293,748,014").
// Safe across the entire int64 range including math.MinInt64.
func FormatUSD(amount int64) string {
	mag, neg := absUint64(amount)
	digits := strconv.FormatUint(mag, 10)
	var b strings.Builder
	if neg {
		b.WriteString("-$")
	} else {
		b.WriteByte('$')
	}
	n := len(digits)
	rem := n % 3
	if rem > 0 {
		b.WriteString(digits[:rem])
		if n > rem {
			b.WriteByte(',')
		}
	}
	for i := rem; i < n; i += 3 {
		b.WriteString(digits[i : i+3])
		if i+3 < n {
			b.WriteByte(',')
		}
	}
	return b.String()
}

// FormatSignedUSD formats a signed USD delta (e.g. +16319334 -> "+$16,319,334").
func FormatSignedUSD(delta int64) string {
	if delta > 0 {
		return "+" + FormatUSD(delta)
	}
	return FormatUSD(delta)
}

// FormatBpsPct formats integer basis points as a two-decimal percentage (e.g. 8500 -> "85.00%").
// Safe across the entire int64 range including math.MinInt64.
func FormatBpsPct(bps int64) string {
	mag, neg := absUint64(bps)
	whole := mag / 100
	frac := mag % 100
	var b strings.Builder
	if neg {
		b.WriteByte('-')
	}
	b.WriteString(strconv.FormatUint(whole, 10))
	b.WriteByte('.')
	if frac < 10 {
		b.WriteByte('0')
	}
	b.WriteString(strconv.FormatUint(frac, 10))
	b.WriteByte('%')
	return b.String()
}

// FormatSignedBpsPct formats a signed basis-point delta (e.g. +500 -> "+5.00%").
func FormatSignedBpsPct(delta int64) string {
	if delta > 0 {
		return "+" + FormatBpsPct(delta)
	}
	return FormatBpsPct(delta)
}

// EscapeJSON escapes a valid UTF-8 string per RFC 8259 so JSON responses cannot be broken.
func EscapeJSON(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				const hexDigits = "0123456789abcdef"
				b.WriteString(`\u00`)
				b.WriteByte(hexDigits[c>>4])
				b.WriteByte(hexDigits[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}
