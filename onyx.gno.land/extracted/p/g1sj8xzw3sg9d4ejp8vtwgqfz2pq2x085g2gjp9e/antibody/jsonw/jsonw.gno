// Package jsonw writes JSON by hand for Antibody's read APIs. Gno has no
// encoding/json; these helpers emit strict RFC 8259 output (unlike
// strconv.Quote, whose \x and \U escapes are not valid JSON).
package jsonw

import (
	"strconv"
	"strings"
)

const hexdigits = "0123456789abcdef"

// String returns s as a JSON string literal. Control characters, quotes and
// backslashes are escaped; "<", ">" and "&" are escaped too so the output is
// safe to embed in HTML. Invalid UTF-8 bytes become U+FFFD.
func String(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString(`\"`)
		case r == '\\':
			b.WriteString(`\\`)
		case r == '\n':
			b.WriteString(`\n`)
		case r == '\r':
			b.WriteString(`\r`)
		case r == '\t':
			b.WriteString(`\t`)
		case r < 0x20 || r == '<' || r == '>' || r == '&' || r == 0x2028 || r == 0x2029:
			b.WriteString(`\u`)
			for shift := 12; shift >= 0; shift -= 4 {
				b.WriteByte(hexdigits[(r>>uint(shift))&0xf])
			}
		default:
			b.WriteRune(r) // range already maps invalid bytes to U+FFFD
		}
	}
	b.WriteByte('"')
	return b.String()
}

// Int returns n as a JSON number.
func Int(n int64) string { return strconv.FormatInt(n, 10) }

// Bool returns b as a JSON boolean.
func Bool(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

// Object builds {"k1":v1,...} from alternating keys and raw JSON values.
// Keys are escaped; values must already be valid JSON.
func Object(kv ...string) string {
	if len(kv)%2 != 0 {
		panic("jsonw.Object: odd number of arguments")
	}
	var b strings.Builder
	b.WriteByte('{')
	for i := 0; i < len(kv); i += 2 {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(String(kv[i]))
		b.WriteByte(':')
		b.WriteString(kv[i+1])
	}
	b.WriteByte('}')
	return b.String()
}

// Array builds [v1,...] from raw JSON values.
func Array(items []string) string {
	return "[" + strings.Join(items, ",") + "]"
}

// Envelope wraps data as {"height":h,"data":data}, the shape of every
// Antibody JSON getter (SRS 11.4, FR-R-36).
func Envelope(height int64, data string) string {
	return Object("height", Int(height), "data", data)
}
