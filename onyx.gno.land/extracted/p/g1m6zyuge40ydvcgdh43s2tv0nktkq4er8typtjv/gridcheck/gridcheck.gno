// Package gridcheck checks Latin-square logic puzzles (sudoku 4x4, 6x6, 9x9) without knowing the answer.
//
// A puzzle is published as givens (digits) and blanks. An answer is correct when it is a complete grid whose
// rows, columns and boxes each hold every digit 1..N once, and which keeps every given digit in place. Nothing
// secret is needed, so a realm can judge answers on a public chain. Whether a puzzle has exactly one answer is
// the publisher's job (checked offline when the puzzle is authored), not this package's.
package gridcheck

import (
	"errors"
	"strconv"
)

// Grid is an N x N board, row-major. 0 marks a blank cell.
type Grid struct {
	N, BoxRows, BoxCols int
	Cells               []int
}

var (
	ErrSize     = errors.New("gridcheck: unsupported size (want 4, 6 or 9)")
	ErrLength   = errors.New("gridcheck: wrong number of cells")
	ErrChar     = errors.New("gridcheck: unexpected character")
	ErrBlank    = errors.New("gridcheck: answer has blank cells")
	ErrGiven    = errors.New("gridcheck: answer changes a given digit")
	ErrRepeat   = errors.New("gridcheck: a digit repeats in a row, column or box")
	ErrMismatch = errors.New("gridcheck: puzzle and answer sizes differ")
)

// BoxDims returns the box shape used for size n: 4 -> 2x2, 6 -> 2x3, 9 -> 3x3.
func BoxDims(n int) (int, int, error) {
	switch n {
	case 4:
		return 2, 2, nil
	case 6:
		return 2, 3, nil
	case 9:
		return 3, 3, nil
	}
	return 0, 0, ErrSize
}

// Parse reads an n x n grid. Digits 1..n are cells, '.' or '0' is a blank; spaces, '/', '|', ',' and
// newlines are ignored so a grid can be typed row by row ("12.4/..21/...").
func Parse(s string, n int) (Grid, error) {
	br, bc, err := BoxDims(n)
	if err != nil {
		return Grid{}, err
	}
	cells := make([]int, 0, n*n)
	for _, r := range s {
		switch {
		case r == ' ' || r == '/' || r == '|' || r == ',' || r == '\n' || r == '\r' || r == '\t':
			continue
		case r == '.' || r == '0':
			cells = append(cells, 0)
		case r >= '1' && r <= '9' && int(r-'0') <= n:
			cells = append(cells, int(r-'0'))
		default:
			return Grid{}, ErrChar
		}
		if len(cells) > n*n {
			return Grid{}, ErrLength
		}
	}
	if len(cells) != n*n {
		return Grid{}, ErrLength
	}
	return Grid{N: n, BoxRows: br, BoxCols: bc, Cells: cells}, nil
}

// At returns the digit at row r, column c (0-based); 0 = blank.
func (g Grid) At(r, c int) int { return g.Cells[r*g.N+c] }

// Givens counts the non-blank cells.
func (g Grid) Givens() int {
	k := 0
	for _, v := range g.Cells {
		if v != 0 {
			k++
		}
	}
	return k
}

// String renders the grid as rows joined by '/', blanks as '.'.
func (g Grid) String() string {
	out := make([]byte, 0, g.N*g.N+g.N)
	for i, v := range g.Cells {
		if i > 0 && i%g.N == 0 {
			out = append(out, '/')
		}
		if v == 0 {
			out = append(out, '.')
		} else {
			out = append(out, strconv.Itoa(v)...)
		}
	}
	return string(out)
}

// Consistent reports whether no digit repeats in any row, column or box (blanks allowed). A published
// puzzle must at least be consistent.
func Consistent(g Grid) error {
	n := g.N
	for i := 0; i < n; i++ {
		var row, col, box [10]bool
		for j := 0; j < n; j++ {
			if v := g.At(i, j); v != 0 {
				if row[v] {
					return ErrRepeat
				}
				row[v] = true
			}
			if v := g.At(j, i); v != 0 {
				if col[v] {
					return ErrRepeat
				}
				col[v] = true
			}
			// box i, cell j: boxes are numbered row-major, BoxRows x BoxCols each
			r := (i/(n/g.BoxCols))*g.BoxRows + j/g.BoxCols
			c := (i%(n/g.BoxCols))*g.BoxCols + j%g.BoxCols
			if v := g.At(r, c); v != 0 {
				if box[v] {
					return ErrRepeat
				}
				box[v] = true
			}
		}
	}
	return nil
}

// Check returns nil when answer solves puzzle: same size, no blanks, every given kept, no repeats.
func Check(puzzle, answer Grid) error {
	if puzzle.N != answer.N || len(puzzle.Cells) != len(answer.Cells) {
		return ErrMismatch
	}
	for i, v := range answer.Cells {
		if v == 0 {
			return ErrBlank
		}
		if g := puzzle.Cells[i]; g != 0 && g != v {
			return ErrGiven
		}
	}
	return Consistent(answer)
}
