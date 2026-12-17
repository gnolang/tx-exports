package gage

import (
	"strconv"
	"strings"
)

// A very small JSON writer. Getters return JSON strings so that a web page
// can read everything it needs with plain vm/qeval queries.

func jstr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for k := 0; k < len(s); k++ {
		c := s[k]
		switch {
		case c == '"':
			b.WriteString(`\"`)
		case c == '\\':
			b.WriteString(`\\`)
		case c == '\n':
			b.WriteString(`\n`)
		case c == '\r':
			b.WriteString(`\r`)
		case c == '\t':
			b.WriteString(`\t`)
		case c < 0x20:
			const hex = "0123456789abcdef"
			b.WriteString(`\u00`)
			b.WriteByte(hex[c>>4])
			b.WriteByte(hex[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

// jobj builds an object from alternating key, raw-JSON-value arguments.
func jobj(kv ...string) string {
	var b strings.Builder
	b.WriteByte('{')
	for k := 0; k+1 < len(kv); k += 2 {
		if k > 0 {
			b.WriteByte(',')
		}
		b.WriteString(jstr(kv[k]))
		b.WriteByte(':')
		b.WriteString(kv[k+1])
	}
	b.WriteByte('}')
	return b.String()
}

func jarr(items []string) string {
	return "[" + strings.Join(items, ",") + "]"
}

func jbool(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func jint(n int64) string   { return strconv.FormatInt(n, 10) }
func juint(n uint64) string { return strconv.FormatUint(n, 10) }
