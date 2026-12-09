package tavernwall

import (
	"strconv"
	"strings"
)

// Small formatting helpers for the compact JSON read API and for event attrs.
// Everything user-controlled is escaped before it reaches a JSON string or a
// markdown page.

func itoa(i int) string      { return strconv.Itoa(i) }
func i64toa(i int64) string  { return strconv.FormatInt(i, 10) }
func u32toa(u uint32) string { return strconv.FormatUint(uint64(u), 10) }

func boolStr(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

// jsonString returns s as a quoted, escaped JSON string literal. It escapes the
// JSON control characters and also '<', '>' and '&' so the value is safe to
// embed in HTML/markdown contexts too.
func jsonString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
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
		case '<':
			b.WriteString("\\u003c")
		case '>':
			b.WriteString("\\u003e")
		case '&':
			b.WriteString("\\u0026")
		default:
			if c < 0x20 {
				const hexd = "0123456789abcdef"
				b.WriteString("\\u00")
				b.WriteByte(hexd[c>>4])
				b.WriteByte(hexd[c&0xf])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}
