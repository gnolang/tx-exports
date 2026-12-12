// Package goban is a deterministic rules engine for the game of Go
// (baduk / weiqi), written in Gno so that any realm can host games.
//
// It implements stone placement, captures, suicide prevention,
// positional superko, passing, dead-stone agreement and area
// (Chinese-style) scoring, plus SGF export. It holds no global state.
package goban

import (
	"strconv"
	"strings"
)

// Color of a point on the board.
type Color uint8

const (
	Empty Color = 0
	Black Color = 1
	White Color = 2
)

// Opponent returns the other player's color.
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

// Short returns the SGF letter for the color ("B"/"W").
func (c Color) Short() string {
	switch c {
	case Black:
		return "B"
	case White:
		return "W"
	}
	return ""
}

// ParseColor accepts "black"/"b" and "white"/"w" (case-insensitive).
func ParseColor(s string) (Color, bool) {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "black", "b":
		return Black, true
	case "white", "w":
		return White, true
	}
	return Empty, false
}

// Board is a square Go board. Points are addressed by index y*Size+x,
// with (0,0) at the top-left corner.
type Board struct {
	Size   int
	Points []Color
}

// ValidSize reports whether a board size is supported.
func ValidSize(size int) bool {
	return size == 9 || size == 13 || size == 19
}

// NewBoard returns an empty board. It panics on unsupported sizes.
func NewBoard(size int) *Board {
	if !ValidSize(size) {
		panic("goban: board size must be 9, 13 or 19")
	}
	return &Board{Size: size, Points: make([]Color, size*size)}
}

// Clone returns a deep copy of the board.
func (b *Board) Clone() *Board {
	pts := make([]Color, len(b.Points))
	copy(pts, b.Points)
	return &Board{Size: b.Size, Points: pts}
}

// InBounds reports whether (x, y) lies on the board.
func (b *Board) InBounds(x, y int) bool {
	return x >= 0 && y >= 0 && x < b.Size && y < b.Size
}

// At returns the color at (x, y).
func (b *Board) At(x, y int) Color {
	return b.Points[y*b.Size+x]
}

func (b *Board) neighbors(i int) []int {
	n := b.Size
	x, y := i%n, i/n
	out := make([]int, 0, 4)
	if x > 0 {
		out = append(out, i-1)
	}
	if x < n-1 {
		out = append(out, i+1)
	}
	if y > 0 {
		out = append(out, i-n)
	}
	if y < n-1 {
		out = append(out, i+n)
	}
	return out
}

// group returns the stones connected to index i and their liberty count.
func (b *Board) group(i int) ([]int, int) {
	c := b.Points[i]
	if c == Empty {
		return nil, 0
	}
	seen := make([]bool, len(b.Points))
	libSeen := make([]bool, len(b.Points))
	stack := []int{i}
	seen[i] = true
	stones := []int{}
	libs := 0
	for len(stack) > 0 {
		cur := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		stones = append(stones, cur)
		for _, nb := range b.neighbors(cur) {
			switch b.Points[nb] {
			case Empty:
				if !libSeen[nb] {
					libSeen[nb] = true
					libs++
				}
			case c:
				if !seen[nb] {
					seen[nb] = true
					stack = append(stack, nb)
				}
			}
		}
	}
	return stones, libs
}

// Group returns the indices of the stones connected to (x, y).
func (b *Board) Group(x, y int) []int {
	stones, _ := b.group(y*b.Size + x)
	return stones
}

// Liberties returns the liberty count of the group at (x, y).
func (b *Board) Liberties(x, y int) int {
	_, libs := b.group(y*b.Size + x)
	return libs
}

// Place puts a stone of color c at (x, y), removes captured opponent
// stones and returns how many were captured. It rejects occupied points
// and suicide. It does not check ko; see Game.
func (b *Board) Place(x, y int, c Color) (int, error) {
	if c != Black && c != White {
		return 0, ErrBadColor
	}
	if !b.InBounds(x, y) {
		return 0, ErrOffBoard
	}
	i := y*b.Size + x
	if b.Points[i] != Empty {
		return 0, ErrOccupied
	}
	b.Points[i] = c
	captured := 0
	opp := c.Opponent()
	for _, nb := range b.neighbors(i) {
		if b.Points[nb] != opp {
			continue
		}
		stones, libs := b.group(nb)
		if libs == 0 {
			for _, s := range stones {
				b.Points[s] = Empty
			}
			captured += len(stones)
		}
	}
	if captured == 0 {
		if _, libs := b.group(i); libs == 0 {
			b.Points[i] = Empty
			return 0, ErrSuicide
		}
	}
	return captured, nil
}

// Hash returns a 64-bit FNV-1a fingerprint of the position.
func (b *Board) Hash() uint64 {
	var h uint64 = 14695981039346656037
	for _, p := range b.Points {
		h ^= uint64(p) + 1
		h *= 1099511628211
	}
	return h
}

// Count returns the number of stones of color c on the board.
func (b *Board) Count(c Color) int {
	n := 0
	for _, p := range b.Points {
		if p == c {
			n++
		}
	}
	return n
}

// columnLetters skips "I" per Go convention.
const columnLetters = "ABCDEFGHJKLMNOPQRST"

// Coord formats (x, y) in human notation, e.g. "D4". Row 1 is the bottom.
func (b *Board) Coord(x, y int) string {
	return string(columnLetters[x]) + strconv.Itoa(b.Size-y)
}

// ParseCoord parses human notation like "D4" or "q16" into (x, y).
func (b *Board) ParseCoord(s string) (int, int, error) {
	s = strings.ToUpper(strings.TrimSpace(s))
	if len(s) < 2 || len(s) > 3 {
		return 0, 0, ErrBadCoord
	}
	x := strings.IndexByte(columnLetters, s[0])
	row, err := strconv.Atoi(s[1:])
	if x < 0 || err != nil {
		return 0, 0, ErrBadCoord
	}
	y := b.Size - row
	if !b.InBounds(x, y) {
		return 0, 0, ErrOffBoard
	}
	return x, y, nil
}

// String renders the board as ASCII, useful in tests and logs.
func (b *Board) String() string {
	var sb strings.Builder
	for y := 0; y < b.Size; y++ {
		for x := 0; x < b.Size; x++ {
			switch b.At(x, y) {
			case Black:
				sb.WriteByte('X')
			case White:
				sb.WriteByte('O')
			default:
				sb.WriteByte('.')
			}
		}
		sb.WriteByte('\n')
	}
	return sb.String()
}
