package redcode

import (
	"errors"
	"strings"
)

// MaxSourceBytes bounds the text a caller may hand to Parse.
const MaxSourceBytes = 2048

// MaxExprSteps bounds the total work of all expression evaluation in one
// Parse call, EQU substitutions included. Depth alone does not bound it:
// EQU levels that each repeat the previous name several times would expand
// exponentially. Each EQU value is also cached per line, so a name used
// many times is evaluated once.
const MaxExprSteps = 256

// Parse assembles ICWS'94 Redcode for the nano rules.
//
// Supported: labels (optionally ending in ':'), EQU, ORG, END [label],
// ;name and ;author, the opcodes DAT MOV ADD SUB MUL DIV MOD JMP JMZ JMN
// DJN SPL SLT SEQ (CMP) SNE NOP, the modifiers .A .B .AB .BA .F .X .I, the
// modes # $ * @ { } < >, and integer expressions with + - * / % and
// parentheses over labels, EQU names and CORESIZE, MAXPROCESSES, MAXCYCLES,
// MAXLENGTH, MINDISTANCE.
//
// Rejected with an error: P-space (LDP, STP, PIN), FOR/ROF, more than
// MaxLength instructions, and anything else the parser does not know.
func Parse(src string) (*Warrior, error) {
	if len(src) > MaxSourceBytes {
		return nil, errors.New("source longer than 2048 bytes")
	}
	w := &Warrior{}
	type line struct {
		op, mod      int
		hasMod       bool
		aMode, bMode int
		aExpr, bExpr string
		nOperands    int
		text         string
	}
	var lines []line
	labels := map[string]int{}
	equs := map[string]string{}
	orgExpr, endExpr := "", ""
	budget := MaxExprSteps
	memo := map[string]int{}

Lines:
	for _, raw := range strings.Split(src, "\n") {
		raw = strings.TrimRight(raw, "\r")
		code := raw
		if i := strings.IndexByte(raw, ';'); i >= 0 {
			comment := strings.TrimSpace(raw[i+1:])
			code = raw[:i]
			lc := strings.ToLower(comment)
			if hasWord(lc, "name") && w.Name == "" {
				w.Name = strings.TrimSpace(comment[4:])
			} else if hasWord(lc, "author") && w.Author == "" {
				w.Author = strings.TrimSpace(comment[6:])
			}
		}
		toks := fields(strings.ReplaceAll(code, ":", ": "))
		if len(toks) == 0 {
			continue
		}
		// Leading labels.
		var lineLabels []string
		for len(toks) > 0 {
			t := toks[0]
			if _, _, ok := opcodeOf(t); ok {
				break
			}
			up := strings.ToUpper(t)
			if up == "END" || up == "ORG" || up == "EQU" {
				break
			}
			if len(toks) > 1 && strings.ToUpper(toks[1]) == "EQU" {
				break
			}
			switch strings.ToUpper(strings.SplitN(t, ".", 2)[0]) {
			case "LDP", "STP", "PIN":
				return nil, errors.New("P-space (LDP, STP, PIN) is not supported")
			case "FOR", "ROF":
				return nil, errors.New("FOR/ROF is not supported")
			}
			name := strings.TrimSuffix(t, ":")
			if !isIdent(name) {
				return nil, errors.New("bad label or unknown opcode: " + t)
			}
			lineLabels = append(lineLabels, name)
			toks = toks[1:]
		}
		if len(toks) == 0 {
			// A label alone on its line points at the next instruction.
			for _, l := range lineLabels {
				if err := define(labels, equs, l); err != nil {
					return nil, err
				}
				labels[l] = len(lines)
			}
			continue
		}
		up := strings.ToUpper(toks[0])
		switch {
		case len(toks) > 1 && strings.ToUpper(toks[1]) == "EQU":
			name := toks[0]
			if !isIdent(name) || len(lineLabels) > 0 {
				return nil, errors.New("bad EQU line")
			}
			if err := define(labels, equs, name); err != nil {
				return nil, err
			}
			equs[name] = strings.Join(toks[2:], " ")
			continue
		case up == "ORG":
			if len(toks) != 2 {
				return nil, errors.New("ORG needs one label or number")
			}
			orgExpr = toks[1]
			continue
		case up == "END":
			if len(toks) > 2 {
				return nil, errors.New("END takes at most one operand")
			}
			if len(toks) == 2 {
				endExpr = toks[1]
			}
			break Lines
		}
		for _, l := range lineLabels {
			if err := define(labels, equs, l); err != nil {
				return nil, err
			}
			labels[l] = len(lines)
		}
		op, mod, ok := opcodeOf(toks[0])
		if !ok {
			return nil, errors.New("unknown opcode: " + toks[0])
		}
		ln := line{op: op, mod: mod, hasMod: mod >= 0, text: raw}
		rest := strings.TrimSpace(strings.Join(toks[1:], " "))
		var ops []string
		if rest != "" {
			ops = strings.Split(rest, ",")
		}
		if len(ops) > 2 {
			return nil, errors.New("too many operands: " + strings.TrimSpace(raw))
		}
		ln.nOperands = len(ops)
		ln.aMode, ln.bMode = Dir, Dir
		if len(ops) >= 1 {
			ln.aMode, ln.aExpr = splitMode(ops[0])
			if ln.aExpr == "" {
				return nil, errors.New("empty operand: " + strings.TrimSpace(raw))
			}
		}
		if len(ops) == 2 {
			ln.bMode, ln.bExpr = splitMode(ops[1])
			if ln.bExpr == "" {
				return nil, errors.New("empty operand: " + strings.TrimSpace(raw))
			}
		}
		switch ln.nOperands {
		case 0:
			return nil, errors.New("missing operand: " + strings.TrimSpace(raw))
		case 1:
			switch op {
			case DAT:
				ln.bMode, ln.bExpr = ln.aMode, ln.aExpr
				ln.aMode, ln.aExpr = Imm, "0"
			case JMP, SPL, NOP:
				ln.bMode, ln.bExpr = Dir, "0"
			default:
				return nil, errors.New("missing B operand: " + strings.TrimSpace(raw))
			}
		}
		lines = append(lines, ln)
		if len(lines) > MaxLength {
			return nil, errors.New("more than 5 instructions")
		}
	}
	if len(lines) == 0 {
		return nil, errors.New("no instructions")
	}
	for i, ln := range lines {
		ev := &evaluator{labels: labels, equs: equs, line: i, budget: &budget, memo: memo}
		a, err := ev.eval(ln.aExpr)
		if err != nil {
			return nil, err
		}
		b, err := ev.eval(ln.bExpr)
		if err != nil {
			return nil, err
		}
		mod := ln.mod
		if !ln.hasMod {
			mod = defaultModifier(ln.op, ln.aMode, ln.bMode)
		}
		w.Code = append(w.Code, Insn{Op: ln.op, Mod: mod, AM: ln.aMode, BM: ln.bMode, A: fold(a), B: fold(b)})
	}
	// Start offset, as pMARS asm.c 1507-1540: ORG sets it; END with a
	// non-zero operand sets it only when the start is still 0 (pMARS warns
	// "Both opcodes ORG and END are used. Ignoring END" otherwise); END 0 is
	// ignored. Both are evaluated as absolute offsets. Unlike pMARS, which
	// only warns, a start outside the warrior is rejected.
	start := 0
	if orgExpr != "" {
		ev := &evaluator{labels: labels, equs: equs, line: 0, budget: &budget, memo: memo}
		v, err := ev.eval(orgExpr)
		if err != nil {
			return nil, err
		}
		start = fold(v)
	}
	if endExpr != "" {
		ev := &evaluator{labels: labels, equs: equs, line: 0, budget: &budget, memo: memo}
		v, err := ev.eval(endExpr)
		if err != nil {
			return nil, err
		}
		if fold(v) != 0 && start == 0 {
			start = fold(v)
		}
	}
	if start >= len(w.Code) {
		return nil, errors.New("start outside the warrior")
	}
	w.Start = start
	return w, nil
}

func define(labels map[string]int, equs map[string]string, name string) error {
	if _, ok := labels[name]; ok {
		return errors.New("duplicate label: " + name)
	}
	if _, ok := equs[name]; ok {
		return errors.New("duplicate label: " + name)
	}
	if _, ok := constant(name); ok {
		return errors.New("reserved name: " + name)
	}
	return nil
}

// defaultModifier implements the ICWS'94 defaults (pMARS asm.c).
func defaultModifier(op, am, bm int) int {
	switch op {
	case DAT, NOP:
		return ModF
	case MOV, SEQ, SNE:
		if am == Imm {
			return ModAB
		}
		if bm == Imm {
			return ModB
		}
		return ModI
	case ADD, SUB, MUL, DIV, MOD:
		if am == Imm {
			return ModAB
		}
		if bm == Imm {
			return ModB
		}
		return ModF
	case SLT:
		if am == Imm {
			return ModAB
		}
		return ModB
	}
	return ModB
}

// opcodeOf parses "mov", "MOV.I", "cmp.ab". mod is -1 when absent.
func opcodeOf(tok string) (op, mod int, ok bool) {
	name, m := tok, ""
	if i := strings.IndexByte(tok, '.'); i >= 0 {
		name, m = tok[:i], tok[i+1:]
	}
	name = strings.ToUpper(name)
	op = -1
	for i, n := range opNames {
		if n == name {
			op = i
		}
	}
	if name == "CMP" {
		op = SEQ
	}
	if op < 0 {
		return 0, 0, false
	}
	mod = -1
	if m != "" {
		m = strings.ToUpper(m)
		for i, n := range modNames {
			if n == m {
				mod = i
			}
		}
		if mod < 0 {
			return 0, 0, false
		}
	}
	return op, mod, true
}

func splitMode(s string) (int, string) {
	s = strings.TrimSpace(s)
	if s == "" {
		return Dir, ""
	}
	if i := strings.IndexByte(modeChars, s[0]); i >= 0 {
		return i, strings.TrimSpace(s[1:])
	}
	return Dir, s
}

// fields splits on blanks and tabs. It slices the input instead of
// building tokens byte by byte, so its cost stays linear in the source.
func fields(s string) []string {
	var out []string
	start := -1
	for i := 0; i < len(s); i++ {
		if s[i] == ' ' || s[i] == '\t' {
			if start >= 0 {
				out = append(out, s[start:i])
				start = -1
			}
		} else if start < 0 {
			start = i
		}
	}
	if start >= 0 {
		out = append(out, s[start:])
	}
	return out
}

func isIdent(s string) bool {
	if s == "" || len(s) > 32 {
		return false
	}
	for i := 0; i < len(s); i++ {
		ch := s[i]
		letter := ch == '_' || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
		digit := ch >= '0' && ch <= '9'
		if !letter && !(digit && i > 0) {
			return false
		}
	}
	return true
}

func constant(name string) (int, bool) {
	switch strings.ToUpper(name) {
	case "CORESIZE":
		return CoreSize, true
	case "MAXPROCESSES":
		return MaxProcesses, true
	case "MAXCYCLES":
		return MaxCycles, true
	case "MAXLENGTH":
		return MaxLength, true
	case "MINDISTANCE":
		return MinDistance, true
	}
	return 0, false
}

// evaluator computes integer expressions. Labels are relative to line;
// EQU text is substituted in the context of the line that uses it.
type evaluator struct {
	labels map[string]int
	equs   map[string]string
	line   int
	budget *int            // shared by every evaluator of one Parse call
	memo   map[string]int // EQU values already computed, by "name@line"
	s      string
	pos    int
	depth  int
}

func (e *evaluator) eval(s string) (int, error) {
	sub := &evaluator{labels: e.labels, equs: e.equs, line: e.line, budget: e.budget, memo: e.memo, s: s, depth: e.depth}
	if sub.depth > 8 {
		return 0, errors.New("EQU nesting too deep")
	}
	v, err := sub.expr()
	if err != nil {
		return 0, err
	}
	sub.skip()
	if sub.pos != len(sub.s) {
		return 0, errors.New("bad expression: " + s)
	}
	return v, nil
}

func (e *evaluator) skip() {
	for e.pos < len(e.s) && (e.s[e.pos] == ' ' || e.s[e.pos] == '\t') {
		e.pos++
	}
}

func (e *evaluator) expr() (int, error) {
	v, err := e.term()
	if err != nil {
		return 0, err
	}
	for {
		e.skip()
		if e.pos >= len(e.s) {
			return v, nil
		}
		ch := e.s[e.pos]
		if ch != '+' && ch != '-' {
			return v, nil
		}
		e.pos++
		r, err := e.term()
		if err != nil {
			return 0, err
		}
		if ch == '+' {
			v += r
		} else {
			v -= r
		}
	}
}

func (e *evaluator) term() (int, error) {
	v, err := e.unary()
	if err != nil {
		return 0, err
	}
	for {
		e.skip()
		if e.pos >= len(e.s) {
			return v, nil
		}
		ch := e.s[e.pos]
		if ch != '*' && ch != '/' && ch != '%' {
			return v, nil
		}
		e.pos++
		r, err := e.unary()
		if err != nil {
			return 0, err
		}
		switch ch {
		case '*':
			v *= r
		case '/', '%':
			if r == 0 {
				return 0, errors.New("division by zero in expression")
			}
			if ch == '/' {
				v /= r
			} else {
				v %= r
			}
		}
		if v > 1000000 || v < -1000000 {
			return 0, errors.New("expression out of range")
		}
	}
}

func (e *evaluator) unary() (int, error) {
	*e.budget--
	if *e.budget < 0 {
		return 0, errors.New("expressions too complex (more than " + itoa(MaxExprSteps) + " evaluation steps)")
	}
	e.skip()
	if e.pos >= len(e.s) {
		return 0, errors.New("missing value in expression")
	}
	ch := e.s[e.pos]
	switch {
	case ch == '-' || ch == '+':
		e.pos++
		v, err := e.unary()
		if ch == '-' {
			v = -v
		}
		return v, err
	case ch == '(':
		e.pos++
		v, err := e.expr()
		if err != nil {
			return 0, err
		}
		e.skip()
		if e.pos >= len(e.s) || e.s[e.pos] != ')' {
			return 0, errors.New("missing )")
		}
		e.pos++
		return v, nil
	case ch >= '0' && ch <= '9':
		v := 0
		for e.pos < len(e.s) && e.s[e.pos] >= '0' && e.s[e.pos] <= '9' {
			v = v*10 + int(e.s[e.pos]-'0')
			if v > 1000000 {
				return 0, errors.New("number too large")
			}
			e.pos++
		}
		return v, nil
	}
	start := e.pos
	for e.pos < len(e.s) {
		c := e.s[e.pos]
		if c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') {
			e.pos++
			continue
		}
		break
	}
	name := e.s[start:e.pos]
	if name == "" {
		return 0, errors.New("unexpected character in expression")
	}
	if v, ok := constant(name); ok {
		return v, nil
	}
	if l, ok := e.labels[name]; ok {
		return l - e.line, nil
	}
	if text, ok := e.equs[name]; ok {
		mk := name + "@" + itoa(e.line)
		if v, ok := e.memo[mk]; ok {
			return v, nil
		}
		sub := &evaluator{labels: e.labels, equs: e.equs, line: e.line, budget: e.budget, memo: e.memo, depth: e.depth + 1}
		v, err := sub.eval(text)
		if err == nil {
			e.memo[mk] = v
		}
		return v, err
	}
	return 0, errors.New("unknown label: " + name)
}

func hasWord(s, w string) bool {
	return len(s) > len(w) && s[:len(w)] == w && (s[len(w)] == ' ' || s[len(w)] == '\t')
}
