// Package engine is Reckon's calculation core.
//
// It is pure: no chain access, no clock, no caller, no persistence beyond the
// Book it is handed. The realm owns the Book and the access rules; this package
// owns the formula language. Keeping it here means another realm can import the
// same math without copying it.
//
// The language is deliberately small. Values are int64. Text cells are labels,
// not operands: a formula that reads one gets #VALUE!. A range is expanded
// row-major and capped at MaxRange cells. A formula is capped at MaxInput bytes.
// Those caps are what keep a hostile sheet from turning a query into a gas bomb.
package engine

import (
	"errors"
	"strconv"
	"strings"
)

const (
	// minInt64 is the one dividend whose division by -1 would trap. The
	// evaluator wraps it instead; see the "/" case below.
	minInt64 = -1 << 63
	// maxInt64 bounds a numeric literal; larger literals are refused.
	maxInt64 = 1<<63 - 1

	// MaxCells is the most cells one Book may hold.
	MaxCells = 200
	// MaxInput is the longest formula or literal accepted for one cell.
	MaxInput = 512
	// MaxText is the longest text label accepted for one cell.
	MaxText = 200
	// MaxRange is the most cells a single range may expand to.
	MaxRange = 400
	// MaxDepth is the deepest formula recursion accepted.
	MaxDepth = 256
	// MaxRows and MaxCols bound the grid itself. A sheet that could address
	// ZZ99 would make every render walk tens of thousands of empty cells, so
	// the limits are part of the language, not just a display choice.
	MaxRows = 40
	MaxCols = 12
)

// Error tokens are stored in a cell and rendered as-is. They are values, not
// panics: a bad formula in one cell must not abort a whole sheet edit.
const (
	ErrRef   = "#REF!"
	ErrValue = "#VALUE!"
	ErrName  = "#NAME?"
	ErrDiv   = "#DIV/0!"
	ErrCycle = "#CYCLE!"
	ErrRange = "#RANGE!"
)

// CellView is a safe copy of one cell. The realm and clients only ever see
// this, never a *cell, so no caller can mutate a Book through a returned
// pointer.
type CellView struct {
	Ref    string
	Input  string
	Text   string
	IsText bool
	Value  int64
	Err    string
}

// cell is the internal record. row and col are cached so sorting and bounds
// never have to parse a ref twice.
type cell struct {
	ref     string
	row     int
	col     int
	input   string
	text    string
	isText  bool
	formula *node
	value   int64
	err     string
	done    bool
}

// Book is a set of cells. Its fields are unexported on purpose: the only way
// to change it is through Set or SetNumber, and the only way to read it is
// through Value, Get, Snapshot or Bounds.
type Book struct {
	cells []*cell
}

// New returns an empty Book.
func New() *Book { return &Book{} }

// Len is the number of stored cells.
func (b *Book) Len() int { return len(b.cells) }

// Set stores a literal, a text label, or a formula in ref.
//
// A leading '=' marks a formula. A plain integer is a number. Anything else is
// a text label. An empty input clears the cell. Invalid syntax is rejected
// before any state changes; formula evaluation errors are stored as tokens so
// the sheet still renders and the caller can see what is wrong.
func (b *Book) Set(ref, input string) error {
	ref = strings.ToUpper(strings.TrimSpace(ref))
	col, row, ok := splitRef(ref)
	if !ok {
		return errors.New("bad cell reference " + ref)
	}
	// Normalize so "A01" and "A1" are the same cell rather than two.
	ref = refName(col, row)
	input = strings.TrimSpace(input)
	if len(input) > MaxInput {
		return errors.New("input is longer than the 512 byte limit")
	}

	// Classify before touching state. A rejected call must leave the Book
	// exactly as it was.
	var formula *node
	var isText bool
	var text string
	var num int64

	if input == "" {
		// Clearing is a valid write; fall through to commit.
	} else if input[0] == '=' {
		n, err := parse(input[1:])
		if err != nil {
			return errors.New("formula: " + err.Error())
		}
		formula = n
	} else if v, ok := parseInt64(input); ok {
		num = v
	} else {
		if len(input) > MaxText {
			return errors.New("text is longer than the 200 byte limit")
		}
		isText = true
		text = input
	}

	idx := b.index(ref)
	if input == "" {
		if idx >= 0 {
			b.cells = append(b.cells[:idx], b.cells[idx+1:]...)
		}
		b.Recalc()
		return nil
	}

	var c *cell
	if idx >= 0 {
		c = b.cells[idx]
	} else {
		if len(b.cells) >= MaxCells {
			return errors.New("this book is full (200 cells)")
		}
		c = &cell{ref: ref, row: row, col: col}
		b.cells = append(b.cells, c)
		b.sortCells()
	}

	c.input = input
	c.text = text
	c.isText = isText
	c.formula = formula
	c.value = num
	c.err = ""
	c.done = false

	b.Recalc()
	return nil
}

// SetNumber writes a numeric value, which is how another realm feeds an
// external input into a model.
func (b *Book) SetNumber(ref string, v int64) error {
	return b.Set(ref, strconv.FormatInt(v, 10))
}

// Value reads a finished number. It returns false for a missing cell, a text
// cell, or a cell whose formula is in error. This is the function another
// realm uses to read a model's output.
func (b *Book) Value(ref string) (int64, bool) {
	c := b.find(strings.ToUpper(strings.TrimSpace(ref)))
	if c == nil || c.isText || c.err != "" {
		return 0, false
	}
	return c.value, true
}

// Get returns a copy of one cell.
func (b *Book) Get(ref string) (CellView, bool) {
	c := b.find(strings.ToUpper(strings.TrimSpace(ref)))
	if c == nil {
		return CellView{}, false
	}
	return viewOf(c), true
}

// Snapshot returns every cell, in row-major order, as values.
func (b *Book) Snapshot() []CellView {
	out := make([]CellView, 0, len(b.cells))
	for _, c := range b.cells {
		out = append(out, viewOf(c))
	}
	return out
}

// Bounds returns the used grid size, with a small minimum so an empty sheet
// still renders as a grid.
func (b *Book) Bounds() (rows, cols int) {
	for _, c := range b.cells {
		if c.row > rows {
			rows = c.row
		}
		if c.col+1 > cols {
			cols = c.col + 1
		}
	}
	if rows < 6 {
		rows = 6
	}
	if cols < 4 {
		cols = 4
	}
	return rows, cols
}

// Recalc evaluates every formula cell. Cached results make this linear after
// the first pass; the visiting set is what detects cycles.
func (b *Book) Recalc() {
	for _, c := range b.cells {
		c.err = ""
		c.done = false
	}
	visiting := map[string]bool{}
	for _, c := range b.cells {
		if c.formula != nil {
			b.evalCell(c, visiting)
		}
	}
}

func (b *Book) evalCell(c *cell, visiting map[string]bool) (int64, error) {
	if c.done {
		if c.err != "" {
			return 0, errors.New(c.err)
		}
		return c.value, nil
	}
	if visiting[c.ref] {
		return 0, errors.New(ErrCycle)
	}
	visiting[c.ref] = true
	v, err := b.eval(c.formula, visiting, 0)
	delete(visiting, c.ref)
	c.done = true
	if err != nil {
		c.err = err.Error()
		c.value = 0
		return 0, err
	}
	c.value = v
	c.err = ""
	return v, nil
}

func (b *Book) cellValue(ref string, visiting map[string]bool) (int64, error) {
	if _, _, ok := splitRef(ref); !ok {
		// A cell-like name outside A1:L40 is a reference error, not a reason
		// to reject the whole formula. The cell stores #REF!.
		return 0, errors.New(ErrRef)
	}
	c := b.find(ref)
	if c == nil {
		return 0, nil
	}
	if c.isText {
		return 0, errors.New(ErrValue)
	}
	if c.formula == nil {
		return c.value, nil
	}
	return b.evalCell(c, visiting)
}

// ---------------------------------------------------------------------------
// Evaluation
// ---------------------------------------------------------------------------

func (b *Book) eval(n *node, visiting map[string]bool, depth int) (int64, error) {
	if n == nil {
		return 0, errors.New(ErrValue)
	}
	if depth > MaxDepth {
		return 0, errors.New(ErrValue)
	}
	switch n.kind {
	case nNum:
		return n.num, nil
	case nRef:
		return b.cellValue(n.name, visiting)
	case nRange:
		return 0, errors.New(ErrValue)
	case nUnary:
		v, err := b.eval(n.a, visiting, depth+1)
		if err != nil {
			return 0, err
		}
		if n.op == "-" {
			return -v, nil
		}
		return v, nil
	case nBinary:
		l, err := b.eval(n.a, visiting, depth+1)
		if err != nil {
			return 0, err
		}
		r, err := b.eval(n.b, visiting, depth+1)
		if err != nil {
			return 0, err
		}
		switch n.op {
		case "+":
			return l + r, nil
		case "-":
			return l - r, nil
		case "*":
			return l * r, nil
		case "/":
			if r == 0 {
				return 0, errors.New(ErrDiv)
			}
			if r == -1 && l == minInt64 {
				// The one division Go would trap on. Two's-complement wrap
				// keeps the "overflow wraps" rule instead of panicking a
				// render or a transaction.
				return l, nil
			}
			return l / r, nil
		case "%":
			if r == 0 {
				return 0, errors.New(ErrDiv)
			}
			if r == -1 && l == minInt64 {
				return 0, nil
			}
			return l % r, nil
		case "=":
			return boolInt(l == r), nil
		case "!=":
			return boolInt(l != r), nil
		case "<":
			return boolInt(l < r), nil
		case "<=":
			return boolInt(l <= r), nil
		case ">":
			return boolInt(l > r), nil
		case ">=":
			return boolInt(l >= r), nil
		}
	case nCall:
		return b.call(n, visiting, depth)
	}
	return 0, errors.New(ErrValue)
}

func (b *Book) call(n *node, visiting map[string]bool, depth int) (int64, error) {
	switch n.name {
	case "IF":
		if len(n.args) != 3 {
			return 0, errors.New(ErrName)
		}
		cond, err := b.eval(n.args[0], visiting, depth+1)
		if err != nil {
			return 0, err
		}
		if cond != 0 {
			return b.eval(n.args[1], visiting, depth+1)
		}
		return b.eval(n.args[2], visiting, depth+1)

	case "SUM", "AVG", "MIN", "MAX", "COUNT":
		vals, err := b.collect(n.args, visiting, depth)
		if err != nil {
			return 0, err
		}
		switch n.name {
		case "SUM":
			total := int64(0)
			for _, v := range vals {
				total += v
			}
			return total, nil
		case "COUNT":
			return int64(len(vals)), nil
		case "AVG":
			if len(vals) == 0 {
				return 0, errors.New(ErrDiv)
			}
			total := int64(0)
			for _, v := range vals {
				total += v
			}
			return total / int64(len(vals)), nil
		case "MIN":
			if len(vals) == 0 {
				return 0, nil
			}
			m := vals[0]
			for _, v := range vals[1:] {
				if v < m {
					m = v
				}
			}
			return m, nil
		case "MAX":
			if len(vals) == 0 {
				return 0, nil
			}
			m := vals[0]
			for _, v := range vals[1:] {
				if v > m {
					m = v
				}
			}
			return m, nil
		}

	case "ABS":
		if len(n.args) != 1 {
			return 0, errors.New(ErrName)
		}
		v, err := b.eval(n.args[0], visiting, depth+1)
		if err != nil {
			return 0, err
		}
		if v < 0 {
			return -v, nil
		}
		return v, nil
	}
	return 0, errors.New(ErrName)
}

// collect turns arguments into numbers. A range contributes its numeric,
// non-empty cells and skips labels; a direct expression is evaluated as one
// value, so a direct reference to a label is an error.
func (b *Book) collect(args []*node, visiting map[string]bool, depth int) ([]int64, error) {
	out := make([]int64, 0, len(args))
	for _, a := range args {
		if a != nil && a.kind == nRange {
			refs, err := expandRange(a.a.name, a.b.name)
			if err != nil {
				return nil, err
			}
			for _, ref := range refs {
				c := b.find(ref)
				if c == nil || c.isText {
					continue
				}
				v, err := b.cellValue(ref, visiting)
				if err != nil {
					return nil, err
				}
				out = append(out, v)
			}
			continue
		}
		v, err := b.eval(a, visiting, depth+1)
		if err != nil {
			return nil, err
		}
		out = append(out, v)
	}
	return out, nil
}

// ---------------------------------------------------------------------------
// Parser
//
// Recursive descent with the usual precedence: comparison < add < multiply <
// unary < primary. It accepts no strings, no absolute refs and no names other
// than the functions above. That is the whole language.
// ---------------------------------------------------------------------------

const (
	nNum = iota
	nRef
	nRange
	nUnary
	nBinary
	nCall
)

type node struct {
	kind int
	op   string
	num  int64
	name string
	a    *node
	b    *node
	args []*node
}

type parser struct {
	s string
	i int
}

func parse(s string) (*node, error) {
	p := &parser{s: s}
	n, err := p.expr()
	if err != nil {
		return nil, err
	}
	p.space()
	if p.i != len(p.s) {
		return nil, errors.New("unexpected text at byte " + strconv.Itoa(p.i))
	}
	return n, nil
}

func (p *parser) space() {
	for p.i < len(p.s) && (p.s[p.i] == ' ' || p.s[p.i] == '\t') {
		p.i++
	}
}

func (p *parser) peek() byte {
	p.space()
	if p.i >= len(p.s) {
		return 0
	}
	return p.s[p.i]
}

func (p *parser) has(s string) bool {
	p.space()
	if strings.HasPrefix(p.s[p.i:], s) {
		p.i += len(s)
		return true
	}
	return false
}

func (p *parser) expr() (*node, error) {
	left, err := p.add()
	if err != nil {
		return nil, err
	}
	for {
		op := ""
		switch {
		case p.has("!="):
			op = "!="
		case p.has("<>"):
			op = "!="
		case p.has("<="):
			op = "<="
		case p.has(">="):
			op = ">="
		case p.has("="):
			op = "="
		case p.has("<"):
			op = "<"
		case p.has(">"):
			op = ">"
		}
		if op == "" {
			return left, nil
		}
		right, err := p.add()
		if err != nil {
			return nil, err
		}
		left = &node{kind: nBinary, op: op, a: left, b: right}
	}
}

func (p *parser) add() (*node, error) {
	left, err := p.mul()
	if err != nil {
		return nil, err
	}
	for {
		c := p.peek()
		if c != '+' && c != '-' {
			return left, nil
		}
		p.i++
		right, err := p.mul()
		if err != nil {
			return nil, err
		}
		left = &node{kind: nBinary, op: string(c), a: left, b: right}
	}
}

func (p *parser) mul() (*node, error) {
	left, err := p.unary()
	if err != nil {
		return nil, err
	}
	for {
		c := p.peek()
		if c != '*' && c != '/' && c != '%' {
			return left, nil
		}
		p.i++
		right, err := p.unary()
		if err != nil {
			return nil, err
		}
		left = &node{kind: nBinary, op: string(c), a: left, b: right}
	}
}

func (p *parser) unary() (*node, error) {
	c := p.peek()
	if c == '-' || c == '+' {
		p.i++
		n, err := p.unary()
		if err != nil {
			return nil, err
		}
		return &node{kind: nUnary, op: string(c), a: n}, nil
	}
	return p.primary()
}

func (p *parser) primary() (*node, error) {
	c := p.peek()
	if c == '(' {
		p.i++
		n, err := p.expr()
		if err != nil {
			return nil, err
		}
		if p.peek() != ')' {
			return nil, errors.New("missing )")
		}
		p.i++
		return n, nil
	}
	if c >= '0' && c <= '9' {
		start := p.i
		for p.i < len(p.s) && p.s[p.i] >= '0' && p.s[p.i] <= '9' {
			p.i++
		}
		v, ok := parseInt64(p.s[start:p.i])
		if !ok {
			return nil, errors.New("bad number")
		}
		return &node{kind: nNum, num: v}, nil
	}
	if isAlpha(c) {
		start := p.i
		for p.i < len(p.s) && isAlnum(p.s[p.i]) {
			p.i++
		}
		ident := strings.ToUpper(p.s[start:p.i])
		if p.peek() == '(' {
			return p.call(ident)
		}
		if _, _, ok := splitRef(ident); !ok && !looksLikeRef(ident) {
			return nil, errors.New("unknown name " + ident)
		}
		first := &node{kind: nRef, name: ident}
		if p.peek() == ':' {
			p.i++
			if p.peek() == 0 || !isAlpha(p.peek()) {
				return nil, errors.New("missing end of range")
			}
			s2 := p.i
			for p.i < len(p.s) && isAlnum(p.s[p.i]) {
				p.i++
			}
			second := strings.ToUpper(p.s[s2:p.i])
			if !looksLikeRef(second) {
				return nil, errors.New("unknown name " + second)
			}
			return &node{kind: nRange, a: first, b: &node{kind: nRef, name: second}}, nil
		}
		return first, nil
	}
	if p.i >= len(p.s) {
		return nil, errors.New("formula ended early")
	}
	return nil, errors.New("unexpected character at byte " + strconv.Itoa(p.i))
}

func (p *parser) call(name string) (*node, error) {
	p.i++ // consume '('
	args := []*node{}
	if p.peek() == ')' {
		p.i++
		return &node{kind: nCall, name: name, args: args}, nil
	}
	for {
		a, err := p.expr()
		if err != nil {
			return nil, err
		}
		args = append(args, a)
		switch p.peek() {
		case ',':
			p.i++
		case ')':
			p.i++
			return &node{kind: nCall, name: name, args: args}, nil
		default:
			return nil, errors.New("expected , or ) in " + name)
		}
	}
}

// ---------------------------------------------------------------------------
// References and small helpers
// ---------------------------------------------------------------------------

// splitRef parses A1 through L40. Columns are 0-based; rows are 1-based.
func splitRef(s string) (col, row int, ok bool) {
	if len(s) < 2 || len(s) > 4 {
		return 0, 0, false
	}
	i := 0
	for i < len(s) && s[i] >= 'A' && s[i] <= 'Z' {
		i++
	}
	if i == 0 || i > 2 {
		return 0, 0, false
	}
	c := 0
	for j := 0; j < i; j++ {
		c = c*26 + int(s[j]-'A'+1)
	}
	if c < 1 || c > MaxCols {
		return 0, 0, false
	}
	col = c - 1
	if i >= len(s) {
		return 0, 0, false
	}
	for j := i; j < len(s); j++ {
		if s[j] < '0' || s[j] > '9' {
			return 0, 0, false
		}
	}
	r, ok := parseInt64(s[i:])
	if !ok || r < 1 || r > MaxRows {
		return 0, 0, false
	}
	return col, int(r), true
}

func refName(col, row int) string {
	const letters = "ABCDEFGHIJKL"
	if col < 0 || col >= len(letters) {
		return "? " + strconv.Itoa(row)
	}
	return letters[col:col+1] + strconv.Itoa(row)
}

func expandRange(a, b string) ([]string, error) {
	c1, r1, ok1 := splitRef(a)
	c2, r2, ok2 := splitRef(b)
	if !ok1 || !ok2 {
		return nil, errors.New(ErrRef)
	}
	if c1 > c2 {
		c1, c2 = c2, c1
	}
	if r1 > r2 {
		r1, r2 = r2, r1
	}
	total := (c2 - c1 + 1) * (r2 - r1 + 1)
	if total > MaxRange {
		return nil, errors.New(ErrRange)
	}
	out := make([]string, 0, total)
	for r := r1; r <= r2; r++ {
		for c := c1; c <= c2; c++ {
			out = append(out, refName(c, r))
		}
	}
	return out, nil
}

func (b *Book) find(ref string) *cell {
	ref = strings.ToUpper(strings.TrimSpace(ref))
	if col, row, ok := splitRef(ref); ok {
		ref = refName(col, row)
	}
	idx := b.index(ref)
	if idx < 0 {
		return nil
	}
	return b.cells[idx]
}

func (b *Book) index(ref string) int {
	for i, c := range b.cells {
		if c.ref == ref {
			return i
		}
	}
	return -1
}

// sortCells keeps cells in row-major order so snapshots and renders are
// deterministic without ever iterating a map.
func (b *Book) sortCells() {
	for i := 1; i < len(b.cells); i++ {
		for j := i; j > 0; j-- {
			a, c := b.cells[j-1], b.cells[j]
			if a.row < c.row || (a.row == c.row && a.col <= c.col) {
				break
			}
			b.cells[j-1], b.cells[j] = c, a
		}
	}
}

func viewOf(c *cell) CellView {
	return CellView{
		Ref:    c.ref,
		Input:  c.input,
		Text:   c.text,
		IsText: c.isText,
		Value:  c.value,
		Err:    c.err,
	}
}

func boolInt(v bool) int64 {
	if v {
		return 1
	}
	return 0
}

func isAlpha(c byte) bool {
	return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
}
func isAlnum(c byte) bool { return isAlpha(c) || (c >= '0' && c <= '9') }

// looksLikeRef reports whether s has the shape of a cell name, even if it is
// outside the grid. Such a name becomes #REF! at evaluation instead of a parse
// error, which is how a reader distinguishes "outside the sheet" from "not a
// name at all".
func looksLikeRef(s string) bool {
	i := 0
	for i < len(s) && isAlpha(s[i]) {
		i++
	}
	if i == 0 || i == len(s) || i > 3 {
		return false
	}
	for j := i; j < len(s); j++ {
		if s[j] < '0' || s[j] > '9' {
			return false
		}
	}
	return true
}

// parseInt64 parses an optional sign and decimal digits. It is deliberately
// smaller than strconv so the accepted grammar is obvious.
func parseInt64(s string) (int64, bool) {
	if s == "" {
		return 0, false
	}
	neg := false
	i := 0
	if s[0] == '-' {
		neg = true
		i++
	} else if s[0] == '+' {
		i++
	}
	if i >= len(s) {
		return 0, false
	}
	var n int64
	for ; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
		d := int64(s[i] - '0')
		// Reject a literal that would not fit rather than wrapping it into a
		// plausible-looking negative. Arithmetic still wraps; a typo in a
		// constant should be a refused write, not a silent one.
		if n > (maxInt64-d)/10 {
			return 0, false
		}
		n = n*10 + d
	}
	if neg {
		n = -n
	}
	return n, true
}
