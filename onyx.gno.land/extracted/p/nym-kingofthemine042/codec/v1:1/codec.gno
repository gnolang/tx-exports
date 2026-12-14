// Package codec holds the small encoders and decoders the King of the Mine
// realms share: numbers a realm writes in
// decimal and reads back without strconv, keys of fixed width that sort like
// the numbers they hold, the ids of items and titles, and a JSON writer.
//
// On chain, a loop over the characters of a string costs ~4,400 gas a
// character: Atou trusts what a realm wrote and checks nothing, and
// the realms keep their values in fixed widths, so that reading one needs no
// search for a separator. ParseInt checks what comes from outside a realm.
package codec

import (
	"strconv"
	"strings"
)

// IDKeyWidth is the width of IDKey, and the most Pad writes: the 20 digits
// of the largest uint64.
const IDKeyWidth = 20

const zeros = "00000000000000000000" // IDKeyWidth zeros

// IDKey writes id in IDKeyWidth digits, so that the keys sort like the ids.
func IDKey(id uint64) string {
	digits := strconv.FormatUint(id, 10)
	return zeros[:IDKeyWidth-len(digits)] + digits
}

// Pad writes value, 0 or more, in width digits, at most IDKeyWidth. It
// panics when value is negative or does not fit: a realm stores only what
// it can read back.
func Pad(value int64, width int) string {
	if value < 0 {
		panic("codec: a negative number where none can be")
	}
	digits := strconv.FormatInt(value, 10)
	if len(digits) > width || width > IDKeyWidth {
		panic("codec: a number too large to store")
	}
	return zeros[:width-len(digits)] + digits
}

// Atou reads a number of digits only, as a realm wrote it (IDKey, Pad,
// strconv.FormatUint). It checks nothing, and costs less than
// strconv.ParseUint.
//
// The loops of this package range over their strings: ~1,600 gas a
// character, against ~4,600 for a loop on an index (measured with gno test).
func Atou(digits string) uint64 {
	var value uint64
	for _, char := range digits {
		value = value*10 + uint64(char-'0')
	}
	return value
}

// maxDigits bounds ParseInt: 18 digits always fit in an int64.
const maxDigits = 18

// ParseInt reads a number given to a realm: an optional "-", then 1 to 18
// digits. It reports false for anything else.
func ParseInt(text string) (int64, bool) {
	digits := text
	if len(text) > 0 && text[0] == '-' {
		digits = text[1:]
	}
	if len(digits) == 0 || len(digits) > maxDigits {
		return 0, false
	}
	var value int64
	for _, char := range digits {
		if char < '0' || char > '9' {
			return 0, false
		}
		value = value*10 + int64(char-'0')
	}
	if len(digits) < len(text) {
		value = -value
	}
	return value, true
}

// MaxIDLen bounds the length of an id.
const MaxIDLen = 32

// IsID reports whether text is an id, as the shop's items and packs and the
// story's titles have: 1 to MaxIDLen lowercase letters, digits and hyphens.
func IsID(text string) bool {
	if len(text) == 0 || len(text) > MaxIDLen {
		return false
	}
	for _, char := range text {
		if !(char >= 'a' && char <= 'z' || char >= '0' && char <= '9' || char == '-') {
			return false
		}
	}
	return true
}

// A JSON writer: exact integers, and strings escaped per RFC 8259. The
// builder of p/onbloc/json/v0 writes numbers as float64, which loses the
// precision of large integers. Each function returns a JSON value, ready to
// go in Field, Obj or Arr.

// Str writes text as a JSON string: a quote, a backslash or a control
// character in text is escaped, so that no text can end the string early.
// The rest is copied byte for byte.
func Str(text string) string {
	const hexDigits = "0123456789abcdef"
	var out strings.Builder
	out.WriteByte('"')
	from := 0 // the first byte not written yet
	for i, char := range text {
		if char != '"' && char != '\\' && char >= 0x20 {
			continue
		}
		out.WriteString(text[from:i])
		if char < 0x20 {
			out.WriteString("\\u00")
			out.WriteByte(hexDigits[char>>4])
			out.WriteByte(hexDigits[char&0xf])
		} else {
			out.WriteByte('\\')
			out.WriteByte(byte(char))
		}
		from = i + 1
	}
	out.WriteString(text[from:])
	out.WriteByte('"')
	return out.String()
}

// Field writes a member of an object: key, then raw, a JSON value.
func Field(key, raw string) string { return Str(key) + ":" + raw }

// Obj writes an object of members written by Field.
func Obj(fields ...string) string { return "{" + strings.Join(fields, ",") + "}" }

// Arr writes an array of JSON values.
func Arr(items []string) string { return "[" + strings.Join(items, ",") + "]" }

// Int writes value as a JSON number.
func Int(value int64) string { return strconv.FormatInt(value, 10) }

// Uint writes value as a JSON number.
func Uint(value uint64) string { return strconv.FormatUint(value, 10) }

// Bool writes value as true or false.
func Bool(value bool) string {
	if value {
		return "true"
	}
	return "false"
}
