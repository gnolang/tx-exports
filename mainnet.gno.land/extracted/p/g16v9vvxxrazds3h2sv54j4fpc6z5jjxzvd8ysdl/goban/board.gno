// Package goban implements the rules, scoring, SGF serialization, and SVG
// rendering for the board game Go (weiqi / baduk) on 9x9, 13x13, and 19x19
// boards. It is pure and stateless, designed to be imported by any realm.
package goban

import "errors"

// Stone represents the state of a board intersection.
type Stone uint8

const (
	Empty Stone = 0
	Black Stone = 1
	White Stone = 2
)

// Opponent returns the opposite stone color, or Empty if s is Empty.
func (s Stone) Opponent() Stone {
	switch s {
	case Black:
		return White
	case White:
		return Black
	default:
		return Empty
	}
}

// String returns a human-readable stone color name.
func (s Stone) String() string {
	switch s {
	case Black:
		return "Black"
	case White:
		return "White"
	default:
		return "Empty"
	}
}

// Char returns the single-character symbol for SGF and text views.
func (s Stone) Char() string {
	switch s {
	case Black:
		return "B"
	case White:
		return "W"
	default:
		return "."
	}
}

// Point represents a zero-indexed (X=col, Y=row) intersection on the board.
// (0, 0) is the top-left corner (e.g. A9 on 9x9, A19 on 19x19).
type Point struct {
	X int
	Y int
}

// NoPoint represents an absent point (such as a pass or inactive ko).
var NoPoint = Point{X: -1, Y: -1}

// IsValid reports whether p lies within a board of the given size.
func (p Point) IsValid(size int) bool {
	return p.X >= 0 && p.X < size && p.Y >= 0 && p.Y < size
}

// Move records a single ply in a game.
type Move struct {
	Color Stone
	Point Point
	Pass  bool
}

var (
	ErrInvalidSize      = errors.New("goban: board size must be 9, 13, or 19")
	ErrGameOver         = errors.New("goban: game already ended after two consecutive passes")
	ErrOutOfBounds      = errors.New("goban: point out of bounds")
	ErrOccupied         = errors.New("goban: intersection is already occupied")
	ErrSimpleKo         = errors.New("goban: move violates simple ko rule")
	ErrSuicide          = errors.New("goban: suicidal move is illegal")
	ErrSuperko          = errors.New("goban: move violates positional superko rule")
	ErrInvalidTurn      = errors.New("goban: turn must be Black or White")
	ErrInvalidDeadStone = errors.New("goban: dead-stone coordinate is invalid or empty")
)

const maxCells = 19 * 19

var (
	zobristTable [maxCells * 2]uint64
	neighborsDX  = [4]int{1, -1, 0, 0}
	neighborsDY  = [4]int{0, 0, 1, -1}
)

func init() {
	// Deterministic SplitMix64 table for Zobrist hashing.
	seed := uint64(0x9e3779b97f4a7c15)
	for i := 0; i < len(zobristTable); i++ {
		seed += 0x9e3779b97f4a7c15
		z := seed
		z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9
		z = (z ^ (z >> 27)) * 0x94d049bb133111eb
		zobristTable[i] = z ^ (z >> 31)
	}
}

func zobristKey(idx int, s Stone) uint64 {
	if s == Black {
		return zobristTable[idx*2]
	}
	if s == White {
		return zobristTable[idx*2+1]
	}
	return 0
}

// Board holds the complete deterministic state of a Go game.
type Board struct {
	Size          int
	Grid          []Stone
	Turn          Stone
	BlackCaptures int // number of White stones captured by Black
	WhiteCaptures int // number of Black stones captured by White
	LastMove      Move
	HasLastMove   bool
	KoPoint       Point
	PassCount     int
	Hash          uint64
	SeenHashes    map[uint64]bool
	Moves         []Move
	SetupBlack    []Point
	SetupWhite    []Point
	InitialTurn   Stone
}

// IsSupportedSize reports whether size is 9, 13, or 19.
func IsSupportedSize(size int) bool {
	return size == 9 || size == 13 || size == 19
}

// NewBoard creates a new empty Go board of size 9, 13, or 19 with Black to move.
func NewBoard(size int) (*Board, error) {
	if !IsSupportedSize(size) {
		return nil, ErrInvalidSize
	}
	seen := make(map[uint64]bool)
	seen[0] = true
	return &Board{
		Size:        size,
		Grid:        make([]Stone, size*size),
		Turn:        Black,
		InitialTurn: Black,
		KoPoint:     NoPoint,
		SeenHashes:  seen,
	}, nil
}

// NewBoardWithSetup creates a board pre-populated with setup/handicap stones.
// Captures are not performed during setup; any setup stones overlapping or out of
// bounds return an error.
func NewBoardWithSetup(size int, black, white []Point, turn Stone) (*Board, error) {
	if !IsSupportedSize(size) {
		return nil, ErrInvalidSize
	}
	if turn != Black && turn != White {
		return nil, ErrInvalidTurn
	}
	b := &Board{
		Size:        size,
		Grid:        make([]Stone, size*size),
		Turn:        turn,
		InitialTurn: turn,
		KoPoint:     NoPoint,
		SeenHashes:  make(map[uint64]bool),
	}
	for _, p := range black {
		if !p.IsValid(size) {
			return nil, ErrOutOfBounds
		}
		idx := p.Y*size + p.X
		if b.Grid[idx] != Empty {
			return nil, ErrOccupied
		}
		b.Grid[idx] = Black
		b.Hash ^= zobristKey(idx, Black)
		b.SetupBlack = append(b.SetupBlack, p)
	}
	for _, p := range white {
		if !p.IsValid(size) {
			return nil, ErrOutOfBounds
		}
		idx := p.Y*size + p.X
		if b.Grid[idx] != Empty {
			return nil, ErrOccupied
		}
		b.Grid[idx] = White
		b.Hash ^= zobristKey(idx, White)
		b.SetupWhite = append(b.SetupWhite, p)
	}
	b.SeenHashes[b.Hash] = true
	return b, nil
}

// Clone returns an independent deep copy of the board.
func (b *Board) Clone() *Board {
	grid := make([]Stone, len(b.Grid))
	copy(grid, b.Grid)

	seen := make(map[uint64]bool, len(b.SeenHashes))
	for k, v := range b.SeenHashes {
		seen[k] = v
	}

	moves := make([]Move, len(b.Moves))
	copy(moves, b.Moves)

	sb := make([]Point, len(b.SetupBlack))
	copy(sb, b.SetupBlack)

	sw := make([]Point, len(b.SetupWhite))
	copy(sw, b.SetupWhite)

	return &Board{
		Size:          b.Size,
		Grid:          grid,
		Turn:          b.Turn,
		BlackCaptures: b.BlackCaptures,
		WhiteCaptures: b.WhiteCaptures,
		LastMove:      b.LastMove,
		HasLastMove:   b.HasLastMove,
		KoPoint:       b.KoPoint,
		PassCount:     b.PassCount,
		Hash:          b.Hash,
		SeenHashes:    seen,
		Moves:         moves,
		SetupBlack:    sb,
		SetupWhite:    sw,
		InitialTurn:   b.InitialTurn,
	}
}

// InBounds reports whether (x, y) is within the board.
func (b *Board) InBounds(x, y int) bool {
	return x >= 0 && x < b.Size && y >= 0 && y < b.Size
}

// At returns the stone at (x, y), or Empty if out of bounds.
func (b *Board) At(x, y int) Stone {
	if !b.InBounds(x, y) {
		return Empty
	}
	return b.Grid[y*b.Size+x]
}

// IsOver reports whether two consecutive passes have ended the game.
func (b *Board) IsOver() bool {
	return b.PassCount >= 2
}

// MoveCount returns the number of plies played so far.
func (b *Board) MoveCount() int {
	return len(b.Moves)
}

// GroupAndLiberties returns all connected stones of the group at (x, y) and all
// distinct empty liberties adjacent to that group.
func (b *Board) GroupAndLiberties(x, y int) ([]Point, []Point) {
	color := b.At(x, y)
	if color == Empty {
		return nil, nil
	}

	n := b.Size * b.Size
	visited := make([]bool, n)
	libSeen := make([]bool, n)
	queue := make([]Point, 0, 16)
	group := make([]Point, 0, 16)
	libs := make([]Point, 0, 16)

	startIdx := y*b.Size + x
	visited[startIdx] = true
	queue = append(queue, Point{X: x, Y: y})

	for head := 0; head < len(queue); head++ {
		pt := queue[head]
		group = append(group, pt)

		for d := 0; d < 4; d++ {
			nx := pt.X + neighborsDX[d]
			ny := pt.Y + neighborsDY[d]
			if !b.InBounds(nx, ny) {
				continue
			}
			nidx := ny*b.Size + nx
			ns := b.Grid[nidx]
			if ns == Empty {
				if !libSeen[nidx] {
					libSeen[nidx] = true
					libs = append(libs, Point{X: nx, Y: ny})
				}
			} else if ns == color && !visited[nidx] {
				visited[nidx] = true
				queue = append(queue, Point{X: nx, Y: ny})
			}
		}
	}
	return group, libs
}

// place puts the current player's stone at (x, y) and removes captured groups,
// enforcing bounds, occupancy, simple ko, suicide, and positional superko. On any
// error the grid is restored. On success the grid is updated but nothing else is
// committed; the caller decides whether to record the move.
func (b *Board) place(x, y int) (captured []Point, newHash uint64, ownGroup, ownLibs []Point, err error) {
	if b.IsOver() {
		return nil, 0, nil, nil, ErrGameOver
	}
	if !b.InBounds(x, y) {
		return nil, 0, nil, nil, ErrOutOfBounds
	}
	idx := y*b.Size + x
	if b.Grid[idx] != Empty {
		return nil, 0, nil, nil, ErrOccupied
	}
	if b.KoPoint.X == x && b.KoPoint.Y == y {
		return nil, 0, nil, nil, ErrSimpleKo
	}

	color := b.Turn
	opp := color.Opponent()

	// Tentatively place the stone and update Zobrist hash.
	b.Grid[idx] = color
	newHash = b.Hash ^ zobristKey(idx, color)

	// Remove adjacent opponent groups left without liberties.
	checked := make([]bool, b.Size*b.Size)
	for d := 0; d < 4; d++ {
		nx := x + neighborsDX[d]
		ny := y + neighborsDY[d]
		if !b.InBounds(nx, ny) {
			continue
		}
		nidx := ny*b.Size + nx
		if checked[nidx] || b.Grid[nidx] != opp {
			continue
		}
		grp, libs := b.GroupAndLiberties(nx, ny)
		for _, gp := range grp {
			checked[gp.Y*b.Size+gp.X] = true
		}
		if len(libs) == 0 {
			for _, gp := range grp {
				gidx := gp.Y*b.Size + gp.X
				b.Grid[gidx] = Empty
				newHash ^= zobristKey(gidx, opp)
				captured = append(captured, gp)
			}
		}
	}

	revert := func() {
		b.Grid[idx] = Empty
		for _, cp := range captured {
			b.Grid[cp.Y*b.Size+cp.X] = opp
		}
	}

	// Suicide check: the played stone's group must keep at least one liberty.
	ownGroup, ownLibs = b.GroupAndLiberties(x, y)
	if len(ownLibs) == 0 {
		revert()
		return nil, 0, nil, nil, ErrSuicide
	}

	// Positional superko: the resulting board configuration cannot repeat.
	if b.SeenHashes[newHash] {
		revert()
		return nil, 0, nil, nil, ErrSuperko
	}
	return captured, newHash, ownGroup, ownLibs, nil
}

// Play places a stone for the current player at (x, y), applying capture,
// simple ko, suicide, and positional superko rules.
func (b *Board) Play(x, y int) ([]Point, error) {
	captured, newHash, ownGroup, ownLibs, err := b.place(x, y)
	if err != nil {
		return nil, err
	}
	color := b.Turn

	b.Hash = newHash
	b.SeenHashes[newHash] = true
	if color == Black {
		b.BlackCaptures += len(captured)
	} else {
		b.WhiteCaptures += len(captured)
	}

	// Simple ko detection: single stone played, single stone captured, played
	// group is a single stone with exactly one liberty (the captured point).
	if len(captured) == 1 && len(ownGroup) == 1 && len(ownLibs) == 1 {
		b.KoPoint = captured[0]
	} else {
		b.KoPoint = NoPoint
	}

	mv := Move{Color: color, Point: Point{X: x, Y: y}}
	b.LastMove = mv
	b.HasLastMove = true
	b.Moves = append(b.Moves, mv)
	b.PassCount = 0
	b.Turn = color.Opponent()
	return captured, nil
}

// Pass passes the current player's turn. Two consecutive passes end the game.
func (b *Board) Pass() error {
	if b.IsOver() {
		return ErrGameOver
	}
	color := b.Turn
	mv := Move{Color: color, Point: NoPoint, Pass: true}
	b.LastMove = mv
	b.HasLastMove = true
	b.Moves = append(b.Moves, mv)
	b.PassCount++
	b.KoPoint = NoPoint
	b.Turn = color.Opponent()
	return nil
}

// PlayCoord parses a Go coordinate (e.g. "D4" or "PASS") and plays it.
func (b *Board) PlayCoord(coord string) ([]Point, error) {
	p, isPass, err := ParseCoordOrPass(coord, b.Size)
	if err != nil {
		return nil, err
	}
	if isPass {
		return nil, b.Pass()
	}
	return b.Play(p.X, p.Y)
}

// LegalMoves returns all currently legal stone placements on the board.
func (b *Board) LegalMoves() []Point {
	if b.IsOver() {
		return nil
	}
	var res []Point
	for y := 0; y < b.Size; y++ {
		for x := 0; x < b.Size; x++ {
			if b.IsLegal(x, y) {
				res = append(res, Point{X: x, Y: y})
			}
		}
	}
	return res
}

// IsLegal reports whether playing at (x, y) for the current turn is legal
// without mutating the board. It works on a copy of the grid only; the history
// of seen positions is read, never written, so the check stays cheap.
func (b *Board) IsLegal(x, y int) bool {
	if b.IsOver() || !b.InBounds(x, y) {
		return false
	}
	grid := make([]Stone, len(b.Grid))
	copy(grid, b.Grid)
	scratch := &Board{
		Size:       b.Size,
		Grid:       grid,
		Turn:       b.Turn,
		KoPoint:    b.KoPoint,
		PassCount:  b.PassCount,
		Hash:       b.Hash,
		SeenHashes: b.SeenHashes,
	}
	_, _, _, _, err := scratch.place(x, y)
	return err == nil
}
