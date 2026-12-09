package jwt

import "strconv"

// The tokenizer accepts strict RFC 8259 JSON with four extra limits, all
// rejecting (spec rule 4): duplicate keys in any object, nesting deeper than
// maxDepth, invalid UTF-8 or lone surrogates in strings, and any byte after
// the top-level object. Only the top-level object's scalar members are kept.

const maxDepth = 4

// Kinds of a top-level member value.
const (
	KindString = iota + 1
	KindInt    // an integer that fits int64
	KindNumber // any other number
	KindBool
	KindNull
	KindObject
	KindArray
)

// Value is a top-level member of a JWT header or payload.
type Value struct {
	Kind int
	Str  string // KindString
	Int  int64  // KindInt
	Bool bool   // KindBool
}

type parser struct {
	b []byte
	i int
}

// parseObject parses b as exactly one JSON object and returns its members.
func parseObject(b []byte) (map[string]Value, error) {
	p := &parser{b: b}
	p.ws()
	members, err := p.object(1, true)
	if err != nil {
		return nil, err
	}
	p.ws()
	if p.i != len(p.b) {
		return nil, ErrJSON
	}
	return members, nil
}

func (p *parser) ws() {
	for p.i < len(p.b) {
		switch p.b[p.i] {
		case ' ', '\t', '\n', '\r':
			p.i++
		default:
			return
		}
	}
}

func (p *parser) peek() byte {
	if p.i >= len(p.b) {
		return 0
	}
	return p.b[p.i]
}

// object parses {...}. When keep is set (top level only) it returns members.
func (p *parser) object(depth int, keep bool) (map[string]Value, error) {
	if depth > maxDepth {
		return nil, ErrJSONDepth
	}
	if p.peek() != '{' {
		return nil, ErrJSON
	}
	p.i++
	seen := map[string]bool{}
	var members map[string]Value
	if keep {
		members = map[string]Value{}
	}
	p.ws()
	if p.peek() == '}' {
		p.i++
		return members, nil
	}
	for {
		p.ws()
		key, err := p.str()
		if err != nil {
			return nil, err
		}
		if seen[key] {
			return nil, ErrDuplicateKey
		}
		seen[key] = true
		p.ws()
		if p.peek() != ':' {
			return nil, ErrJSON
		}
		p.i++
		p.ws()
		v, err := p.value(depth)
		if err != nil {
			return nil, err
		}
		if keep {
			members[key] = v
		}
		p.ws()
		switch p.peek() {
		case ',':
			p.i++
		case '}':
			p.i++
			return members, nil
		default:
			return nil, ErrJSON
		}
	}
}

func (p *parser) array(depth int) error {
	if depth > maxDepth {
		return ErrJSONDepth
	}
	p.i++ // '['
	p.ws()
	if p.peek() == ']' {
		p.i++
		return nil
	}
	for {
		p.ws()
		if _, err := p.value(depth); err != nil {
			return err
		}
		p.ws()
		switch p.peek() {
		case ',':
			p.i++
		case ']':
			p.i++
			return nil
		default:
			return ErrJSON
		}
	}
}

// value parses one value inside a container at depth.
func (p *parser) value(depth int) (Value, error) {
	switch c := p.peek(); {
	case c == '"':
		s, err := p.str()
		return Value{Kind: KindString, Str: s}, err
	case c == '{':
		_, err := p.object(depth+1, false)
		return Value{Kind: KindObject}, err
	case c == '[':
		return Value{Kind: KindArray}, p.array(depth + 1)
	case c == 't':
		return Value{Kind: KindBool, Bool: true}, p.lit("true")
	case c == 'f':
		return Value{Kind: KindBool}, p.lit("false")
	case c == 'n':
		return Value{Kind: KindNull}, p.lit("null")
	case c == '-' || (c >= '0' && c <= '9'):
		return p.number()
	}
	return Value{}, ErrJSON
}

func (p *parser) lit(word string) error {
	if p.i+len(word) > len(p.b) || string(p.b[p.i:p.i+len(word)]) != word {
		return ErrJSON
	}
	p.i += len(word)
	return nil
}

func isDigit(c byte) bool { return c >= '0' && c <= '9' }

func (p *parser) number() (Value, error) {
	start := p.i
	if p.peek() == '-' {
		p.i++
	}
	switch {
	case p.peek() == '0':
		p.i++
	case p.peek() >= '1' && p.peek() <= '9':
		for isDigit(p.peek()) {
			p.i++
		}
	default:
		return Value{}, ErrJSON
	}
	integer := true
	if p.peek() == '.' {
		integer = false
		p.i++
		if !isDigit(p.peek()) {
			return Value{}, ErrJSON
		}
		for isDigit(p.peek()) {
			p.i++
		}
	}
	if c := p.peek(); c == 'e' || c == 'E' {
		integer = false
		p.i++
		if c := p.peek(); c == '+' || c == '-' {
			p.i++
		}
		if !isDigit(p.peek()) {
			return Value{}, ErrJSON
		}
		for isDigit(p.peek()) {
			p.i++
		}
	}
	if integer {
		if n, err := strconv.ParseInt(string(p.b[start:p.i]), 10, 64); err == nil {
			return Value{Kind: KindInt, Int: n}, nil
		}
	}
	return Value{Kind: KindNumber}, nil
}

// str parses a JSON string and returns its decoded value as valid UTF-8.
func (p *parser) str() (string, error) {
	if p.peek() != '"' {
		return "", ErrJSON
	}
	p.i++
	// Fast path: plain printable ASCII up to the closing quote, no escapes.
	start := p.i
	for j := start; j < len(p.b); j++ {
		c := p.b[j]
		if c == '"' {
			p.i = j + 1
			return string(p.b[start:j]), nil
		}
		if c == '\\' || c < 0x20 || c >= 0x80 {
			break
		}
	}
	out := make([]byte, 0, 32)
	for {
		if p.i >= len(p.b) {
			return "", ErrJSON
		}
		c := p.b[p.i]
		switch {
		case c == '"':
			p.i++
			return string(out), nil
		case c == '\\':
			p.i++
			var err error
			out, err = p.escape(out)
			if err != nil {
				return "", err
			}
		case c < 0x20:
			return "", ErrJSON
		case c < 0x80:
			out = append(out, c)
			p.i++
		default:
			n := utf8Len(p.b[p.i:])
			if n == 0 {
				return "", ErrUTF8
			}
			out = append(out, p.b[p.i:p.i+n]...)
			p.i += n
		}
	}
}

func (p *parser) escape(out []byte) ([]byte, error) {
	if p.i >= len(p.b) {
		return nil, ErrJSON
	}
	c := p.b[p.i]
	p.i++
	switch c {
	case '"', '\\', '/':
		return append(out, c), nil
	case 'b':
		return append(out, '\b'), nil
	case 'f':
		return append(out, '\f'), nil
	case 'n':
		return append(out, '\n'), nil
	case 'r':
		return append(out, '\r'), nil
	case 't':
		return append(out, '\t'), nil
	case 'u':
		r, ok := p.hex4()
		if !ok {
			return nil, ErrJSON
		}
		if r >= 0xD800 && r <= 0xDBFF { // high surrogate: a low one must follow
			if p.i+2 > len(p.b) || p.b[p.i] != '\\' || p.b[p.i+1] != 'u' {
				return nil, ErrUTF8
			}
			p.i += 2
			lo, ok := p.hex4()
			if !ok || lo < 0xDC00 || lo > 0xDFFF {
				return nil, ErrUTF8
			}
			r = 0x10000 + (r-0xD800)<<10 + (lo - 0xDC00)
		} else if r >= 0xDC00 && r <= 0xDFFF {
			return nil, ErrUTF8
		}
		return appendRune(out, r), nil
	}
	return nil, ErrJSON
}

func (p *parser) hex4() (rune, bool) {
	if p.i+4 > len(p.b) {
		return 0, false
	}
	var r rune
	for k := 0; k < 4; k++ {
		c := p.b[p.i+k]
		var v rune
		switch {
		case c >= '0' && c <= '9':
			v = rune(c - '0')
		case c >= 'a' && c <= 'f':
			v = rune(c-'a') + 10
		case c >= 'A' && c <= 'F':
			v = rune(c-'A') + 10
		default:
			return 0, false
		}
		r = r<<4 | v
	}
	p.i += 4
	return r, true
}

// utf8Len returns the length of the well-formed UTF-8 sequence starting b[0]
// (a byte >= 0x80), or 0 if it is malformed, overlong or a surrogate.
func utf8Len(b []byte) int {
	c := b[0]
	var n int
	var min rune
	var r rune
	switch {
	case c&0xE0 == 0xC0:
		n, min, r = 2, 0x80, rune(c&0x1F)
	case c&0xF0 == 0xE0:
		n, min, r = 3, 0x800, rune(c&0x0F)
	case c&0xF8 == 0xF0:
		n, min, r = 4, 0x10000, rune(c&0x07)
	default:
		return 0
	}
	if len(b) < n {
		return 0
	}
	for k := 1; k < n; k++ {
		if b[k]&0xC0 != 0x80 {
			return 0
		}
		r = r<<6 | rune(b[k]&0x3F)
	}
	if r < min || r > 0x10FFFF || (r >= 0xD800 && r <= 0xDFFF) {
		return 0
	}
	return n
}

func appendRune(out []byte, r rune) []byte {
	switch {
	case r < 0x80:
		return append(out, byte(r))
	case r < 0x800:
		return append(out, byte(0xC0|r>>6), byte(0x80|r&0x3F))
	case r < 0x10000:
		return append(out, byte(0xE0|r>>12), byte(0x80|(r>>6)&0x3F), byte(0x80|r&0x3F))
	}
	return append(out, byte(0xF0|r>>18), byte(0x80|(r>>12)&0x3F), byte(0x80|(r>>6)&0x3F), byte(0x80|r&0x3F))
}
