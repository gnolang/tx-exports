package engine

// ---------------------------------------------------------------- reference
//
// This file exists to answer one question a sceptical reader is entitled to
// ask: "says who?"
//
// The fast search in engine.gno prunes aggressively, orders moves, and runs
// under a node budget. Those choices are what make a move affordable on-chain,
// but they also mean the fast search cannot be used to prove itself — a test
// that checks the search against the search is a tautology.
//
// So this file contains a second solver, written to be deliberately stupid:
//
//   - no alpha-beta pruning
//   - no move ordering
//   - no node budget
//   - no precomputed context
//
// It shares nothing with the fast search except the public Rules type and the
// Status function. It explores every legal line to the end. It is far too slow
// to play a game with, which is the point: it exists to be disagreed with.
//
// Two independently written solvers reaching the same value over every legal
// position is evidence. One solver agreeing with itself is not.

// RefValue returns the game-theoretic value of a position with `turn` to move,
// from X's point of view: +1 if X wins, -1 if O wins, 0 if drawn.
//
// This is the naive, exhaustive version. It mutates b while searching and
// restores it before returning.
func RefValue(r Rules, b []int, turn int) int {
	if !r.Valid() || len(b) != r.Cells() {
		return 0
	}
	work := BoardCopy(b)
	return refValue(Lines(r), r, work, turn)
}

func refValue(lines [][]int, r Rules, b []int, turn int) int {
	switch StatusWith(lines, r, b) {
	case XWins:
		return 1
	case OWins:
		return -1
	case Drawn, Illegal:
		return 0
	}

	best := 0
	first := true
	for i := 0; i < len(b); i++ {
		if b[i] != Empty {
			continue
		}
		b[i] = turn
		v := refValue(lines, r, b, Other(turn))
		b[i] = Empty

		if first {
			best, first = v, false
			continue
		}
		if turn == X {
			if v > best {
				best = v
			}
		} else if v < best {
			best = v
		}
	}
	return best
}

// RefBest returns the value of the position and the lowest-indexed cell that
// achieves it for `turn`. A cell of -1 with a value of 0 means the board is
// full or invalid.
//
// Unlike BestMove this does not claim to return *the* move a player should
// choose — several cells can be equally optimal. Compare values, not cells.
func RefBest(r Rules, b []int, turn int) (value int, cell int) {
	if !r.Valid() || len(b) != r.Cells() {
		return 0, -1
	}
	work := BoardCopy(b)
	lines := Lines(r)
	if s := StatusWith(lines, r, work); s != Ongoing {
		return refValue(lines, r, work, turn), -1
	}

	value, cell = 0, -1
	first := true
	for i := 0; i < len(work); i++ {
		if work[i] != Empty {
			continue
		}
		work[i] = turn
		v := refValue(lines, r, work, Other(turn))
		work[i] = Empty

		if first {
			value, cell, first = v, i, false
			continue
		}
		if (turn == X && v > value) || (turn == O && v < value) {
			value, cell = v, i
		}
	}
	return value, cell
}

// ---------------------------------------------------------------- positions

// refLegal reports whether a board could have arisen in alternating play and
// whether it is consistent with the rules set.
//
// The tests are the standard invariants, not a history replay:
//
//   - stones alternate: #X == #O, or #X == #O+1 (X moves first)
//   - at most one mark has completed a run
//   - if a mark has completed a run, that mark moved last
//
// This accepts a superset of genuinely reachable positions, which is the safe
// direction for a proof: agreeing on more positions than can be reached is
// still agreement on all positions that can be.
func refLegal(lines [][]int, r Rules, b []int) bool {
	nx, no := 0, 0
	for _, v := range b {
		switch v {
		case X:
			nx++
		case O:
			no++
		case Empty:
		default:
			return false
		}
	}
	if nx != no && nx != no+1 {
		return false
	}

	xLine := HasLine(lines, b, X)
	oLine := HasLine(lines, b, O)
	if xLine && oLine {
		return false
	}
	if xLine && nx != no+1 {
		return false
	}
	if oLine && nx != no {
		return false
	}
	return true
}

// refDecode writes the i-th base-3 board (cell 0 is least significant) into b.
func refDecode(b []int, i int) {
	for c := 0; c < len(b); c++ {
		b[c] = i % 3
		i /= 3
	}
}

// RefTotal returns how many legal positions a rules set has.
//
// For classic 3x3 this is 5478. The figure is computed, never hard-coded.
func RefTotal(r Rules) int {
	if !r.Valid() {
		return 0
	}
	lines := Lines(r)
	n := r.Cells()
	total := 0
	b := NewBoard(r.Size)
	limit := 1
	for i := 0; i < n; i++ {
		limit *= 3
	}
	for i := 0; i < limit; i++ {
		refDecode(b, i)
		if refLegal(lines, r, b) {
			total++
		}
	}
	return total
}

// ---------------------------------------------------------------- verify

// VerifyResult is the receipt a Verify call returns.
//
// It never claims more than it did: From, To and Checked describe exactly how
// much of the position space this call covered.
type VerifyResult struct {
	Rules      Rules
	Total      int // legal positions in the whole space
	From       int // first position index covered by this call
	To         int // one past the last index covered
	Checked    int // positions actually compared
	Mismatches int // positions where the solvers disagreed
	FirstBad   string // first disagreeing board, "" if none
	FastSign   int    // sign of the fast solver's evaluation (-1, 0, 1)
	RefValue   int    // the reference solver's exact value (-1, 0, 1)
}

// Agrees reports whether this call found no disagreement.
func (v VerifyResult) Agrees() bool { return v.Mismatches == 0 }

// Complete reports whether this call covered the entire position space.
func (v VerifyResult) Complete() bool { return v.From == 0 && v.To == v.Total }

// Verify compares the fast search against the reference solver over a slice of
// the position space of a rules set, and returns evidence rather than a claim.
//
// `from` is an index into the legal positions, `limit` how many to attempt.
// By default it checks the whole space from `from`; callers on a gas budget
// should page through it: Verify(r, 0, 64), Verify(r, 64, 64), and so on,
// until To == Total.
//
// The fast search is evaluated at the node budget it actually uses when
// playing, so a disagreement here is a defect in the opponent, not in a
// theoretical variant of it.
func Verify(r Rules, from, limit int) VerifyResult {
	res := VerifyResult{Rules: r, From: from}
	if !r.Valid() {
		return res
	}
	lines := Lines(r)
	n := r.Cells()
	space := 1
	for i := 0; i < n; i++ {
		space *= 3
	}
	b := NewBoard(r.Size)
	ctx := NewCtx(r)

	// Count the space first so a caller always learns the denominator.
	for i := 0; i < space; i++ {
		refDecode(b, i)
		if refLegal(lines, r, b) {
			res.Total++
		}
	}
	if from >= res.Total {
		res.From, res.To = res.Total, res.Total
		return res
	}

	if limit <= 0 || from+limit > res.Total {
		limit = res.Total - from
	}

	// Paging advances over *legal positions covered*, not over comparisons
	// made. Terminal boards are covered but not compared, so paging on the
	// comparison count would silently overlap pages and re-scan the space.
	seen := 0
	res.To = from
	for i := 0; i < space && res.To-from < limit; i++ {
		refDecode(b, i)
		if !refLegal(lines, r, b) {
			continue
		}
		if seen < from {
			seen++
			continue
		}
		seen++
		res.To++

		turn := markFor(countStones(b))
		if st := StatusWith(lines, r, b); st != Ongoing {
			// Terminal positions have no move to make; both solvers must
			// agree on the outcome, which Status already decides.
			continue
		}

		refV := refValue(lines, r, BoardCopy(b), turn)
		fast := BoardCopy(b)
		budget := NodeBudget(r)
		score, cell := Search(ctx, fast, turn, 0, MinScore, MaxScore, &budget)
		fastSign := 0
		if score > 0 {
			fastSign = -1 // score is from O's side: positive means X is lost
		} else if score < 0 {
			fastSign = 1
		}
		if cell < 0 && countStones(b) < n {
			fastSign = 99 // no move offered on a board with moves left
		}

		res.Checked++
		if fastSign != refV {
			res.Mismatches++
			if res.FirstBad == "" {
				res.FirstBad = boardString(b)
				res.FastSign = fastSign
				res.RefValue = refV
			}
		}
	}
	return res
}

// countStones returns how many cells are occupied.
func countStones(b []int) int {
	n := 0
	for _, v := range b {
		if v != Empty {
			n++
		}
	}
	return n
}

// boardString renders a board as a compact string for reports, one character
// per cell: '.' empty, 'X', 'O'.
func boardString(b []int) string {
	out := make([]byte, 0, len(b))
	for _, v := range b {
		switch v {
		case X:
			out = append(out, 'X')
		case O:
			out = append(out, 'O')
		default:
			out = append(out, '.')
		}
	}
	return string(out)
}
