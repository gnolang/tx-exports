// Package goban implements the rules of Go (baduk, weiqi): captures, the ban
// on suicide, simple ko, passes and area scoring. It holds no global state, so
// any realm can import it and keep its games in its own storage.
//
// Coordinates: x is the column and y the row, both from 0, with (0, 0) the
// top-left corner. Vertex strings ("D4") use the usual Go notation: columns
// A-T without I, rows counted from the bottom.
package goban

import "errors"

// Color is the content of a point.
type Color uint8

const (
	Empty Color = iota
	Black
	White
)

// Opponent returns the other player's colour (Empty for Empty).
func (c Color) Opponent() Color {
	switch c {
	case Black:
		return White
	case White:
		return Black
	}
	return Empty
}

func (c Color) String() string {
	switch c {
	case Black:
		return "black"
	case White:
		return "white"
	}
	return "empty"
}

// Move is one entry of the game record.
type Move struct {
	X, Y  int
	Pass  bool
	Color Color
}

var (
	ErrSize     = errors.New("goban: board size must be 9, 13 or 19")
	ErrOffBoard = errors.New("goban: point is off the board")
	ErrOccupied = errors.New("goban: point is occupied")
	ErrSuicide  = errors.New("goban: suicide is not allowed")
	ErrKo       = errors.New("goban: ko, play elsewhere first")
	ErrSetup    = errors.New("goban: setup stones only before the first move")
)

const passByte = 255

// Game is a board plus the state the rules need. The zero value is not usable;
// call NewGame.
type Game struct {
	size   int
	komi   int // half points
	cells  []Color
	toMove Color
	ko     int // point the side to move may not play (simple ko), -1 if none
	passes int
	caps   [3]int // stones captured BY each colour
	record []byte // 2 bytes per move (x, y; 255, 255 for a pass): one stored object, not one per move
	setup  []Move // handicap or puzzle stones placed before play
}

// NewGame starts an empty board. komiHalves is komi in half points (13 = 6.5).
func NewGame(size int, komiHalves int) (*Game, error) {
	if size != 9 && size != 13 && size != 19 {
		return nil, ErrSize
	}
	return &Game{size: size, komi: komiHalves, cells: make([]Color, size*size), toMove: Black, ko: -1}, nil
}

func (g *Game) Size() int       { return g.size }
func (g *Game) KomiHalves() int { return g.komi }
func (g *Game) ToMove() Color   { return g.toMove }
func (g *Game) Captures(c Color) int {
	if c != Black && c != White {
		return 0
	}
	return g.caps[c]
}
func (g *Game) ConsecutivePasses() int { return g.passes }

// Moves returns a copy of the game record.
func (g *Game) Moves() []Move {
	out := make([]Move, len(g.record)/2)
	for i := range out {
		c := Black // play alternates strictly from Black; Setup never changes the turn
		if i%2 == 1 {
			c = White
		}
		x, y := g.record[2*i], g.record[2*i+1]
		if x == passByte {
			out[i] = Move{Pass: true, Color: c}
		} else {
			out[i] = Move{X: int(x), Y: int(y), Color: c}
		}
	}
	return out
}

// At returns the colour at (x, y), or Empty when off the board.
func (g *Game) At(x, y int) Color {
	if !g.on(x, y) {
		return Empty
	}
	return g.cells[y*g.size+x]
}

// Setup places a stone without move rules (puzzle or handicap positions).
// Only allowed before the first move; it never captures.
func (g *Game) Setup(x, y int, c Color) error {
	if len(g.record) > 0 {
		return ErrSetup
	}
	if !g.on(x, y) {
		return ErrOffBoard
	}
	if c != Black && c != White {
		return ErrSetup
	}
	if g.cells[y*g.size+x] != Empty {
		return ErrOccupied
	}
	g.cells[y*g.size+x] = c
	g.setup = append(g.setup, Move{X: x, Y: y, Color: c})
	return nil
}

// Play puts a stone of the side to move at (x, y), removes opponent groups
// left without liberties, and returns how many stones it captured.
func (g *Game) Play(x, y int) (captured int, err error) {
	if !g.on(x, y) {
		return 0, ErrOffBoard
	}
	p := y*g.size + x
	if g.cells[p] != Empty {
		return 0, ErrOccupied
	}
	if p == g.ko {
		return 0, ErrKo
	}
	c := g.toMove
	g.cells[p] = c
	lastCaptured := -1
	for _, n := range g.neighbors(p) {
		if g.cells[n] != c.Opponent() {
			continue
		}
		stones, libs := g.group(n)
		if libs > 0 {
			continue
		}
		for _, s := range stones {
			g.cells[s] = Empty
		}
		captured += len(stones)
		lastCaptured = stones[0]
	}
	own, libs := g.group(p)
	if libs == 0 { // nothing was captured, or the captured point would be a liberty
		g.cells[p] = Empty
		return 0, ErrSuicide
	}
	g.ko = -1
	if captured == 1 && len(own) == 1 && libs == 1 {
		g.ko = lastCaptured // the opponent may not retake at once
	}
	g.caps[c] += captured
	g.record = append(g.record, byte(x), byte(y))
	g.passes = 0
	g.toMove = c.Opponent()
	return captured, nil
}

// Pass hands the turn to the opponent.
func (g *Game) Pass() error {
	g.record = append(g.record, passByte, passByte)
	g.passes++
	g.ko = -1
	g.toMove = g.toMove.Opponent()
	return nil
}

// ResetPasses sets the pass count back to zero, for a game that resumes after
// the players stopped to score: two new passes are needed to stop again.
func (g *Game) ResetPasses() { g.passes = 0 }

// Group returns the points of the connected group at (x, y); nil if empty.
func (g *Game) Group(x, y int) [][2]int {
	if g.At(x, y) == Empty {
		return nil
	}
	stones, _ := g.group(y*g.size + x)
	out := make([][2]int, len(stones))
	for i, s := range stones {
		out[i] = [2]int{s % g.size, s / g.size}
	}
	return out
}

// Liberties returns the number of liberties of the group at (x, y), 0 if empty.
func (g *Game) Liberties(x, y int) int {
	if g.At(x, y) == Empty {
		return 0
	}
	_, libs := g.group(y*g.size + x)
	return libs
}

func (g *Game) on(x, y int) bool { return x >= 0 && y >= 0 && x < g.size && y < g.size }

func (g *Game) neighbors(p int) []int {
	x, y := p%g.size, p/g.size
	out := make([]int, 0, 4)
	if x > 0 {
		out = append(out, p-1)
	}
	if x < g.size-1 {
		out = append(out, p+1)
	}
	if y > 0 {
		out = append(out, p-g.size)
	}
	if y < g.size-1 {
		out = append(out, p+g.size)
	}
	return out
}

// group flood-fills the group at p and counts its distinct liberties.
func (g *Game) group(p int) (stones []int, libs int) {
	c := g.cells[p]
	seen := make([]bool, len(g.cells))
	seen[p] = true
	stack := []int{p}
	for len(stack) > 0 {
		q := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		stones = append(stones, q)
		for _, n := range g.neighbors(q) {
			if seen[n] {
				continue
			}
			switch g.cells[n] {
			case Empty:
				seen[n] = true
				libs++
			case c:
				seen[n] = true
				stack = append(stack, n)
			}
		}
	}
	return stones, libs
}
