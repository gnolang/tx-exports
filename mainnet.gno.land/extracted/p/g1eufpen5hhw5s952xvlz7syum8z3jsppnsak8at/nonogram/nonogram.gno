// Package nonogram is a small, dependency-free nonogram (paint-by-numbers) logic kit.
//
// It answers one question exactly: given the clue of a line and what is already known about
// that line, which cells are certain? Everything else is built on that:
//
//   - Deduce   what each cell of one line can still be
//   - Forced   whether one cell of a grid is proven by its row or its column alone
//   - Solve    repeat line deductions over a whole grid until nothing more follows
//
// A puzzle that Solve finishes has exactly one solution and can be completed without ever
// guessing, which is what a realm needs to know before it accepts a puzzle from a stranger.
//
// The package keeps no state and never panics on bad input; it returns errors or ok=false.
package nonogram

import (
	"errors"
	"strconv"
	"strings"
)

// Cell states.
const (
	Unknown byte = 0
	Filled  byte = 1
	Empty   byte = 2
)

// MaxSide is the largest width or height New and FromPicture accept.
const MaxSide = 25

// Puzzle is the clues of a W by H grid. Rows[r] lists the lengths of the filled runs of row r,
// left to right; Cols[c] does the same for column c, top to bottom. A line with no filled
// cell has an empty clue.
type Puzzle struct {
	W, H int
	Rows [][]int
	Cols [][]int
}

// CluesOf returns the clue of a fully decided line. Unknown cells count as empty.
func CluesOf(line []byte) []int {
	out := []int{}
	run := 0
	for _, c := range line {
		if c == Filled {
			run++
		} else if run > 0 {
			out = append(out, run)
			run = 0
		}
	}
	if run > 0 {
		out = append(out, run)
	}
	return out
}

// ClueString formats a clue the way it is printed beside a grid: "3 1", or "0" when empty.
func ClueString(clue []int) string {
	if len(clue) == 0 {
		return "0"
	}
	parts := make([]string, len(clue))
	for i, n := range clue {
		parts[i] = strconv.Itoa(n)
	}
	return strings.Join(parts, " ")
}

// New checks a set of clues and returns the puzzle. It rejects clues that cannot fit their
// line and clue sets whose rows and columns disagree on the number of filled cells.
func New(rows, cols [][]int) (*Puzzle, error) {
	h, w := len(rows), len(cols)
	if h < 1 || w < 1 || h > MaxSide || w > MaxSide {
		return nil, errors.New("nonogram: each side must be 1 to " + strconv.Itoa(MaxSide) + " cells")
	}
	rowSum, err := checkClues(rows, w)
	if err != nil {
		return nil, err
	}
	colSum, err := checkClues(cols, h)
	if err != nil {
		return nil, err
	}
	if rowSum != colSum {
		return nil, errors.New("nonogram: rows and columns disagree on the number of filled cells")
	}
	return &Puzzle{W: w, H: h, Rows: rows, Cols: cols}, nil
}

func checkClues(clues [][]int, length int) (int, error) {
	total := 0
	for _, clue := range clues {
		need := len(clue) - 1
		for _, n := range clue {
			if n < 1 {
				return 0, errors.New("nonogram: a run must be at least 1 cell long")
			}
			need += n
			total += n
		}
		if need > length {
			return 0, errors.New("nonogram: a clue does not fit its line")
		}
	}
	return total, nil
}

// FromPicture reads a picture written as rows separated by "/", using '#' for a filled cell
// and '.' for an empty one, and returns its puzzle together with the solution grid
// (row-major, H*W cells of Filled or Empty).
//
//	FromPicture(".#./###/.#.")
func FromPicture(pic string) (*Puzzle, []byte, error) {
	lines := strings.Split(strings.Trim(pic, "/"), "/")
	h := len(lines)
	w := len(lines[0])
	if h < 1 || w < 1 || h > MaxSide || w > MaxSide {
		return nil, nil, errors.New("nonogram: each side must be 1 to " + strconv.Itoa(MaxSide) + " cells")
	}
	grid := make([]byte, h*w)
	for r, line := range lines {
		if len(line) != w {
			return nil, nil, errors.New("nonogram: every row must have the same length")
		}
		for c := 0; c < w; c++ {
			switch line[c] {
			case '#':
				grid[r*w+c] = Filled
			case '.':
				grid[r*w+c] = Empty
			default:
				return nil, nil, errors.New("nonogram: use '#' for filled and '.' for empty")
			}
		}
	}
	p := &Puzzle{W: w, H: h, Rows: make([][]int, h), Cols: make([][]int, w)}
	for r := 0; r < h; r++ {
		p.Rows[r] = CluesOf(p.Row(grid, r))
	}
	for c := 0; c < w; c++ {
		p.Cols[c] = CluesOf(p.Col(grid, c))
	}
	return p, grid, nil
}

// Row copies row r out of a row-major grid.
func (p *Puzzle) Row(grid []byte, r int) []byte {
	line := make([]byte, p.W)
	copy(line, grid[r*p.W:(r+1)*p.W])
	return line
}

// Col copies column c out of a row-major grid.
func (p *Puzzle) Col(grid []byte, c int) []byte {
	line := make([]byte, p.H)
	for r := 0; r < p.H; r++ {
		line[r] = grid[r*p.W+c]
	}
	return line
}

// Deduce looks at one line. clue is its clue and line is what is known so far.
//
// canFill[i] reports whether some arrangement of the runs that agrees with every known cell
// has cell i filled; canEmpty[i] reports the same for empty. A cell with exactly one of the
// two set is proven. ok is false when no arrangement agrees with the known cells at all.
//
// It runs in O(len(line) * len(clue) * longest run) with two small tables, no recursion.
func Deduce(clue []int, line []byte) (canFill, canEmpty []bool, ok bool) {
	n, k := len(line), len(clue)

	// The line is treated as if one more empty cell followed it, so that every run,
	// including the last, is "a run and then a gap".
	notFilled := func(i int) bool { return i >= n || line[i] != Filled }
	empties := make([]int, n+1) // empties[i] = known-empty cells among line[0:i]
	for i := 0; i < n; i++ {
		empties[i+1] = empties[i]
		if line[i] == Empty {
			empties[i+1]++
		}
	}
	free := func(from, to int) bool { return empties[to] == empties[from] }

	// pre[i][j]: cells [0,i) can hold runs [0,j), each followed by its gap.
	// suf[i][j]: cells [i,n] can hold runs [j,k), each followed by its gap.
	w := k + 1
	pre := make([]bool, (n+2)*w)
	suf := make([]bool, (n+2)*w)

	pre[0] = true
	for i := 1; i <= n+1; i++ {
		if !notFilled(i - 1) {
			continue // cell i-1 would have to be a gap
		}
		for j := 0; j <= k; j++ {
			if pre[(i-1)*w+j] {
				pre[i*w+j] = true
			} else if j > 0 {
				start := i - 1 - clue[j-1]
				if start >= 0 && free(start, i-1) && pre[start*w+j-1] {
					pre[i*w+j] = true
				}
			}
		}
	}
	if !pre[(n+1)*w+k] {
		return nil, nil, false
	}

	suf[(n+1)*w+k] = true
	for i := n; i >= 0; i-- {
		for j := k; j >= 0; j-- {
			if notFilled(i) && suf[(i+1)*w+j] {
				suf[i*w+j] = true
			} else if j < k {
				end := i + clue[j]
				if end <= n && free(i, end) && notFilled(end) && suf[(end+1)*w+j+1] {
					suf[i*w+j] = true
				}
			}
		}
	}

	canFill = make([]bool, n)
	canEmpty = make([]bool, n)
	cover := make([]int, n+1) // difference array over the cells a run can occupy
	for j := 0; j < k; j++ {
		length := clue[j]
		for start := 0; start+length <= n; start++ {
			end := start + length
			if pre[start*w+j] && free(start, end) && notFilled(end) && suf[(end+1)*w+j+1] {
				cover[start]++
				cover[end]--
				if end < n {
					canEmpty[end] = true // the gap right after this run
				}
			}
		}
	}
	depth := 0
	for i := 0; i < n; i++ {
		depth += cover[i]
		canFill[i] = depth > 0
		if !canEmpty[i] && line[i] != Filled {
			for j := 0; j <= k; j++ {
				if pre[i*w+j] && suf[(i+1)*w+j] {
					canEmpty[i] = true
					break
				}
			}
		}
	}
	return canFill, canEmpty, true
}

// proven returns the value Deduce proves for cell i, or Unknown.
func proven(canFill, canEmpty []bool, i int) byte {
	if canFill[i] && !canEmpty[i] {
		return Filled
	}
	if canEmpty[i] && !canFill[i] {
		return Empty
	}
	return Unknown
}

// Forced reports what cell (r, c) must be, judging only from its own row and its own column
// as they stand in grid. It returns Unknown when neither line settles the cell yet.
// ok is false when the grid already contradicts the clues.
func (p *Puzzle) Forced(grid []byte, r, c int) (value byte, ok bool) {
	if r < 0 || r >= p.H || c < 0 || c >= p.W || len(grid) != p.W*p.H {
		return Unknown, false
	}
	fill, empty, ok := Deduce(p.Rows[r], p.Row(grid, r))
	if !ok {
		return Unknown, false
	}
	if v := proven(fill, empty, c); v != Unknown {
		return v, true
	}
	fill, empty, ok = Deduce(p.Cols[c], p.Col(grid, c))
	if !ok {
		return Unknown, false
	}
	return proven(fill, empty, r), true
}

// Solve starts from grid (pass nil for a blank one) and applies line deductions until no
// line has anything new to say. It never guesses.
//
// It returns the resulting grid and the number of cells still unknown. left == 0 means the
// puzzle is solved, and because every step was forced, that solution is the only one.
// ok is false when the clues contradict each other or the starting grid.
func (p *Puzzle) Solve(grid []byte) (out []byte, left int, ok bool) {
	out = make([]byte, p.W*p.H)
	if grid != nil {
		if len(grid) != len(out) {
			return nil, 0, false
		}
		copy(out, grid)
	}
	rowDirty := make([]bool, p.H)
	colDirty := make([]bool, p.W)
	for i := range rowDirty {
		rowDirty[i] = true
	}
	for i := range colDirty {
		colDirty[i] = true
	}
	for changed := true; changed; {
		changed = false
		for r := 0; r < p.H; r++ {
			if !rowDirty[r] {
				continue
			}
			rowDirty[r] = false
			fill, empty, ok := Deduce(p.Rows[r], p.Row(out, r))
			if !ok {
				return nil, 0, false
			}
			for c := 0; c < p.W; c++ {
				if out[r*p.W+c] != Unknown {
					continue
				}
				if v := proven(fill, empty, c); v != Unknown {
					out[r*p.W+c] = v
					colDirty[c] = true
					changed = true
				}
			}
		}
		for c := 0; c < p.W; c++ {
			if !colDirty[c] {
				continue
			}
			colDirty[c] = false
			fill, empty, ok := Deduce(p.Cols[c], p.Col(out, c))
			if !ok {
				return nil, 0, false
			}
			for r := 0; r < p.H; r++ {
				if out[r*p.W+c] != Unknown {
					continue
				}
				if v := proven(fill, empty, r); v != Unknown {
					out[r*p.W+c] = v
					rowDirty[r] = true
					changed = true
				}
			}
		}
	}
	for _, v := range out {
		if v == Unknown {
			left++
		}
	}
	return out, left, true
}
