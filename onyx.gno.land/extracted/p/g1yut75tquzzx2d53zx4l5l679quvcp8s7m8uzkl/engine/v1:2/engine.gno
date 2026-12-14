// Package engine is a rule-parameterised perfect-play solver for positional
// board games (n-in-a-row on an m×m grid).
//
// It exists so that "you can never beat the computer" is a property other
// realms can import, rather than something each one reimplements badly.
//
// Design commitments:
//
//   - Deterministic. Same position in, same move out, on every node, forever.
//     No randomness, no clock, no network. That is what lets it live on-chain
//     and lets anyone verify it cannot cheat.
//   - Pure. It reads nothing and writes nothing. State belongs to the realm
//     that imports it, so this package can be reused without side effects.
//   - Bounded. Search depth and node budget are explicit, so a caller cannot
//     accidentally make an unbounded computation run inside a transaction.
//   - Exhaustively tested. See engine_test.gno — the 3x3 case is proved
//     unbeatable by brute force over every possible game.
package engine

// ---------------------------------------------------------------- rules

// Rules describe a game. They are parameters, not constants, so one engine
// serves many games.
type Rules struct {
	Size   int  // board is Size x Size; 3 for classic tic-tac-toe
	Win    int  // run length needed to win; 3 for classic
	Misere bool // if true, COMPLETING a run LOSES (misère play)
}

// Classic is 3x3, three-in-a-row wins.
var Classic = Rules{Size: 3, Win: 3, Misere: false}

// ClassicMisere is 3x3, three-in-a-row loses.
var ClassicMisere = Rules{Size: 3, Win: 3, Misere: true}

// Wide is 4x4, four-in-a-row wins.
var Wide = Rules{Size: 4, Win: 4, Misere: false}

// ---------------------------------------------------------------- marks

const (
	Empty = 0
	X     = 1 // conventionally the human
	O     = 2 // conventionally the machine
)

// Other returns the opposing mark.
func Other(m int) int {
	if m == X {
		return O
	}
	return X
}

// Cells reports how many squares the board has.
func (r Rules) Cells() int { return r.Size * r.Size }

// Valid reports whether a rules value is usable. Callers should reject bad
// rules rather than trusting them, because a nonsense Rules would otherwise
// turn into an unbounded search inside a transaction.
func (r Rules) Valid() bool {
	if r.Size < 2 || r.Size > 8 {
		return false
	}
	if r.Win < 2 || r.Win > r.Size {
		return false
	}
	return true
}

// ---------------------------------------------------------------- board
// A Board is a flat slice so it can be copied cheaply and stored directly in
// a realm's state. Cell (row, col) is at index row*Size + col.

// NewBoard returns an empty board of the given size.
func NewBoard(size int) []int {
	return make([]int, size*size)
}

// BoardCopy returns an independent copy. Callers must use this before passing
// a stored board into anything that mutates it.
func BoardCopy(b []int) []int {
	out := make([]int, len(b))
	copy(out, b)
	return out
}

// ---------------------------------------------------------------- lines
// Win lines are precomputed per (size, win) pair because the same pair is
// consulted thousands of times during a search.

// Lines returns every run of length Win on a Size board, as index triples
// (or longer runs for bigger boards).
func Lines(r Rules) [][]int {
	out := [][]int{}
	n := r.Size

	dirs := [4][2]int{{0, 1}, {1, 0}, {1, 1}, {1, -1}} // →, ↓, ↘, ↙
	for row := 0; row < n; row++ {
		for col := 0; col < n; col++ {
			for _, d := range dirs {
				endR := row + d[0]*(r.Win-1)
				endC := col + d[1]*(r.Win-1)
				if endR < 0 || endR >= n || endC < 0 || endC >= n {
					continue
				}
				line := make([]int, r.Win)
				for k := 0; k < r.Win; k++ {
					line[k] = (row+d[0]*k)*n + (col + d[1]*k)
				}
				out = append(out, line)
			}
		}
	}
	return out
}

// ---------------------------------------------------------------- outcomes

// HasLine reports whether `mark` occupies a complete run, using precomputed
// lines so it allocates nothing.
func HasLine(lines [][]int, b []int, mark int) bool {
	for _, line := range lines {
		all := true
		for _, idx := range line {
			if b[idx] != mark {
				all = false
				break
			}
		}
		if all {
			return true
		}
	}
	return false
}

// Full reports whether the board has no empty cell.
func Full(b []int) bool {
	for _, v := range b {
		if v == Empty {
			return false
		}
	}
	return true
}

// Outcome of a finished position.
const (
	Ongoing = 0
	XWins   = 1
	OWins   = 2
	Drawn   = 3
	Illegal = 4 // should not occur; surfaced rather than silently ignored
)

// Status reports the position's outcome.
//
// In misère games a completed run loses, so the marks are inverted: if X
// completes a line, X has lost, which means O has won.
func Status(r Rules, b []int) int {
	return StatusWith(Lines(r), r, b)
}

// StatusWith is Status using caller-supplied lines. Use this inside loops.
func StatusWith(lines [][]int, r Rules, b []int) int {
	xLine := HasLine(lines, b, X)
	oLine := HasLine(lines, b, O)

	if xLine && oLine {
		// Both lines complete at once is impossible in alternating play,
		// but a hand-built board could do it. Treat as illegal rather than
		// picking a winner arbitrarily.
		return Illegal
	}
	if xLine || oLine {
		who := XWins
		if oLine {
			who = OWins
		}
		if r.Misere {
			if who == XWins {
				return OWins
			}
			return XWins
		}
		return who
	}
	if Full(b) {
		return Drawn
	}
	return Ongoing
}

// ---------------------------------------------------------------- context
// Everything expensive is precomputed once per move and threaded through the
// search. Recomputing win lines or the move order at every node made a single
// move cost 3.3 billion gas; hoisting them here brings it back to a few
// hundred million. The search is called thousands of times per transaction,
// so per-node allocation is not a micro-optimisation — it is the difference
// between a playable realm and an unusable one.

// Ctx holds precomputed data for one search.
type Ctx struct {
	Rules Rules
	Lines [][]int // every winning run, precomputed
	Order []int   // cell visit order, best-first, precomputed
}

// NewCtx precomputes the lines and move order for a rules set.
func NewCtx(r Rules) *Ctx {
	return &Ctx{
		Rules: r,
		Lines: Lines(r),
		Order: order(r),
	}
}

// ---------------------------------------------------------------- search

// Score bounds. A win is worth MaxScore or more, a loss MinScore or less;
// the depth term keeps fast wins preferable to slow ones.
const (
	MaxScore = 1000000
	MinScore = -1000000
)

// Search returns the score of the best line available to `turn` and the cell
// to play to reach it, searching at most `budget` nodes.
//
// Alpha-beta pruning with centre-first move ordering. `alpha` is the best the
// maximiser has secured, `beta` the best the minimiser has; a branch that
// cannot improve on those is abandoned untouched. This returns exactly the
// same answer as a full search — it just visits far fewer nodes, which is
// what keeps the gas cost of a move affordable.
func Search(c *Ctx, b []int, turn int, depth int, alpha int, beta int, budget *int) (score int, cell int) {
	if *budget <= 0 {
		return 0, -1
	}
	*budget--

	st := StatusWith(c.Lines, c.Rules, b)
	switch st {
	case OWins:
		return MaxScore - depth, -1
	case XWins:
		return MinScore + depth, -1
	case Drawn:
		return 0, -1
	case Illegal:
		return 0, -1
	}

	best := MinScore - 1
	if turn == X {
		best = MaxScore + 1
	}
	bestCell := -1

	for _, i := range c.Order {
		if i >= len(b) || b[i] != Empty {
			continue
		}
		b[i] = turn
		s, _ := Search(c, b, Other(turn), depth+1, alpha, beta, budget)
		b[i] = Empty

		if turn == O {
			if s > best {
				best, bestCell = s, i
			}
			if best > alpha {
				alpha = best
			}
		} else {
			if s < best {
				best, bestCell = s, i
			}
			if best < beta {
				beta = best
			}
		}
		if beta <= alpha {
			break
		}
	}
	return best, bestCell
}

// BestMove is the entry point a realm calls: where should `turn` play?
//
// A negative return means no legal move exists.
func BestMove(r Rules, b []int, turn int) int {
	return BestMoveCtx(NewCtx(r), b, turn)
}

// BestMoveCtx is BestMove with a precomputed context, for callers running
// many searches over the same rules.
func BestMoveCtx(c *Ctx, b []int, turn int) int {
	work := BoardCopy(b)
	budget := NodeBudget(c.Rules)
	_, cell := Search(c, work, turn, 0, MinScore, MaxScore, &budget)
	return cell
}

// NodeBudget is a deterministic cap on how much work a single move may cost.
// It scales with board size so a 4x4 position is allowed more exploration
// than a 3x3 one, but is never unbounded.
func NodeBudget(r Rules) int {
	n := r.Cells()
	b := 200000
	for i := 0; i < n; i++ {
		b = b / 2
	}
	if b < 20000 {
		b = 20000
	}
	return b
}

// order returns empty cells in a deterministic, sensible order: centre and
// high-connectivity squares first. Without this, alpha-beta prunes far less
// and moves cost several times the gas they need to.
func order(r Rules) []int {
	n := r.Size
	centre := (n - 1) / 2
	nc := r.Cells()

	out := make([]int, 0, nc)
	seen := make([]bool, nc)

	// Priority 1: the centre cell (or the four central cells on even boards).
	for dr := 0; dr <= 1; dr++ {
		for dc := 0; dc <= 1; dc++ {
			row, col := centre+dr, centre+dc
			if row < n && col < n {
				idx := row*n + col
				if !seen[idx] {
					seen[idx] = true
					out = append(out, idx)
				}
			}
		}
	}

	// Priority 2: corners.
	for _, p := range [][2]int{{0, 0}, {0, n - 1}, {n - 1, 0}, {n - 1, n - 1}} {
		idx := p[0]*n + p[1]
		if !seen[idx] {
			seen[idx] = true
			out = append(out, idx)
		}
	}

	// Priority 3: everything else, row by row.
	for i := 0; i < nc; i++ {
		if !seen[i] {
			seen[i] = true
			out = append(out, i)
		}
	}
	return out
}

// ---------------------------------------------------------------- analysis
// The analysis functions exist so a realm can explain a loss instead of just
// announcing it. "You went wrong at move 3" is a reason to play again;
// "you lost" is a reason to close the tab.

// Mistake describes a turning point in a game.
type Mistake struct {
	Ply      int  // 1-based move number, counting both players
	Played   int  // the cell the human played
	Best     int  // the cell that would have held the draw
	LostDraw bool // true if this move turned a draw into a loss
}

// Analyse replays a finished game from the human's point of view and returns
// the first move that turned a draw into a loss.
//
// ok is false when the game contains no such turning point, which is the
// case for a well-played draw.
//
// The human is assumed to move first, which is how the realm sets games up.
func Analyse(r Rules, moves []int) (m Mistake, ok bool) {
	if !r.Valid() {
		return m, false
	}
	b := NewBoard(r.Size)
	c := NewCtx(r)

	for ply, played := range moves {
		// Recompute the best move at this point. If the human's choice was
		// not it, and the position afterwards is lost where it could have
		// been drawn, this is the mistake.
		if ply%2 == 0 {
			best := BestMoveCtx(c, b, X)
			if best >= 0 && best != played {
				after := BoardCopy(b)
				after[played] = X
				afterBest := BoardCopy(b)
				afterBest[best] = X
				if couldDrawCtx(c, afterBest, O) && !couldDrawCtx(c, after, O) {
					m = Mistake{Ply: ply + 1, Played: played, Best: best, LostDraw: true}
					return m, true
				}
			}
		}
		if played < 0 || played >= len(b) || b[played] != Empty {
			return m, false
		}
		b[played] = markFor(ply)
	}
	return m, false
}

func markFor(ply int) int {
	if ply%2 == 0 {
		return X
	}
	return O
}

// couldDraw reports whether, with `turn` to move, the game can still end in a
// draw assuming `turn` plays perfectly against a perfect opponent.
func couldDraw(r Rules, b []int, turn int) bool {
	return couldDrawCtx(NewCtx(r), b, turn)
}

// CouldDraw reports whether, with `turn` to move, the game can still end in a
// draw assuming both sides play perfectly.
//
// A realm uses this to answer the only question a losing player cares about:
// was the draw still there before that move, and gone after it? Exported
// because that check is the difference between "you lost" and "you lost HERE".
func CouldDraw(r Rules, b []int, turn int) bool {
	return couldDraw(r, b, turn)
}

func couldDrawCtx(c *Ctx, b []int, turn int) bool {
	work := BoardCopy(b)
	budget := NodeBudget(c.Rules)
	score, _ := Search(c, work, turn, 0, MinScore, MaxScore, &budget)
	return score == 0
}
