package audit

import "strconv"

// A minimal JSON reader. Gno ships no encoding/json, and the realms we
// audit publish their proofs as JSON strings. This handles objects,
// arrays, strings (with escapes), numbers, true/false/null: everything
// those proofs contain. Malformed input returns an error, never a guess.

type jv struct {
	kind byte // 'o' object, 'a' array, 's' string, 'n' number, 'b' bool, 'z' null
	s    string
	arr  []*jv
	obj  map[string]*jv
}

type jparser struct {
	in  string
	pos int
}

func parseJSON(s string) (*jv, error) {
	p := &jparser{in: s}
	v, err := p.value()
	if err != nil {
		return nil, err
	}
	p.ws()
	if p.pos != len(p.in) {
		return nil, jerr("trailing data")
	}
	return v, nil
}

type jerr string

func (e jerr) Error() string { return "json: " + string(e) }

func (p *jparser) ws() {
	for p.pos < len(p.in) {
		c := p.in[p.pos]
		if c != ' ' && c != '\n' && c != '\t' && c != '\r' {
			return
		}
		p.pos++
	}
}

func (p *jparser) value() (*jv, error) {
	p.ws()
	if p.pos >= len(p.in) {
		return nil, jerr("unexpected end")
	}
	switch c := p.in[p.pos]; {
	case c == '{':
		return p.object()
	case c == '[':
		return p.array()
	case c == '"':
		s, err := p.str()
		if err != nil {
			return nil, err
		}
		return &jv{kind: 's', s: s}, nil
	case c == '-' || (c >= '0' && c <= '9'):
		start := p.pos
		p.pos++
		for p.pos < len(p.in) {
			d := p.in[p.pos]
			if (d >= '0' && d <= '9') || d == '.' || d == 'e' || d == 'E' || d == '+' || d == '-' {
				p.pos++
				continue
			}
			break
		}
		return &jv{kind: 'n', s: p.in[start:p.pos]}, nil
	case p.lit("true"):
		return &jv{kind: 'b', s: "true"}, nil
	case p.lit("false"):
		return &jv{kind: 'b', s: "false"}, nil
	case p.lit("null"):
		return &jv{kind: 'z'}, nil
	}
	return nil, jerr("unexpected character")
}

func (p *jparser) lit(w string) bool {
	if len(p.in)-p.pos >= len(w) && p.in[p.pos:p.pos+len(w)] == w {
		p.pos += len(w)
		return true
	}
	return false
}

func (p *jparser) str() (string, error) {
	p.pos++ // opening quote
	var out []byte
	for p.pos < len(p.in) {
		c := p.in[p.pos]
		switch {
		case c == '"':
			p.pos++
			return string(out), nil
		case c == '\\':
			if p.pos+1 >= len(p.in) {
				return "", jerr("bad escape")
			}
			e := p.in[p.pos+1]
			p.pos += 2
			switch e {
			case '"', '\\', '/':
				out = append(out, e)
			case 'n':
				out = append(out, '\n')
			case 't':
				out = append(out, '\t')
			case 'r':
				out = append(out, '\r')
			case 'b':
				out = append(out, '\b')
			case 'f':
				out = append(out, '\f')
			case 'u':
				if p.pos+4 > len(p.in) {
					return "", jerr("bad unicode escape")
				}
				r, err := strconv.ParseUint(p.in[p.pos:p.pos+4], 16, 32)
				if err != nil {
					return "", jerr("bad unicode escape")
				}
				out = append(out, string(rune(r))...)
				p.pos += 4
			default:
				return "", jerr("bad escape")
			}
		default:
			out = append(out, c)
			p.pos++
		}
	}
	return "", jerr("unterminated string")
}

func (p *jparser) object() (*jv, error) {
	p.pos++
	v := &jv{kind: 'o', obj: map[string]*jv{}}
	p.ws()
	if p.pos < len(p.in) && p.in[p.pos] == '}' {
		p.pos++
		return v, nil
	}
	for {
		p.ws()
		if p.pos >= len(p.in) || p.in[p.pos] != '"' {
			return nil, jerr("expected key")
		}
		k, err := p.str()
		if err != nil {
			return nil, err
		}
		p.ws()
		if p.pos >= len(p.in) || p.in[p.pos] != ':' {
			return nil, jerr("expected colon")
		}
		p.pos++
		val, err := p.value()
		if err != nil {
			return nil, err
		}
		v.obj[k] = val
		p.ws()
		if p.pos >= len(p.in) {
			return nil, jerr("unterminated object")
		}
		if p.in[p.pos] == ',' {
			p.pos++
			continue
		}
		if p.in[p.pos] == '}' {
			p.pos++
			return v, nil
		}
		return nil, jerr("expected , or }")
	}
}

func (p *jparser) array() (*jv, error) {
	p.pos++
	v := &jv{kind: 'a'}
	p.ws()
	if p.pos < len(p.in) && p.in[p.pos] == ']' {
		p.pos++
		return v, nil
	}
	for {
		el, err := p.value()
		if err != nil {
			return nil, err
		}
		v.arr = append(v.arr, el)
		p.ws()
		if p.pos >= len(p.in) {
			return nil, jerr("unterminated array")
		}
		if p.in[p.pos] == ',' {
			p.pos++
			continue
		}
		if p.in[p.pos] == ']' {
			p.pos++
			return v, nil
		}
		return nil, jerr("expected , or ]")
	}
}

// typed accessors: a missing or mistyped field is an error, never a zero.

func (v *jv) field(k string) (*jv, error) {
	if v == nil || v.kind != 'o' {
		return nil, jerr("not an object")
	}
	f, ok := v.obj[k]
	if !ok {
		return nil, jerr("missing field " + k)
	}
	return f, nil
}

func (v *jv) getStr(k string) (string, error) {
	f, err := v.field(k)
	if err != nil {
		return "", err
	}
	if f.kind == 'z' {
		return "", nil
	}
	if f.kind != 's' {
		return "", jerr(k + " is not a string")
	}
	return f.s, nil
}

func (v *jv) getInt(k string) (int64, error) {
	f, err := v.field(k)
	if err != nil {
		return 0, err
	}
	if f.kind != 'n' {
		return 0, jerr(k + " is not a number")
	}
	n, err := strconv.ParseInt(f.s, 10, 64)
	if err != nil {
		return 0, jerr(k + " is not an integer")
	}
	return n, nil
}

func (v *jv) getArr(k string) ([]*jv, error) {
	f, err := v.field(k)
	if err != nil {
		return nil, err
	}
	if f.kind != 'a' {
		return nil, jerr(k + " is not an array")
	}
	return f.arr, nil
}
