package blog

import (
	"strconv"
	"strings"
)

// JSONString encodes value as a JSON string literal. Every byte below 0x20
// and the two structural escapes are handled so user text can never break out
// of the literal. Non-ASCII runes pass through as UTF-8, which JSON allows.
func JSONString(value string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range value {
		switch r {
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
			if r < 0x20 {
				hex := strconv.FormatInt(int64(r), 16)
				b.WriteString(`\u00`)
				for len(hex) < 2 {
					hex = "0" + hex
				}
				b.WriteString(hex)
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}
