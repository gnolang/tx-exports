// Package voxel defines a tiny text format for voxel models and checks that a
// program is well formed. It is pure logic with no chain dependencies.
//
// A program is a list of operations separated by ";". Coordinates are
// inclusive, x and z run across the model, y runs up. y=1 is the first layer
// above the ground. A frontend evaluates the program into blocks; this package
// only validates the syntax so bad data cannot be published.
//
//	fill   x1 y1 z1 x2 y2 z2 BLOCK   solid box
//	walls  x1 y1 z1 x2 y2 z2 BLOCK   the four vertical sides of a box
//	clear  x1 y1 z1 x2 y2 z2         remove blocks (doors, windows)
//	pyramid x1 z1 x2 z2 y BLOCK      stepped roof: a layer at y, shrinking by 1 each layer up
//	set    x y z BLOCK               one block
//	smoke  x y z                     a smoke emitter (chimneys)
//
// Every number is an expression: integers, "$param", + - * / and parentheses
// (integer division). BLOCK is a name (a-z and underscore) or "$param".
//
// Example: a shelf whose height is a parameter
//
//	fill 0 1 0 0 $h 0 log; set 0 $h+1 0 lamp
package voxel

import "errors"

const (
	MaxProgramLen = 2000
	MaxOps        = 60
	MaxWordLen    = 24
)

// Validate checks program against the declared parameter names.
func Validate(program string, paramNames []string) error {
	if len(program) == 0 {
		return errors.New("voxel: empty program")
	}
	if len(program) > MaxProgramLen {
		return errors.New("voxel: program too long")
	}
	ops := 0
	start := 0
	for i := 0; i <= len(program); i++ {
		if i < len(program) && program[i] != ';' {
			continue
		}
		seg := program[start:i]
		start = i + 1
		words := fields(seg)
		if len(words) == 0 {
			continue
		}
		ops++
		if ops > MaxOps {
			return errors.New("voxel: too many operations")
		}
		if err := checkOp(words, paramNames); err != nil {
			return err
		}
	}
	if ops == 0 {
		return errors.New("voxel: empty program")
	}
	return nil
}

// fields splits on spaces. Tabs, newlines and other control characters are
// rejected later by the word check, so they cannot sneak in.
func fields(s string) []string {
	var out []string
	start := -1
	for i := 0; i < len(s); i++ {
		if s[i] == ' ' {
			if start >= 0 {
				out = append(out, s[start:i])
				start = -1
			}
			continue
		}
		if start < 0 {
			start = i
		}
	}
	if start >= 0 {
		out = append(out, s[start:])
	}
	return out
}

func checkOp(w []string, names []string) error {
	op := w[0]
	var nums, blocks int
	switch op {
	case "fill", "walls":
		nums, blocks = 6, 1
	case "clear":
		nums, blocks = 6, 0
	case "pyramid":
		nums, blocks = 5, 1
	case "set":
		nums, blocks = 3, 1
	case "smoke":
		nums, blocks = 3, 0
	default:
		return errors.New("voxel: unknown operation " + safe(op))
	}
	if len(w)-1 != nums+blocks {
		return errors.New("voxel: wrong number of arguments for " + op)
	}
	for i := 1; i <= nums; i++ {
		if err := checkExpr(w[i], names); err != nil {
			return err
		}
	}
	if blocks == 1 {
		return checkBlock(w[nums+1], names)
	}
	return nil
}

func safe(s string) string {
	if len(s) > 12 {
		s = s[:12]
	}
	out := ""
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c >= 'a' && c <= 'z' {
			out += string(c)
		} else {
			out += "?"
		}
	}
	return out
}

func isName(c byte) bool {
	return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_'
}

func hasName(names []string, n string) bool {
	for _, x := range names {
		if x == n {
			return true
		}
	}
	return false
}

func checkBlock(b string, names []string) error {
	if len(b) > MaxWordLen || len(b) < 2 {
		return errors.New("voxel: bad block name")
	}
	if b[0] == '$' {
		if !hasName(names, b[1:]) {
			return errors.New("voxel: unknown parameter in block")
		}
		return nil
	}
	for i := 0; i < len(b); i++ {
		c := b[i]
		if !((c >= 'a' && c <= 'z') || c == '_') {
			return errors.New("voxel: block names use a-z and underscore")
		}
	}
	return nil
}

type parser struct {
	s     string
	i     int
	names []string
	depth int
}

// checkExpr verifies one expression word against the grammar:
//
//	expr   = term { ("+"|"-") term }
//	term   = factor { ("*"|"/") factor }
//	factor = ["-"] ( number | "$"name | "(" expr ")" )
func checkExpr(w string, names []string) error {
	if len(w) == 0 || len(w) > MaxWordLen {
		return errors.New("voxel: bad expression length")
	}
	p := &parser{s: w, names: names}
	if err := p.expr(); err != nil {
		return err
	}
	if p.i != len(p.s) {
		return errors.New("voxel: bad expression")
	}
	return nil
}

func (p *parser) expr() error {
	if err := p.term(); err != nil {
		return err
	}
	for p.i < len(p.s) && (p.s[p.i] == '+' || p.s[p.i] == '-') {
		p.i++
		if err := p.term(); err != nil {
			return err
		}
	}
	return nil
}

func (p *parser) term() error {
	if err := p.factor(); err != nil {
		return err
	}
	for p.i < len(p.s) && (p.s[p.i] == '*' || p.s[p.i] == '/') {
		p.i++
		if err := p.factor(); err != nil {
			return err
		}
	}
	return nil
}

func (p *parser) factor() error {
	if p.i < len(p.s) && p.s[p.i] == '-' {
		p.i++
	}
	if p.i >= len(p.s) {
		return errors.New("voxel: bad expression")
	}
	c := p.s[p.i]
	switch {
	case c >= '0' && c <= '9':
		n := 0
		for p.i < len(p.s) && p.s[p.i] >= '0' && p.s[p.i] <= '9' {
			p.i++
			n++
		}
		if n > 4 {
			return errors.New("voxel: number too large")
		}
		return nil
	case c == '$':
		p.i++
		st := p.i
		for p.i < len(p.s) && isName(p.s[p.i]) {
			p.i++
		}
		if p.i == st || !hasName(p.names, p.s[st:p.i]) {
			return errors.New("voxel: unknown parameter")
		}
		return nil
	case c == '(':
		p.depth++
		if p.depth > 4 {
			return errors.New("voxel: expression too deep")
		}
		p.i++
		if err := p.expr(); err != nil {
			return err
		}
		if p.i >= len(p.s) || p.s[p.i] != ')' {
			return errors.New("voxel: missing )")
		}
		p.i++
		p.depth--
		return nil
	}
	return errors.New("voxel: bad expression")
}
