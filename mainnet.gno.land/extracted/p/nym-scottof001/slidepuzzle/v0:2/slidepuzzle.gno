// Package slidepuzzle implements a deterministic sliding-tile puzzle whose
// boards are derived from a seed and whose solutions are verified by replay.
//
// It is designed for on-chain "proof of play": a realm derives a board from
// data it controls (caller, nonce, block epoch...), hands it to the player,
// and later checks the submitted move sequence by replaying it. Because the
// board is regenerated from the seed at verification time, nothing has to be
// stored between the challenge and the solution.
//
// Tiles are numbered 1..n*n-1 and 0 is the empty cell. A board is solved when
// tiles are in ascending order with the empty cell last.
//
// Moves are encoded as a string of the letters U, D, L, R: the direction in
// which the EMPTY cell moves. "U" means the tile above the empty cell slides
// down into it.
//
// Used by gno.land/r/nym-scottof001/mintquest/v0.
package slidepuzzle

import (
	"crypto/sha256"
	"errors"
	"strconv"
	"strings"
)

const (
	MinSize  = 2
	MaxSize  = 5
	MinDepth = 1
	MaxDepth = 200
)

var (
	ErrInvalidSize  = errors.New("slidepuzzle: size must be between 2 and 5")
	ErrInvalidDepth = errors.New("slidepuzzle: depth must be between 1 and 200")
	ErrTooManyMoves = errors.New("slidepuzzle: too many moves")
	ErrIllegalMove  = errors.New("slidepuzzle: illegal move")
	ErrUnknownMove  = errors.New("slidepuzzle: unknown move, use U D L R")
	ErrNotSolved    = errors.New("slidepuzzle: board is not solved")
)

// Board is a value type: methods that change it return a new Board, so a
// stored Board can never be mutated through a copy.
type Board struct {
	size  int
	tiles []int
	empty int // index of the 0 tile
}

// Solved returns the goal board of the given size.
func Solved(size int) Board {
	if size < MinSize || size > MaxSize {
		panic(ErrInvalidSize)
	}
	n := size * size
	tiles := make([]int, n)
	for i := 0; i < n-1; i++ {
		tiles[i] = i + 1
	}
	tiles[n-1] = 0
	return Board{size: size, tiles: tiles, empty: n - 1}
}

// Generate derives a scrambled board from seed by walking `depth` random
// legal moves away from the solved board, never undoing the previous move.
// Every generated board is therefore solvable in at most `depth` moves.
// The result is never the solved board itself.
func Generate(seed []byte, size, depth int) Board {
	if depth < MinDepth || depth > MaxDepth {
		panic(ErrInvalidDepth)
	}
	b := Solved(size)
	r := newStream(seed)
	var last byte
	// The extra iterations only matter in the rare case where the walk ends
	// on the solved board (possible on 2x2): keep walking until it does not.
	for i := 0; i < depth || b.IsSolved(); i++ {
		opts := b.legalMoves(inverse(last))
		m := opts[int(r.next())%len(opts)]
		b = b.mustMove(m)
		last = m
	}
	return b
}

// Size returns the side length of the board.
func (b Board) Size() int { return b.size }

// Tiles returns a copy of the tiles in row-major order.
func (b Board) Tiles() []int {
	out := make([]int, len(b.tiles))
	copy(out, b.tiles)
	return out
}

// IsSolved reports whether the board is in the goal state.
func (b Board) IsSolved() bool {
	n := len(b.tiles)
	if n == 0 {
		return false
	}
	for i := 0; i < n-1; i++ {
		if b.tiles[i] != i+1 {
			return false
		}
	}
	return b.tiles[n-1] == 0
}

// Move returns the board after moving the empty cell in direction m.
func (b Board) Move(m byte) (Board, error) {
	target, err := b.target(m)
	if err != nil {
		return b, err
	}
	tiles := b.Tiles()
	tiles[b.empty], tiles[target] = tiles[target], tiles[b.empty]
	return Board{size: b.size, tiles: tiles, empty: target}, nil
}

// Apply replays a move sequence and returns the resulting board.
func (b Board) Apply(moves string) (Board, error) {
	cur := b
	for i := 0; i < len(moves); i++ {
		next, err := cur.Move(moves[i])
		if err != nil {
			return b, errors.New(err.Error() + " at position " + strconv.Itoa(i))
		}
		cur = next
	}
	return cur, nil
}

// Verify replays moves on b and returns nil only if they solve it using at
// most maxMoves moves.
func Verify(b Board, moves string, maxMoves int) error {
	if len(moves) > maxMoves {
		return ErrTooManyMoves
	}
	end, err := b.Apply(moves)
	if err != nil {
		return err
	}
	if !end.IsSolved() {
		return ErrNotSolved
	}
	return nil
}

// Encode returns the tiles as a comma separated list, e.g. "1,2,3,4,0,5,7,8,6".
func (b Board) Encode() string {
	parts := make([]string, len(b.tiles))
	for i, t := range b.tiles {
		parts[i] = strconv.Itoa(t)
	}
	return strings.Join(parts, ",")
}

// Markdown renders the board as a markdown table, with the empty cell shown
// as a blank. Meant for Render() output in gnoweb.
func (b Board) Markdown() string {
	var sb strings.Builder
	for r := 0; r < b.size; r++ {
		sb.WriteString("|")
		for c := 0; c < b.size; c++ {
			t := b.tiles[r*b.size+c]
			if t == 0 {
				sb.WriteString(" · |")
			} else {
				sb.WriteString(" **" + strconv.Itoa(t) + "** |")
			}
		}
		sb.WriteString("\n")
		if r == 0 {
			sb.WriteString("|")
			for c := 0; c < b.size; c++ {
				sb.WriteString(":-:|")
			}
			sb.WriteString("\n")
		}
	}
	return sb.String()
}

func (b Board) target(m byte) (int, error) {
	row, col := b.empty/b.size, b.empty%b.size
	switch m {
	case 'U':
		if row == 0 {
			return 0, ErrIllegalMove
		}
		return b.empty - b.size, nil
	case 'D':
		if row == b.size-1 {
			return 0, ErrIllegalMove
		}
		return b.empty + b.size, nil
	case 'L':
		if col == 0 {
			return 0, ErrIllegalMove
		}
		return b.empty - 1, nil
	case 'R':
		if col == b.size-1 {
			return 0, ErrIllegalMove
		}
		return b.empty + 1, nil
	}
	return 0, ErrUnknownMove
}

func (b Board) legalMoves(exclude byte) []byte {
	out := make([]byte, 0, 4)
	for _, m := range []byte{'U', 'D', 'L', 'R'} {
		if m == exclude {
			continue
		}
		if _, err := b.target(m); err == nil {
			out = append(out, m)
		}
	}
	return out
}

func (b Board) mustMove(m byte) Board {
	next, err := b.Move(m)
	if err != nil {
		panic(err)
	}
	return next
}

func inverse(m byte) byte {
	switch m {
	case 'U':
		return 'D'
	case 'D':
		return 'U'
	case 'L':
		return 'R'
	case 'R':
		return 'L'
	}
	return 0
}

// stream is a deterministic byte stream built by chaining SHA-256.
type stream struct {
	buf [32]byte
	pos int
}

func newStream(seed []byte) *stream {
	return &stream{buf: sha256.Sum256(seed)}
}

func (s *stream) next() byte {
	if s.pos == len(s.buf) {
		s.buf = sha256.Sum256(s.buf[:])
		s.pos = 0
	}
	v := s.buf[s.pos]
	s.pos++
	return v
}
