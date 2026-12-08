package hints

import (
	"strconv"
	"unicode"
	"unicode/utf8"
)

// formatVersion is the "version" field of the JSON. Raise it on any change
// that a client reading version 1 would misread.
const formatVersion = 1

const hexDigits = "0123456789abcdef"

// encoder is the only code in this package that writes JSON. Every string,
// keys included, passes through str, and every bracket and comma through
// open, next and close, so the output is valid JSON whatever text a realm
// supplies (threat model C28).
type encoder struct {
	buf []byte
	// first has one entry per open object or array: true until its first
	// member is written.
	first []bool
}

func (e *encoder) open(bracket byte) {
	e.buf = append(e.buf, bracket)
	e.first = append(e.first, true)
}

func (e *encoder) close(bracket byte) {
	e.buf = append(e.buf, bracket)
	e.first = e.first[:len(e.first)-1]
}

// next starts a member of the innermost object or array.
func (e *encoder) next() {
	n := len(e.first) - 1
	if e.first[n] {
		e.first[n] = false
		return
	}
	e.buf = append(e.buf, ',')
}

func (e *encoder) key(k string) {
	e.next()
	e.str(k)
	e.buf = append(e.buf, ':')
}

func (e *encoder) num(n int) {
	e.buf = append(e.buf, strconv.Itoa(n)...)
}

// optional writes a string member only when it is set, which is how version
// 1 leaves out empty optional fields.
func (e *encoder) optional(k, v string) {
	if v != "" {
		e.key(k)
		e.str(v)
	}
}

// str writes s as a JSON string (RFC 8259). Beyond the escapes JSON requires,
// it escapes every control character (category Cc, so DEL and C1 too) and
// U+2028 and U+2029, which end a line in JavaScript source. Each byte that is
// not part of valid UTF-8 becomes U+FFFD, because JSON text must be UTF-8.
//
// Bytes that need no escape are copied in runs rather than one by one: every
// step costs gas, and New runs this inside a realm's deploy.
func (e *encoder) str(s string) {
	e.buf = append(e.buf, '"')
	start := 0
	for i := 0; i < len(s); {
		c := s[i]
		if c >= 0x20 && c < 0x7f && c != '"' && c != '\\' {
			i++
			continue
		}
		if c < utf8.RuneSelf {
			e.buf = append(e.buf, s[start:i]...)
			switch c {
			case '"', '\\':
				e.buf = append(e.buf, '\\', c)
			case '\n':
				e.buf = append(e.buf, '\\', 'n')
			case '\r':
				e.buf = append(e.buf, '\\', 'r')
			case '\t':
				e.buf = append(e.buf, '\\', 't')
			default:
				e.escape(rune(c))
			}
			i++
			start = i
			continue
		}
		r, size := utf8.DecodeRuneInString(s[i:])
		if (r != utf8.RuneError || size > 1) && !unicode.IsControl(r) && r != 0x2028 && r != 0x2029 {
			i += size
			continue
		}
		// An invalid byte decodes to utf8.RuneError, U+FFFD itself.
		e.buf = append(e.buf, s[start:i]...)
		e.escape(r)
		i += size
		start = i
	}
	e.buf = append(e.buf, s[start:]...)
	e.buf = append(e.buf, '"')
}

// escape writes r as a six-character escape. Only runes below U+10000 reach it.
func (e *encoder) escape(r rune) {
	e.buf = append(e.buf, '\\', 'u',
		hexDigits[r>>12&0xf], hexDigits[r>>8&0xf], hexDigits[r>>4&0xf], hexDigits[r&0xf])
}

func encodeDoc(funcs []Func) string {
	e := &encoder{}
	e.open('{')
	e.key("version")
	e.num(formatVersion)
	e.key("funcs")
	e.open('[')
	for _, f := range funcs {
		e.next()
		encodeFunc(e, f)
	}
	e.close(']')
	e.close('}')
	return string(e.buf)
}

func encodeFunc(e *encoder, f Func) {
	e.open('{')
	e.key("name")
	e.str(f.Name)
	e.optional("label", f.Label)
	e.optional("description", f.Description)
	if f.Send != nil {
		e.key("send")
		encodeUnit(e, *f.Send)
	}
	if len(f.Params) > 0 {
		e.key("params")
		e.open('[')
		for _, p := range f.Params {
			e.next()
			encodeParam(e, p)
		}
		e.close(']')
	}
	e.close('}')
}

func encodeParam(e *encoder, p Param) {
	e.open('{')
	e.key("name")
	e.str(p.Name)
	e.optional("label", p.Label)
	e.optional("description", p.Description)
	e.optional("example", p.Example)
	if p.Unit != nil {
		e.key("unit")
		encodeUnit(e, *p.Unit)
	}
	if len(p.Choices) > 0 {
		e.key("choices")
		e.open('[')
		for _, c := range p.Choices {
			e.next()
			e.open('{')
			e.key("value")
			e.str(c.Value)
			e.optional("label", c.Label)
			e.close('}')
		}
		e.close(']')
	}
	e.optional("min", p.Min)
	e.optional("max", p.Max)
	if p.MaxLen > 0 {
		e.key("maxLen")
		e.num(p.MaxLen)
	}
	e.close('}')
}

// encodeUnit always writes decimals, because 0 is a real value: the shown and
// sent units are the same.
func encodeUnit(e *encoder, u Unit) {
	e.open('{')
	e.key("display")
	e.str(u.Display)
	e.key("base")
	e.str(u.Base)
	e.key("decimals")
	e.num(u.Decimals)
	e.close('}')
}
