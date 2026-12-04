// Package cube is a deterministic 3x3x3 Rubik's cube model for Gno.
//
// State is a 54-character facelet string in Kociemba order
// (U1..U9 R1..R9 F1..F9 D1..D9 L1..L9 B1..B9), so it can be fed
// straight into any standard solver. Moves use Singmaster notation
// (U R F D L B with optional ' or 2) and are counted in the
// half-turn metric (HTM): every token is one move.
package cube

import (
	"crypto/sha256"
	"strings"
)

// Solved is the solved facelet string.
const Solved = "UUUUUUUUURRRRRRRRRFFFFFFFFFDDDDDDDDDLLLLLLLLLBBBBBBBBB"

// MaxMoves bounds how long a move sequence may be, to bound gas.
const MaxMoves = 200

const faces = "URFDLB"

// perms[f][new] = old : the facelet that lands on index new after a
// clockwise quarter turn of face f. Generated from a 3D sticker model
// and cross-checked (R matches the Kociemba reference string, (R U R' U')x6
// is identity, R U has order 105). See tools/gen_tables.py.
var perms = map[string][54]int{
	"U": {6, 3, 0, 7, 4, 1, 8, 5, 2, 45, 46, 47, 12, 13, 14, 15, 16, 17, 9, 10, 11, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 18, 19, 20, 39, 40, 41, 42, 43, 44, 36, 37, 38, 48, 49, 50, 51, 52, 53},
	"R": {0, 1, 20, 3, 4, 23, 6, 7, 26, 15, 12, 9, 16, 13, 10, 17, 14, 11, 18, 19, 29, 21, 22, 32, 24, 25, 35, 27, 28, 51, 30, 31, 48, 33, 34, 45, 36, 37, 38, 39, 40, 41, 42, 43, 44, 8, 46, 47, 5, 49, 50, 2, 52, 53},
	"F": {0, 1, 2, 3, 4, 5, 44, 41, 38, 6, 10, 11, 7, 13, 14, 8, 16, 17, 24, 21, 18, 25, 22, 19, 26, 23, 20, 15, 12, 9, 30, 31, 32, 33, 34, 35, 36, 37, 27, 39, 40, 28, 42, 43, 29, 45, 46, 47, 48, 49, 50, 51, 52, 53},
	"D": {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 24, 25, 26, 18, 19, 20, 21, 22, 23, 42, 43, 44, 33, 30, 27, 34, 31, 28, 35, 32, 29, 36, 37, 38, 39, 40, 41, 51, 52, 53, 45, 46, 47, 48, 49, 50, 15, 16, 17},
	"L": {53, 1, 2, 50, 4, 5, 47, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 0, 19, 20, 3, 22, 23, 6, 25, 26, 18, 28, 29, 21, 31, 32, 24, 34, 35, 42, 39, 36, 43, 40, 37, 44, 41, 38, 45, 46, 33, 48, 49, 30, 51, 52, 27},
	"B": {11, 14, 17, 3, 4, 5, 6, 7, 8, 9, 10, 35, 12, 13, 34, 15, 16, 33, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 36, 39, 42, 2, 37, 38, 1, 40, 41, 0, 43, 44, 51, 48, 45, 52, 49, 46, 53, 50, 47},
}

// full[f*3+t-1] is the permutation for t clockwise quarter turns of face f,
// precomputed so every move (R, R2, R') costs a single pass.
var full [18][54]int

func init() {
	for fi := 0; fi < 6; fi++ {
		p := perms[string(faces[fi])]
		full[fi*3] = p
		for t := 1; t < 3; t++ {
			prev := full[fi*3+t-1]
			var q [54]int
			for i := 0; i < 54; i++ {
				q[i] = prev[p[i]]
			}
			full[fi*3+t] = q
		}
	}
}

func faceIndex(f byte) int {
	return strings.IndexByte(faces, f)
}

// Move is one parsed turn: a face and a number of clockwise quarter turns (1, 2 or 3).
type Move struct {
	Face  byte
	Turns int
}

// String returns the move in Singmaster notation.
func (m Move) String() string {
	switch m.Turns {
	case 2:
		return string(m.Face) + "2"
	case 3:
		return string(m.Face) + "'"
	}
	return string(m.Face)
}

// Parse turns a move sequence like "R U R' U2" into moves.
// Whitespace is the only separator. It returns an error message
// (empty when ok) instead of panicking so callers can choose.
func Parse(seq string) ([]Move, string) {
	tokens := strings.Fields(seq)
	if len(tokens) > MaxMoves {
		return nil, "too many moves"
	}
	moves := make([]Move, 0, len(tokens))
	for _, t := range tokens {
		if len(t) == 0 || len(t) > 2 || strings.IndexByte(faces, t[0]) < 0 {
			return nil, "invalid move: " + t
		}
		turns := 1
		if len(t) == 2 {
			switch t[1] {
			case '2':
				turns = 2
			case '\'':
				turns = 3
			default:
				return nil, "invalid move: " + t
			}
		}
		moves = append(moves, Move{Face: t[0], Turns: turns})
	}
	return moves, ""
}

// MustParse is Parse that panics on error.
func MustParse(seq string) []Move {
	m, err := Parse(seq)
	if err != "" {
		panic(err)
	}
	return m
}

// Normalize returns the canonical form of a move sequence (single spaces).
func Normalize(seq string) string {
	return Join(MustParse(seq))
}

// Join renders moves as a space-separated sequence.
func Join(moves []Move) string {
	parts := make([]string, len(moves))
	for i, m := range moves {
		parts[i] = m.String()
	}
	return strings.Join(parts, " ")
}

// Apply applies moves to a facelet state and returns the new state.
func Apply(state string, moves []Move) string {
	if len(state) != 54 {
		panic("invalid state length")
	}
	cur := []byte(state)
	next := make([]byte, 54)
	for _, m := range moves {
		p := &full[faceIndex(m.Face)*3+m.Turns-1]
		for i := 0; i < 54; i++ {
			next[i] = cur[p[i]]
		}
		cur, next = next, cur
	}
	return string(cur)
}

// ApplySeq parses and applies a sequence.
func ApplySeq(state, seq string) string {
	return Apply(state, MustParse(seq))
}

// IsSolved reports whether every face shows a single colour.
// (Orientation-independent: a whole-cube rotation still counts.)
func IsSolved(state string) bool {
	for f := 0; f < 6; f++ {
		c := state[f*9+4]
		for i := 0; i < 9; i++ {
			if state[f*9+i] != c {
				return false
			}
		}
	}
	return true
}

func axis(f byte) int {
	switch f {
	case 'U', 'D':
		return 0
	case 'R', 'L':
		return 1
	}
	return 2
}

// Scramble derives a random-move scramble of n moves from a seed.
// No face is turned twice in a row and no axis three times in a row,
// so the scramble has no trivial cancellations. Deterministic: the same
// seed always gives the same scramble, which anyone can recompute.
func Scramble(seed []byte, n int) []Move {
	moves := make([]Move, 0, n)
	h := sha256.Sum256(seed)
	buf := h[:]
	pos := 0
	next := func() byte {
		if pos >= len(buf) {
			h = sha256.Sum256(buf)
			buf = h[:]
			pos = 0
		}
		b := buf[pos]
		pos++
		return b
	}
	for len(moves) < n {
		b := next()
		if b >= 252 { // 252 = 18*14, reject to stay unbiased
			continue
		}
		k := int(b) % 18
		f := faces[k/3]
		l := len(moves)
		if l > 0 && moves[l-1].Face == f {
			continue
		}
		if l > 1 && axis(moves[l-1].Face) == axis(f) && axis(moves[l-2].Face) == axis(f) {
			continue
		}
		moves = append(moves, Move{Face: f, Turns: k%3 + 1})
	}
	return moves
}
