// Package apijson builds versioned JSON responses for Gno realm Render routes.
package apijson

import (
	"errors"
	"strconv"
	"strings"
)

// Version is the API envelope version.
const Version = 1

// Value is a complete JSON value. Its zero value represents null.
type Value struct {
	text string
}

// Field is a named member of a JSON object.
type Field struct {
	Name  string
	Value Value
}

// Quote encodes a JSON string literal. Invalid UTF-8 is replaced by U+FFFD.
func Quote(value string) string {
	const hex = "0123456789abcdef"
	var out strings.Builder
	out.WriteByte('"')
	for _, r := range value {
		switch r {
		case '"':
			out.WriteString("\\\"")
		case '\\':
			out.WriteString("\\\\")
		case '\u2028':
			out.WriteString("\\u2028")
		case '\u2029':
			out.WriteString("\\u2029")
		default:
			if r < 0x20 {
				out.WriteString("\\u00")
				out.WriteByte(hex[r>>4])
				out.WriteByte(hex[r&15])
			} else {
				out.WriteRune(r)
			}
		}
	}
	out.WriteByte('"')
	return out.String()
}

// String returns a JSON string value.
func String(value string) Value {
	return Value{text: Quote(value)}
}

// Int64 returns a JSON number with the exact decimal digits of value.
func Int64(value int64) Value {
	return Value{text: strconv.FormatInt(value, 10)}
}

// Bool returns a JSON boolean.
func Bool(value bool) Value {
	return Value{text: strconv.FormatBool(value)}
}

// JSON returns the serialized value.
func (value Value) JSON() string {
	if value.text == "" {
		return "null"
	}
	return value.text
}

// Array builds a JSON array, including [] when supplied no values.
func Array(values ...Value) Value {
	var out strings.Builder
	out.WriteByte('[')
	for i, value := range values {
		if i != 0 {
			out.WriteByte(',')
		}
		out.WriteString(value.JSON())
	}
	out.WriteByte(']')
	return Value{text: out.String()}
}

// Object builds a JSON object in input order and rejects duplicate member names.
func Object(fields ...Field) (Value, error) {
	var out strings.Builder
	seen := make(map[string]bool, len(fields))
	out.WriteByte('{')
	for i, field := range fields {
		name := Quote(field.Name)
		if seen[name] {
			return Value{}, errors.New("duplicate JSON member name: " + name)
		}
		seen[name] = true
		if i != 0 {
			out.WriteByte(',')
		}
		out.WriteString(name)
		out.WriteByte(':')
		out.WriteString(field.Value.JSON())
	}
	out.WriteByte('}')
	return Value{text: out.String()}, nil
}

// Envelope wraps data in the v1 response. An empty next cursor encodes as null.
func Envelope(data Value, next string) string {
	cursor := "null"
	if next != "" {
		cursor = Quote(next)
	}
	return "{\"v\":" + strconv.Itoa(Version) +
		",\"data\":" + data.JSON() + ",\"next\":" + cursor + "}"
}
