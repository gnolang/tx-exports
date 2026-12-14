package rule

import (
	"strings"
	"unicode/utf8"
)

// EscapeMarkdown makes untrusted one-line text safe to show inside a
// gnoweb markdown page: it backslash-escapes every markdown control
// character, turns newlines into spaces and drops other control bytes.
// Invalid UTF-8 bytes become U+FFFD.
func EscapeMarkdown(s string) string {
	var b strings.Builder
	for len(s) > 0 {
		r, size := utf8.DecodeRuneInString(s)
		s = s[size:]
		if r == utf8.RuneError && size <= 1 {
			b.WriteString("\uFFFD")
			continue
		}
		switch {
		case r == '\n' || r == '\r' || r == '\t':
			b.WriteByte(' ')
		case r < 0x20 || r == 0x7f:
			// drop other control characters
		case strings.ContainsRune("\\`*_{}[]()<>#+-.!|~&\"'=:", r):
			b.WriteByte('\\')
			b.WriteRune(r)
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// Fence wraps untrusted text in a markdown code block whose fence is
// longer than any run of backticks inside it, so the text can never
// close the block early.
func Fence(s string) string {
	longest, run := 0, 0
	for i := 0; i < len(s); i++ {
		if s[i] == '`' {
			run++
			if run > longest {
				longest = run
			}
		} else {
			run = 0
		}
	}
	n := longest + 1
	if n < 3 {
		n = 3
	}
	fence := strings.Repeat("`", n)
	return fence + "text\n" + Printable(s) + "\n" + fence
}

// Printable replaces control bytes (other than newline and tab) and
// invalid UTF-8 with U+FFFD so they can't hide inside a page.
func Printable(s string) string {
	var b strings.Builder
	for len(s) > 0 {
		r, size := utf8.DecodeRuneInString(s)
		s = s[size:]
		if (r == utf8.RuneError && size <= 1) || ((r < 0x20 && r != '\n' && r != '\t') || r == 0x7f) {
			b.WriteRune(0xFFFD)
			continue
		}
		b.WriteRune(r)
	}
	return b.String()
}

// IsPlain reports whether s is valid UTF-8 with no control characters.
func IsPlain(s string) bool {
	if !utf8.ValidString(s) {
		return false
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return false
		}
	}
	return true
}

const hexDigits = "0123456789abcdef"

// HexView returns the bytes of s as lowercase hex, so inputs with
// unprintable bytes can still be read exactly.
func HexView(s string) string {
	out := make([]byte, 0, len(s)*2)
	for i := 0; i < len(s); i++ {
		out = append(out, hexDigits[s[i]>>4], hexDigits[s[i]&0x0f])
	}
	return string(out)
}

// JSONString returns s as a quoted JSON string. Quotes, backslashes and
// control characters are escaped; invalid UTF-8 bytes become \ufffd.
func JSONString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for len(s) > 0 {
		r, size := utf8.DecodeRuneInString(s)
		s = s[size:]
		if r == utf8.RuneError && size <= 1 {
			b.WriteString("\\ufffd")
			continue
		}
		switch r {
		case '"':
			b.WriteString("\\\"")
		case '\\':
			b.WriteString("\\\\")
		case '\n':
			b.WriteString("\\n")
		case '\r':
			b.WriteString("\\r")
		case '\t':
			b.WriteString("\\t")
		default:
			if r < 0x20 || r == 0x7f || r == 0x2028 || r == 0x2029 {
				b.WriteString("\\u")
				b.WriteByte(hexDigits[(r>>12)&0xf])
				b.WriteByte(hexDigits[(r>>8)&0xf])
				b.WriteByte(hexDigits[(r>>4)&0xf])
				b.WriteByte(hexDigits[r&0xf])
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}
