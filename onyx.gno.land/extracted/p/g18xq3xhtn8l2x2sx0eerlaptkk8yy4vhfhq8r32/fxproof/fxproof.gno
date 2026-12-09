// Package fxproof holds the pure, stateless helpers used by the FIXTRACE
// realm: identifier and digest validation, diagnostic-code validation,
// bounded text cleaning, JSON string encoding and Markdown escaping.
//
// Nothing here stores state or touches the chain, so it can be unit tested
// in isolation and reused by any realm that wants to verify FIXTRACE data.
package fxproof

import (
	"strings"
	"unicode/utf8"
)

// IDAlphabet is Crockford base32 (no I, L, O, U). It must match
// packages/shared/src/constants.ts.
const IDAlphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

func isIDChar(c byte) bool {
	return strings.IndexByte(IDAlphabet, c) >= 0
}

func hasPrefixedID(s, prefix string, n int) bool {
	if len(s) != len(prefix)+n || !strings.HasPrefix(s, prefix) {
		return false
	}
	for i := len(prefix); i < len(s); i++ {
		if !isIDChar(s[i]) {
			return false
		}
	}
	return true
}

// IsAssetID reports whether s is "FX-" followed by 10 Crockford characters.
func IsAssetID(s string) bool { return hasPrefixedID(s, "FX-", 10) }

// IsEventID reports whether s is "EV-" followed by 12 Crockford characters.
// Client-chosen event IDs let a wallet-submitted write be confirmed by
// reading it back, instead of trusting a returned transaction hash.
func IsEventID(s string) bool { return hasPrefixedID(s, "EV-", 12) }

// IsDigest reports whether s is a lowercase hex SHA-256 digest.
func IsDigest(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

func isDigit(c byte) bool { return c >= '0' && c <= '9' }

func isUpperHex(c byte) bool { return isDigit(c) || (c >= 'A' && c <= 'F') }

// IsOBDCode reports whether s is a generic SAE J2012 style code such as
// P0420: one of P/C/B/U, a digit 0-3, then three uppercase hex characters.
func IsOBDCode(s string) bool {
	if len(s) != 5 || strings.IndexByte("PCBU", s[0]) < 0 {
		return false
	}
	if s[1] < '0' || s[1] > '3' {
		return false
	}
	return isUpperHex(s[2]) && isUpperHex(s[3]) && isUpperHex(s[4])
}

// IsJ1939Code reports whether s looks like SPN<1-6 digits>-FMI<0-31>.
func IsJ1939Code(s string) bool {
	if !strings.HasPrefix(s, "SPN") {
		return false
	}
	rest := s[3:]
	dash := strings.Index(rest, "-FMI")
	if dash < 1 || dash > 6 {
		return false
	}
	for i := 0; i < dash; i++ {
		if !isDigit(rest[i]) {
			return false
		}
	}
	fmi := rest[dash+4:]
	if len(fmi) == 0 || len(fmi) > 2 {
		return false
	}
	n := 0
	for i := 0; i < len(fmi); i++ {
		if !isDigit(fmi[i]) {
			return false
		}
		n = n*10 + int(fmi[i]-'0')
	}
	if len(fmi) == 2 && fmi[0] == '0' {
		return false
	}
	return n <= 31
}

// IsDiagnosticCode accepts OBD-II or J1939 code syntax only. Syntax validity
// says nothing about meaning; interpretation happens off-chain.
func IsDiagnosticCode(s string) bool { return IsOBDCode(s) || IsJ1939Code(s) }

// ParseCodes splits a comma-separated list, uppercases and trims entries,
// drops duplicates and validates each one. An empty input is a valid empty
// list (a scan that found no stored codes).
func ParseCodes(csv string, max int) ([]string, string) {
	out := []string{}
	csv = strings.TrimSpace(csv)
	if csv == "" {
		return out, ""
	}
	if len(csv) > max*16 {
		return nil, "too many diagnostic codes"
	}
	seen := map[string]bool{}
	for _, part := range strings.Split(csv, ",") {
		c := strings.ToUpper(strings.TrimSpace(part))
		if c == "" {
			continue
		}
		if !IsDiagnosticCode(c) {
			return nil, "invalid diagnostic code: " + Truncate(c, 16)
		}
		if seen[c] {
			continue
		}
		seen[c] = true
		out = append(out, c)
		if len(out) > max {
			return nil, "too many diagnostic codes"
		}
	}
	return out, ""
}

// CleanText trims s and checks that it is valid UTF-8, has no control
// characters and is at most max runes long. It returns an error message
// rather than panicking so callers decide how to fail.
func CleanText(s string, max int, required bool) (string, string) {
	s = strings.TrimSpace(s)
	if !utf8.ValidString(s) {
		return "", "text is not valid UTF-8"
	}
	if required && s == "" {
		return "", "text is required"
	}
	n := 0
	for _, r := range s {
		if r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0) || r == 0x2028 || r == 0x2029 {
			return "", "text contains control characters"
		}
		n++
		if n > max {
			return "", "text is too long"
		}
	}
	return s, ""
}

// Truncate shortens s to at most n bytes on a rune boundary.
func Truncate(s string, n int) string {
	if len(s) <= n {
		return s
	}
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n]
}

const hexDigits = "0123456789abcdef"

// JSONString returns s as a JSON string literal. Non-ASCII runes are kept
// as UTF-8; control characters and U+2028/U+2029 are escaped.
func JSONString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString("\\\"")
		case r == '\\':
			b.WriteString("\\\\")
		case r == '\n':
			b.WriteString("\\n")
		case r == '\r':
			b.WriteString("\\r")
		case r == '\t':
			b.WriteString("\\t")
		case r < 0x20 || r == 0x7f || r == 0x2028 || r == 0x2029 || r == utf8.RuneError:
			b.WriteString("\\u")
			b.WriteByte(hexDigits[(r>>12)&0xf])
			b.WriteByte(hexDigits[(r>>8)&0xf])
			b.WriteByte(hexDigits[(r>>4)&0xf])
			b.WriteByte(hexDigits[r&0xf])
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

// JSONStrings encodes a string slice as a JSON array.
func JSONStrings(items []string) string {
	var b strings.Builder
	b.WriteByte('[')
	for i, s := range items {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(JSONString(s))
	}
	b.WriteByte(']')
	return b.String()
}

// EscapeMarkdown makes user-supplied text inert inside gnoweb Markdown:
// HTML-significant characters become entities and Markdown punctuation is
// backslash-escaped, so stored text cannot inject links, images or HTML.
func EscapeMarkdown(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '&':
			b.WriteString("&amp;")
		case '"':
			b.WriteString("&quot;")
		case '\'':
			b.WriteString("&#39;")
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '+', '-', '.', '!', '|', '~', '$', ':':
			b.WriteByte('\\')
			b.WriteRune(r)
		case '\n', '\r', '\t':
			b.WriteByte(' ')
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// PadInt left-pads a non-negative integer with zeros so that string order
// matches numeric order in AVL tree keys.
func PadInt(n int, width int) string {
	s := itoa(n)
	for len(s) < width {
		s = "0" + s
	}
	return s
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var buf [20]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}
