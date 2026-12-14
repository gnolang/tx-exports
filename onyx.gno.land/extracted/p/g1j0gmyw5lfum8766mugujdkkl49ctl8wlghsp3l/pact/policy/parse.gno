// SPDX-License-Identifier: GPL-3.0-or-later

package policy

import (
	"strconv"
	"strings"
)

// Parse accepts either a JSON object or the text form from Canonical.
func Parse(src string) (Spec, error) {
	src = strings.TrimSpace(src)
	if src == "" {
		return Spec{}, ErrSpecSyntax
	}
	if len(src) > MaxSpecBytes {
		return Spec{}, ErrSpecSize
	}
	if !asciiOnly(src) {
		return Spec{}, ErrSpecSyntax
	}
	if src[0] == '{' {
		return ParseJSON(src)
	}
	return ParseText(src)
}

func asciiOnly(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] > 127 {
			return false
		}
	}
	return true
}

// ParseText reads the line-oriented spec language.
// Group ops (all, any, not) run until a matching end line.
// A leading '#' starts a comment line. Indentation is ignored.
func ParseText(src string) (Spec, error) {
	src = strings.TrimSpace(src)
	if src == "" {
		return Spec{}, ErrSpecSyntax
	}
	if len(src) > MaxSpecBytes {
		return Spec{}, ErrSpecSize
	}
	if !asciiOnly(src) {
		return Spec{}, ErrSpecSyntax
	}
	root := &Spec{Op: "root"}
	stack := []*Spec{root}
	lines := strings.Split(src, "\n")
	for _, line := range lines {
		trim := strings.TrimSpace(line)
		if trim == "" || trim[0] == '#' {
			continue
		}
		if trim == "end" {
			if len(stack) < 2 {
				return Spec{}, ErrSpecSyntax
			}
			child := stack[len(stack)-1]
			stack = stack[:len(stack)-1]
			parent := stack[len(stack)-1]
			parent.Children = append(parent.Children, *child)
			continue
		}
		node, err := parseLine(trim)
		if err != nil {
			return Spec{}, err
		}
		if groupOp(node.Op) {
			if len(stack) > MaxSpecDepth {
				return Spec{}, ErrSpecDepth
			}
			box := new(Spec)
			*box = node
			stack = append(stack, box)
			continue
		}
		parent := stack[len(stack)-1]
		if len(parent.Children) >= MaxChildren {
			return Spec{}, ErrSpecChild
		}
		parent.Children = append(parent.Children, node)
	}
	if len(stack) != 1 {
		return Spec{}, ErrSpecSyntax
	}
	if len(root.Children) != 1 {
		return Spec{}, ErrSpecSyntax
	}
	return root.Children[0], nil
}

func parseLine(line string) (Spec, error) {
	fields := strings.Fields(line)
	if len(fields) == 0 {
		return Spec{}, ErrSpecSyntax
	}
	var s Spec
	s.Op = fields[0]
	switch s.Op {
	case "all", "any", "not", "pause", "allow", "deny", "amount", "spend", "rate", "window":
	default:
		return Spec{}, ErrUnknownOp
	}
	seen := map[string]bool{}
	for _, f := range fields[1:] {
		k, v, ok := strings.Cut(f, "=")
		if !ok || k == "" || v == "" {
			return Spec{}, ErrSpecField
		}
		if seen[k] {
			return Spec{}, ErrSpecField
		}
		seen[k] = true
		if err := applyField(&s, k, v); err != nil {
			return Spec{}, err
		}
	}
	return s, nil
}

func applyField(s *Spec, k, v string) error {
	switch k {
	case "name":
		if !validToken(v) {
			return ErrSpecField
		}
		s.Name = v
	case "denom":
		s.Denom = v
	case "party":
		s.Party = v
	case "addrs":
		parts := strings.Split(v, ",")
		if len(parts) > MaxListSize {
			return ErrListSize
		}
		s.Addrs = parts
	case "min":
		n, err := parseNum(v)
		if err != nil {
			return err
		}
		s.Min = n
	case "max":
		n, err := parseNum(v)
		if err != nil {
			return err
		}
		s.Max = n
	case "cap":
		n, err := parseNum(v)
		if err != nil {
			return err
		}
		s.Cap = n
	case "bucket":
		n, err := parseNum(v)
		if err != nil {
			return err
		}
		s.Bucket = n
	case "window":
		n, err := parseNum(v)
		if err != nil {
			return err
		}
		s.Window = n
	case "start":
		n, err := parseNum(v)
		if err != nil {
			return err
		}
		s.Start = n
	case "end":
		n, err := parseNum(v)
		if err != nil {
			return err
		}
		s.End = n
	default:
		return ErrSpecField
	}
	return nil
}

func validToken(s string) bool {
	if len(s) < 1 || len(s) > 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-' || c == ':' {
			continue
		}
		return false
	}
	return true
}

func parseNum(v string) (int64, error) {
	if v == "" || v[0] == '+' {
		return 0, ErrSpecField
	}
	n, err := strconv.ParseInt(v, 10, 64)
	if err != nil {
		return 0, ErrSpecField
	}
	return n, nil
}

// ParseJSON reads one spec object. Only the fields Compile understands are
// accepted. Numbers are base-10 integers. Nested objects appear only as children.
func ParseJSON(src string) (Spec, error) {
	src = strings.TrimSpace(src)
	if len(src) > MaxSpecBytes {
		return Spec{}, ErrSpecSize
	}
	if !asciiOnly(src) {
		return Spec{}, ErrSpecSyntax
	}
	p := &jparse{s: src}
	v, err := p.value(0)
	if err != nil {
		return Spec{}, err
	}
	p.skip()
	if p.i != len(p.s) {
		return Spec{}, ErrSpecSyntax
	}
	if v.kind != jobj {
		return Spec{}, ErrSpecSyntax
	}
	return specFromObj(v, 0)
}

const (
	jstr = iota
	jnum
	jobj
	jarr
)

type jval struct {
	kind int
	str  string
	num  int64
	obj  []jpair
	arr  []jval
}

type jpair struct {
	k string
	v jval
}

type jparse struct {
	s string
	i int
}

func (p *jparse) skip() {
	for p.i < len(p.s) {
		c := p.s[p.i]
		if c == ' ' || c == '\n' || c == '\r' || c == '\t' {
			p.i++
			continue
		}
		return
	}
}

func (p *jparse) value(depth int) (jval, error) {
	if depth > MaxSpecDepth+2 {
		return jval{}, ErrSpecDepth
	}
	p.skip()
	if p.i >= len(p.s) {
		return jval{}, ErrSpecSyntax
	}
	switch p.s[p.i] {
	case '"':
		s, err := p.str()
		if err != nil {
			return jval{}, err
		}
		return jval{kind: jstr, str: s}, nil
	case '{':
		return p.object(depth)
	case '[':
		return p.array(depth)
	default:
		n, err := p.number()
		if err != nil {
			return jval{}, err
		}
		return jval{kind: jnum, num: n}, nil
	}
}

func (p *jparse) object(depth int) (jval, error) {
	p.i++ // '{'
	var pairs []jpair
	p.skip()
	if p.i < len(p.s) && p.s[p.i] == '}' {
		p.i++
		return jval{kind: jobj, obj: pairs}, nil
	}
	for {
		p.skip()
		if p.i >= len(p.s) || p.s[p.i] != '"' {
			return jval{}, ErrSpecSyntax
		}
		k, err := p.str()
		if err != nil {
			return jval{}, err
		}
		p.skip()
		if p.i >= len(p.s) || p.s[p.i] != ':' {
			return jval{}, ErrSpecSyntax
		}
		p.i++
		v, err := p.value(depth + 1)
		if err != nil {
			return jval{}, err
		}
		if len(pairs) >= 24 {
			return jval{}, ErrSpecField
		}
		pairs = append(pairs, jpair{k: k, v: v})
		p.skip()
		if p.i >= len(p.s) {
			return jval{}, ErrSpecSyntax
		}
		if p.s[p.i] == ',' {
			p.i++
			continue
		}
		if p.s[p.i] == '}' {
			p.i++
			return jval{kind: jobj, obj: pairs}, nil
		}
		return jval{}, ErrSpecSyntax
	}
}

func (p *jparse) array(depth int) (jval, error) {
	p.i++ // '['
	var xs []jval
	p.skip()
	if p.i < len(p.s) && p.s[p.i] == ']' {
		p.i++
		return jval{kind: jarr, arr: xs}, nil
	}
	for {
		v, err := p.value(depth + 1)
		if err != nil {
			return jval{}, err
		}
		if len(xs) >= MaxListSize && len(xs) >= MaxChildren {
			return jval{}, ErrSpecChild
		}
		if len(xs) >= 128 {
			return jval{}, ErrSpecSize
		}
		xs = append(xs, v)
		p.skip()
		if p.i >= len(p.s) {
			return jval{}, ErrSpecSyntax
		}
		if p.s[p.i] == ',' {
			p.i++
			continue
		}
		if p.s[p.i] == ']' {
			p.i++
			return jval{kind: jarr, arr: xs}, nil
		}
		return jval{}, ErrSpecSyntax
	}
}

func (p *jparse) str() (string, error) {
	if p.i >= len(p.s) || p.s[p.i] != '"' {
		return "", ErrSpecSyntax
	}
	p.i++
	var b strings.Builder
	for p.i < len(p.s) {
		c := p.s[p.i]
		if c == '"' {
			p.i++
			return b.String(), nil
		}
		if c == '\\' {
			p.i++
			if p.i >= len(p.s) {
				return "", ErrSpecSyntax
			}
			esc := p.s[p.i]
			switch esc {
			case '"', '\\', '/':
				b.WriteByte(esc)
			case 'n':
				b.WriteByte('\n')
			case 't':
				b.WriteByte('\t')
			case 'r':
				b.WriteByte('\r')
			default:
				return "", ErrSpecSyntax
			}
			p.i++
			continue
		}
		if c < 0x20 {
			return "", ErrSpecSyntax
		}
		b.WriteByte(c)
		p.i++
	}
	return "", ErrSpecSyntax
}

func (p *jparse) number() (int64, error) {
	start := p.i
	if p.i < len(p.s) && p.s[p.i] == '-' {
		p.i++
	}
	if p.i >= len(p.s) || p.s[p.i] < '0' || p.s[p.i] > '9' {
		return 0, ErrSpecSyntax
	}
	if p.s[p.i] == '0' {
		p.i++
	} else {
		for p.i < len(p.s) && p.s[p.i] >= '0' && p.s[p.i] <= '9' {
			p.i++
		}
	}
	if p.i < len(p.s) {
		c := p.s[p.i]
		if (c >= '0' && c <= '9') || c == '.' || c == 'e' || c == 'E' || c == '+' {
			return 0, ErrSpecField
		}
	}
	return parseNum(p.s[start:p.i])
}

func specFromObj(v jval, depth int) (Spec, error) {
	if depth > MaxSpecDepth {
		return Spec{}, ErrSpecDepth
	}
	var s Spec
	seen := map[string]bool{}
	for _, pair := range v.obj {
		if seen[pair.k] {
			return Spec{}, ErrSpecField
		}
		seen[pair.k] = true
		if err := applyJSON(&s, pair.k, pair.v, depth); err != nil {
			return Spec{}, err
		}
	}
	if s.Op == "" {
		return Spec{}, ErrSpecField
	}
	return s, nil
}

func applyJSON(s *Spec, k string, v jval, depth int) error {
	switch k {
	case "op":
		if v.kind != jstr {
			return ErrSpecField
		}
		s.Op = v.str
	case "name", "denom", "party":
		if v.kind != jstr {
			return ErrSpecField
		}
		return applyField(s, k, v.str)
	case "addrs":
		if v.kind != jarr {
			return ErrSpecField
		}
		if len(v.arr) > MaxListSize {
			return ErrListSize
		}
		xs := make([]string, len(v.arr))
		for i, el := range v.arr {
			if el.kind != jstr {
				return ErrSpecField
			}
			xs[i] = el.str
		}
		s.Addrs = xs
	case "min", "max", "cap", "bucket", "window", "start", "end":
		if v.kind != jnum {
			return ErrSpecField
		}
		switch k {
		case "min":
			s.Min = v.num
		case "max":
			s.Max = v.num
		case "cap":
			s.Cap = v.num
		case "bucket":
			s.Bucket = v.num
		case "window":
			s.Window = v.num
		case "start":
			s.Start = v.num
		case "end":
			s.End = v.num
		}
	case "children":
		if v.kind != jarr {
			return ErrSpecField
		}
		if len(v.arr) > MaxChildren {
			return ErrSpecChild
		}
		kids := make([]Spec, len(v.arr))
		for i, el := range v.arr {
			if el.kind != jobj {
				return ErrSpecField
			}
			child, err := specFromObj(el, depth+1)
			if err != nil {
				return err
			}
			kids[i] = child
		}
		s.Children = kids
	default:
		return ErrSpecField
	}
	return nil
}
