// Package liberties implements the rules engine for an area-scored,
// capture-based board game in the Go/Weiqi/Baduk family: place stones,
// surround and capture groups that run out of liberties, forbid suicide
// and simple-ko repetition, and score the finished board by area.
//
// The package has no dependency on gno.land, chain state, or any
// particular board size: it is a pure, deterministic rules engine that
// can be fully exercised with `gno test`. The realm in
// gno.land/r/.../liberties wraps it with matchmaking, turns, and
// rendering.
package liberties

import "errors"

// Color is the occupant of a single board cell.
type Color int

const (
	Empty Color = iota
	Black
	White
)

// Opponent returns the other playing color. Empty maps to Empty.
func (c Color) Opponent() Color {
	switch c {
	case Black:
		return White
	case White:
		return Black
	default:
		return Empty
	}
}

func (c Color) String() string {
	switch c {
	case Black:
		return "black"
	case White:
		return "white"
	default:
		return "empty"
	}
}

// Errors returned by Board.TryMove. Callers can compare with ==.
var (
	ErrOutOfBounds = errors.New("liberties: move is out of bounds")
	ErrOccupied    = errors.New("liberties: cell is already occupied")
	ErrSuicide     = errors.New("liberties: move is suicide")
)

// Board is a square grid of stones. The zero value is not usable;
// construct with NewBoard.
type Board struct {
	Size  int
	Cells []Color // row-major, length Size*Size
}

// NewBoard returns an empty board of the given size (board is size x size).
func NewBoard(size int) *Board {
	return &Board{
		Size:  size,
		Cells: make([]Color, size*size),
	}
}

func (b *Board) index(x, y int) int { return y*b.Size + x }

// InBounds reports whether (x, y) is a valid coordinate on the board.
func (b *Board) InBounds(x, y int) bool {
	return x >= 0 && x < b.Size && y >= 0 && y < b.Size
}

// At returns the color occupying (x, y). Panics if out of bounds, like a slice index.
func (b *Board) At(x, y int) Color {
	return b.Cells[b.index(x, y)]
}

func (b *Board) set(x, y int, c Color) {
	b.Cells[b.index(x, y)] = c
}

// Clone returns a deep copy of the board.
func (b *Board) Clone() *Board {
	cells := make([]Color, len(b.Cells))
	copy(cells, b.Cells)
	return &Board{Size: b.Size, Cells: cells}
}

// Equal reports whether two boards have the same size and cell contents.
// Used for simple-ko detection: a move is forbidden if it would recreate
// a previous board position.
func (b *Board) Equal(o *Board) bool {
	if o == nil || b.Size != o.Size || len(b.Cells) != len(o.Cells) {
		return false
	}
	for i := range b.Cells {
		if b.Cells[i] != o.Cells[i] {
			return false
		}
	}
	return true
}

// neighbors returns the orthogonal in-bounds neighbors of (x, y).
func (b *Board) neighbors(x, y int) [][2]int {
	var pts [][2]int
	if x > 0 {
		pts = append(pts, [2]int{x - 1, y})
	}
	if x < b.Size-1 {
		pts = append(pts, [2]int{x + 1, y})
	}
	if y > 0 {
		pts = append(pts, [2]int{x, y - 1})
	}
	if y < b.Size-1 {
		pts = append(pts, [2]int{x, y + 1})
	}
	return pts
}

// group flood-fills the connected same-color group containing (x, y) and
// returns every stone in it plus the number of distinct empty liberties
// bordering the group. (x, y) must not be Empty.
func (b *Board) group(x, y int) (stones [][2]int, liberties int) {
	color := b.At(x, y)
	visited := make(map[int]bool)
	libSeen := make(map[int]bool)
	stack := [][2]int{{x, y}}
	visited[b.index(x, y)] = true

	for len(stack) > 0 {
		p := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		stones = append(stones, p)

		for _, n := range b.neighbors(p[0], p[1]) {
			ni := b.index(n[0], n[1])
			switch b.At(n[0], n[1]) {
			case Empty:
				libSeen[ni] = true
			case color:
				if !visited[ni] {
					visited[ni] = true
					stack = append(stack, n)
				}
			}
		}
	}
	liberties = len(libSeen)
	return stones, liberties
}

// TryMove plays a stone of the given color at (x, y) on a *copy* of the
// board and returns the resulting board. The receiver is never mutated,
// so a rejected move (illegal) costs nothing to discard. captured is the
// number of opposing stones removed.
//
// Rules enforced: bounds, occupancy, captures of neighboring opponent
// groups that reach zero liberties, and suicide (a move that leaves the
// mover's own group with zero liberties after resolving captures is
// rejected). Ko (positional repetition) is a higher-level, game-history
// concern and is handled by Game, not Board, since it requires comparing
// across moves.
func (b *Board) TryMove(color Color, x, y int) (next *Board, captured int, err error) {
	if !b.InBounds(x, y) {
		return nil, 0, ErrOutOfBounds
	}
	if b.At(x, y) != Empty {
		return nil, 0, ErrOccupied
	}

	nb := b.Clone()
	nb.set(x, y, color)

	opp := color.Opponent()
	seen := make(map[int]bool)
	for _, n := range nb.neighbors(x, y) {
		ni := nb.index(n[0], n[1])
		if seen[ni] || nb.At(n[0], n[1]) != opp {
			continue
		}
		stones, libs := nb.group(n[0], n[1])
		for _, s := range stones {
			seen[nb.index(s[0], s[1])] = true
		}
		if libs == 0 {
			for _, s := range stones {
				nb.set(s[0], s[1], Empty)
			}
			captured += len(stones)
		}
	}

	_, ownLibs := nb.group(x, y)
	if ownLibs == 0 {
		return nil, 0, ErrSuicide
	}

	return nb, captured, nil
}

// AreaScore computes each side's score using area (Chinese-style) rules:
// stones on the board plus surrounded empty territory. An empty region
// counts as territory for a color only if every stone bordering it is
// that color; a region touching both colors (or no stones at all) is
// neutral (dame) and scores for neither side. komi is added to White's
// score to compensate for Black's first-move advantage.
func (b *Board) AreaScore(komi int) (blackScore, whiteScore int) {
	var blackStones, whiteStones int
	for _, c := range b.Cells {
		switch c {
		case Black:
			blackStones++
		case White:
			whiteStones++
		}
	}

	visited := make([]bool, len(b.Cells))
	var blackTerritory, whiteTerritory int

	for y := 0; y < b.Size; y++ {
		for x := 0; x < b.Size; x++ {
			start := b.index(x, y)
			if visited[start] || b.Cells[start] != Empty {
				continue
			}

			var region []int
			touchesBlack, touchesWhite := false, false
			stack := [][2]int{{x, y}}
			visited[start] = true

			for len(stack) > 0 {
				p := stack[len(stack)-1]
				stack = stack[:len(stack)-1]
				pi := b.index(p[0], p[1])
				region = append(region, pi)

				for _, n := range b.neighbors(p[0], p[1]) {
					ni := b.index(n[0], n[1])
					switch b.Cells[ni] {
					case Empty:
						if !visited[ni] {
							visited[ni] = true
							stack = append(stack, n)
						}
					case Black:
						touchesBlack = true
					case White:
						touchesWhite = true
					}
				}
			}

			switch {
			case touchesBlack && !touchesWhite:
				blackTerritory += len(region)
			case touchesWhite && !touchesBlack:
				whiteTerritory += len(region)
			}
		}
	}

	blackScore = blackStones + blackTerritory
	whiteScore = whiteStones + whiteTerritory + komi
	return blackScore, whiteScore
}
