// Does not cover the package's own code: it is the strict JSON reader the other tests check output with, and its self-test.

package hints

import (
	"strconv"
	"testing"
	"unicode/utf8"
)

// jsonObject keeps keys in the order they appeared, so tests can check order.
type jsonObject struct {
	keys []string
	vals map[string]any
}

func (o *jsonObject) set(k string, v any) {
	o.keys = append(o.keys, k)
	o.vals[k] = v
}

// jsonNumber keeps a number as its text, so no float rounding hides a mistake.
type jsonNumber string

type jsonError string

type jsonDecoder struct {
	s string
	i int
}

// decodeJSON parses s as one JSON text under RFC 8259, strictly: valid UTF-8
// only, no raw control characters in strings, no lone surrogate escapes, no
// duplicate keys, no trailing commas or data. It returns a non-empty error
// text when s is not valid JSON.
func decodeJSON(s string) (v any, err string) {
	if !utf8.ValidString(s) {
		return nil, "not valid UTF-8"
	}
	defer func() {
		if r := recover(); r != nil {
			e, ok := r.(jsonError)
			if !ok {
				panic(r)
			}
			v, err = nil, string(e)
		}
	}()
	d := &jsonDecoder{s: s}
	d.space()
	v = d.value()
	d.space()
	if d.i != len(d.s) {
		d.fail("trailing data")
	}
	return v, ""
}

func (d *jsonDecoder) fail(msg string) {
	panic(jsonError("byte " + strconv.Itoa(d.i) + ": " + msg))
}

func (d *jsonDecoder) space() {
	for d.i < len(d.s) && (d.s[d.i] == ' ' || d.s[d.i] == '\t' || d.s[d.i] == '\n' || d.s[d.i] == '\r') {
		d.i++
	}
}

func (d *jsonDecoder) peek() byte {
	if d.i >= len(d.s) {
		d.fail("unexpected end")
	}
	return d.s[d.i]
}

func (d *jsonDecoder) expect(c byte) {
	if d.peek() != c {
		d.fail("expected " + strconv.QuoteRune(rune(c)))
	}
	d.i++
}

func (d *jsonDecoder) word(w string) {
	if len(d.s)-d.i < len(w) || d.s[d.i:d.i+len(w)] != w {
		d.fail("bad literal")
	}
	d.i += len(w)
}

func (d *jsonDecoder) value() any {
	c := d.peek()
	switch {
	case c == '{':
		return d.object()
	case c == '[':
		return d.array()
	case c == '"':
		return d.str()
	case c == 't':
		d.word("true")
		return true
	case c == 'f':
		d.word("false")
		return false
	case c == 'n':
		d.word("null")
		return nil
	case c == '-' || (c >= '0' && c <= '9'):
		return d.number()
	}
	d.fail("unexpected character")
	return nil
}

func (d *jsonDecoder) object() *jsonObject {
	d.expect('{')
	o := &jsonObject{vals: map[string]any{}}
	d.space()
	if d.peek() == '}' {
		d.i++
		return o
	}
	for {
		d.space()
		if d.peek() != '"' {
			d.fail("expected a key")
		}
		k := d.str()
		if _, dup := o.vals[k]; dup {
			d.fail("duplicate key " + strconv.Quote(k))
		}
		d.space()
		d.expect(':')
		d.space()
		o.set(k, d.value())
		d.space()
		if d.peek() == ',' {
			d.i++
			continue
		}
		d.expect('}')
		return o
	}
}

func (d *jsonDecoder) array() []any {
	d.expect('[')
	list := []any{}
	d.space()
	if d.peek() == ']' {
		d.i++
		return list
	}
	for {
		d.space()
		list = append(list, d.value())
		d.space()
		if d.peek() == ',' {
			d.i++
			continue
		}
		d.expect(']')
		return list
	}
}

func (d *jsonDecoder) str() string {
	d.expect('"')
	var b []byte
	for {
		c := d.peek()
		switch {
		case c == '"':
			d.i++
			return string(b)
		case c < 0x20:
			d.fail("raw control character in a string")
		case c == '\\':
			d.i++
			b = d.escape(b)
		default:
			b = append(b, c)
			d.i++
		}
	}
}

func (d *jsonDecoder) escape(b []byte) []byte {
	c := d.peek()
	d.i++
	switch c {
	case '"', '\\', '/':
		return append(b, c)
	case 'b':
		return append(b, '\b')
	case 'f':
		return append(b, '\f')
	case 'n':
		return append(b, '\n')
	case 'r':
		return append(b, '\r')
	case 't':
		return append(b, '\t')
	case 'u':
		r := d.hex4()
		switch {
		case r >= 0xd800 && r <= 0xdbff:
			if len(d.s)-d.i < 2 || d.s[d.i] != '\\' || d.s[d.i+1] != 'u' {
				d.fail("high surrogate without a low one")
			}
			d.i += 2
			low := d.hex4()
			if low < 0xdc00 || low > 0xdfff {
				d.fail("high surrogate without a low one")
			}
			r = 0x10000 + (r-0xd800)<<10 + (low - 0xdc00)
		case r >= 0xdc00 && r <= 0xdfff:
			d.fail("low surrogate without a high one")
		}
		return append(b, string(r)...)
	}
	d.fail("bad escape")
	return nil
}

func (d *jsonDecoder) hex4() rune {
	if len(d.s)-d.i < 4 {
		d.fail("short unicode escape")
	}
	var r rune
	for k := 0; k < 4; k++ {
		c := d.s[d.i+k]
		var v rune
		switch {
		case c >= '0' && c <= '9':
			v = rune(c - '0')
		case c >= 'a' && c <= 'f':
			v = rune(c-'a') + 10
		case c >= 'A' && c <= 'F':
			v = rune(c-'A') + 10
		default:
			d.fail("bad hex digit")
		}
		r = r<<4 | v
	}
	d.i += 4
	return r
}

func (d *jsonDecoder) number() jsonNumber {
	start := d.i
	if d.s[d.i] == '-' {
		d.i++
	}
	switch c := d.peek(); {
	case c == '0':
		d.i++
	case c >= '1' && c <= '9':
		d.digits()
	default:
		d.fail("bad number")
	}
	if d.i < len(d.s) && d.s[d.i] == '.' {
		d.i++
		d.digits()
	}
	if d.i < len(d.s) && (d.s[d.i] == 'e' || d.s[d.i] == 'E') {
		d.i++
		if d.i < len(d.s) && (d.s[d.i] == '+' || d.s[d.i] == '-') {
			d.i++
		}
		d.digits()
	}
	return jsonNumber(d.s[start:d.i])
}

// digits reads one or more decimal digits.
func (d *jsonDecoder) digits() {
	if c := d.peek(); c < '0' || c > '9' {
		d.fail("expected a digit")
	}
	for d.i < len(d.s) && d.s[d.i] >= '0' && d.s[d.i] <= '9' {
		d.i++
	}
}

// sameJSON compares two decoded values, key order included.
func sameJSON(a, b any) bool {
	switch x := a.(type) {
	case *jsonObject:
		y, ok := b.(*jsonObject)
		if !ok || len(x.keys) != len(y.keys) {
			return false
		}
		for i, k := range x.keys {
			if y.keys[i] != k || !sameJSON(x.vals[k], y.vals[k]) {
				return false
			}
		}
		return true
	case []any:
		y, ok := b.([]any)
		if !ok || len(x) != len(y) {
			return false
		}
		for i := range x {
			if !sameJSON(x[i], y[i]) {
				return false
			}
		}
		return true
	case string:
		y, ok := b.(string)
		return ok && x == y
	case jsonNumber:
		y, ok := b.(jsonNumber)
		return ok && x == y
	case bool:
		y, ok := b.(bool)
		return ok && x == y
	case nil:
		return b == nil
	}
	return false
}

// uesc spells a JSON unicode escape, built from parts so the test source
// itself never holds one.
func uesc(hex string) string {
	return "\\" + "u" + hex
}

func TestDecoderIsStrict(t *testing.T) {
	rejects := []string{
		"", " ", "{", "}", "[1,]", `{"a":1,}`, `{"a" 1}`, `{a:1}`, `'a'`, `"a`, "\"a\x01\"", "\"\xff\"",
		`"\x"`, `"\'"`, `"` + "\\" + `u12"`, `"` + "\\" + `u12g4"`,
		`"` + uesc("d800") + `"`, `"` + uesc("dc00") + `"`, `"` + uesc("d800") + uesc("0041") + `"`, `"` + uesc("d800") + `x"`,
		"01", "-", "1.", "1e", "1e+", "+1", ".5", "NaN", "tru", "nul", "[1 2]",
		`{"a":1,"a":2}`, `{"a":1} x`, "[] []",
	}
	for _, s := range rejects {
		if _, err := decodeJSON(s); err == "" {
			t.Errorf("decodeJSON accepted %q", s)
		}
	}

	accepts := []struct {
		in   string
		want any
	}{
		{"0", jsonNumber("0")},
		{"-0.5e+3", jsonNumber("-0.5e+3")},
		{" true ", true},
		{"null", nil},
		{" [ ] ", []any{}},
		{`"\"\\\/\b\f\n\r\t"`, "\"\\/\b\f\n\r\t"},
		{`"` + uesc("0041") + uesc("00e9") + `"`, "A\U000000e9"},
		{`"` + uesc("D83D") + uesc("de00") + `"`, "\U0001F600"},
		{"\"\U0001F600\"", "\U0001F600"},
		{`{"b":[1,false],"a":{}}`, &jsonObject{
			keys: []string{"b", "a"},
			vals: map[string]any{"b": []any{jsonNumber("1"), false}, "a": &jsonObject{vals: map[string]any{}}},
		}},
	}
	for _, c := range accepts {
		got, err := decodeJSON(c.in)
		if err != "" {
			t.Errorf("decodeJSON(%q): %s", c.in, err)
			continue
		}
		if !sameJSON(got, c.want) {
			t.Errorf("decodeJSON(%q) decoded to the wrong value", c.in)
		}
	}
	if sameJSON(&jsonObject{keys: []string{"a", "b"}, vals: map[string]any{"a": nil, "b": nil}},
		&jsonObject{keys: []string{"b", "a"}, vals: map[string]any{"a": nil, "b": nil}}) {
		t.Error("sameJSON ignored key order")
	}
}
