package engine

import "testing"

// ---------------------------------------------------------------- rules

func TestRulesValid(t *testing.T) {
	cases := []struct {
		r    Rules
		want bool
	}{
		{Classic, true},
		{ClassicMisere, true},
		{Wide, true},
		{Rules{Size: 3, Win: 4}, false}, // win longer than the board
		{Rules{Size: 1, Win: 1}, false}, // degenerate
		{Rules{Size: 9, Win: 3}, false}, // too large
		{Rules{Size: 3, Win: 1}, false}, // win of one is nonsense
	}
	for _, c := range cases {
		if got := c.r.Valid(); got != c.want {
			t.Errorf("Rules%v.Valid() = %v, want %v", c.r, got, c.want)
		}
	}
}

func TestCells(t *testing.T) {
	if Classic.Cells() != 9 {
		t.Fatalf("classic should have 9 cells, got %d", Classic.Cells())
	}
	if Wide.Cells() != 16 {
		t.Fatalf("wide should have 16 cells, got %d", Wide.Cells())
	}
}

// ---------------------------------------------------------------- lines

func TestLinesCount(t *testing.T) {
	// 3x3 has 8 winning lines: 3 rows, 3 columns, 2 diagonals.
	if got := len(Lines(Classic)); got != 8 {
		t.Fatalf("classic should have 8 lines, got %d", got)
	}
	// A 4x4 with win length 4: 4 rows + 4 cols + 2 main diagonals = 10.
	if got := len(Lines(Wide)); got != 10 {
		t.Fatalf("wide should have 10 lines, got %d", got)
	}
}

// Every line must contain exactly Win distinct, in-range indices.
func TestLinesWellFormed(t *testing.T) {
	for _, r := range []Rules{Classic, Wide} {
		for _, line := range Lines(r) {
			if len(line) != r.Win {
				t.Fatalf("line length %d != win %d", len(line), r.Win)
			}
			seen := map[int]bool{}
			for _, idx := range line {
				if idx < 0 || idx >= r.Cells() {
					t.Fatalf("line index %d out of range for size %d", idx, r.Size)
				}
				if seen[idx] {
					t.Fatalf("line repeats index %d", idx)
				}
				seen[idx] = true
			}
		}
	}
}

// ---------------------------------------------------------------- status

func TestStatusOngoing(t *testing.T) {
	b := NewBoard(3)
	b[0] = X
	if Status(Classic, b) != Ongoing {
		t.Fatal("one stone should be ongoing")
	}
}

func TestStatusXWins(t *testing.T) {
	b := NewBoard(3)
	b[0], b[1], b[2] = X, X, X
	if Status(Classic, b) != XWins {
		t.Fatal("top row of X should be a win")
	}
}

func TestStatusOWins(t *testing.T) {
	b := NewBoard(3)
	b[0], b[3], b[6] = O, O, O
	if Status(Classic, b) != OWins {
		t.Fatal("left column of O should be a win")
	}
}

func TestStatusDrawn(t *testing.T) {
	b := []int{X, O, X,
		X, O, O,
		O, X, X}
	if Status(Classic, b) != Drawn {
		t.Fatal("full board with no line should be drawn")
	}
}

func TestStatusIllegal(t *testing.T) {
	// Both a row of X and a row of O — cannot arise in play.
	b := []int{X, X, X,
		O, O, O,
		Empty, Empty, Empty}
	if Status(Classic, b) != Illegal {
		t.Fatal("two completed lines should be reported as illegal")
	}
}

// ---------------------------------------------------------------- misère

// In misère, completing a line loses. So X completing a row means O wins.
func TestMisereInvertsOutcome(t *testing.T) {
	b := NewBoard(3)
	b[0], b[1], b[2] = X, X, X

	if Status(Classic, b) != XWins {
		t.Fatal("normal play: X row should be XWins")
	}
	if Status(ClassicMisere, b) != OWins {
		t.Fatal("misère: X completing a row should be OWins")
	}
}

// The machine must actively avoid completing a line in misère play.
func TestMisereMachineAvoidsCompleting(t *testing.T) {
	// O to move, O already has two in a row at 0 and 1. Cell 2 would
	// complete the row, which LOSES under misère. It must not play there.
	b := NewBoard(3)
	b[0], b[1] = O, O
	b[4] = X

	if got := BestMove(ClassicMisere, b, O); got == 2 {
		t.Fatal("misère machine must not complete its own line at cell 2")
	}
}

// ---------------------------------------------------------------- search

// The machine must block an immediate human win.
func TestMachineBlocks(t *testing.T) {
	b := NewBoard(3)
	b[0], b[1] = X, X
	if got := BestMove(Classic, b, O); got != 2 {
		t.Fatalf("should block at 2, played %d", got)
	}
}

// The machine must take its own win rather than block.
func TestMachinePrefersOwnWin(t *testing.T) {
	b := NewBoard(3)
	b[0], b[1] = O, O
	b[3], b[4] = X, X
	// O wins at 2; not playing there lets X win at 5.
	if got := BestMove(Classic, b, O); got != 2 {
		t.Fatalf("should win at 2, played %d", got)
	}
}

// A move on a full board is impossible; BestMove must say so.
func TestBestMoveOnFullBoard(t *testing.T) {
	b := []int{X, O, X,
		X, O, O,
		O, X, X}
	if got := BestMove(Classic, b, O); got >= 0 {
		t.Fatalf("expected no move on a full board, got %d", got)
	}
}

// Determinism: the same position must always produce the same move. This is
// the property that makes the machine verifiable on-chain.
func TestDeterministic(t *testing.T) {
	b := NewBoard(3)
	b[4] = X
	first := BestMove(Classic, b, O)
	for i := 0; i < 25; i++ {
		if got := BestMove(Classic, b, O); got != first {
			t.Fatalf("non-deterministic: %d then %d", first, got)
		}
	}
}

// Search must not mutate the caller's board.
func TestSearchDoesNotMutateInput(t *testing.T) {
	b := NewBoard(3)
	b[4] = X
	before := BoardCopy(b)
	BestMove(Classic, b, O)
	for i := range b {
		if b[i] != before[i] {
			t.Fatalf("cell %d changed from %d to %d", i, before[i], b[i])
		}
	}
}

// ------------------------------------------------------------- unbeatable

// The central claim: on a 3x3 board the machine cannot lose, whatever the
// human does. We prove it by playing out every possible human line.
func TestMachineNeverLosesClassic(t *testing.T) {
	if !humanCannotWin(Classic, NewBoard(3), X) {
		t.Fatal("machine lost a classic game it should have held")
	}
}

// The same must hold under misère: there, the human loses by completing a
// line, and the machine must never be forced into a position it wins.
func TestMachineNeverLosesMisere(t *testing.T) {
	if !humanCannotWin(ClassicMisere, NewBoard(3), X) {
		t.Fatal("machine lost a misère game it should have held")
	}
}

// humanCannotWin walks every human choice; returns false the moment the
// machine loses.
func humanCannotWin(r Rules, b []int, turn int) bool {
	st := Status(r, b)
	switch st {
	case Drawn:
		return true
	case XWins:
		// Under normal play the human winning here means the machine lost.
		// Under misère, XWins is reported after inversion, so it still
		// means the human won.
		return false
	case OWins:
		return true // machine won: fine
	case Illegal:
		return false
	}

	work := BoardCopy(b)
	if turn == O {
		cell := BestMove(r, work, O)
		if cell < 0 {
			return true
		}
		work[cell] = O
		return humanCannotWin(r, work, X)
	}

	for i := range work {
		if work[i] != Empty {
			continue
		}
		try := BoardCopy(work)
		try[i] = X
		if !humanCannotWin(r, try, O) {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------- analysis

// A human who plays into a lost position should be told where it went wrong.
func TestAnalyseFindsMistake(t *testing.T) {
	// Verified blunder line: human opens on an edge (1), the machine takes
	// the centre (4), and the human then plays 7. Playing 5 instead holds
	// the draw; 7 forfeits it. These exact cells were found by exhaustive
	// probe, not guessed.
	moves := []int{1, 4, 7}

	m, ok := Analyse(Classic, moves)
	if !ok {
		t.Fatal("expected the analysis to find a losing turning point")
	}
	if !m.LostDraw {
		t.Fatal("mistake should be flagged as losing the draw")
	}
	if m.Best != 5 {
		t.Fatalf("analysis should suggest cell 5, got %d", m.Best)
	}
	if m.Ply != 3 {
		t.Fatalf("blunder is on ply 3, got %d", m.Ply)
	}
	if m.Ply < 1 {
		t.Fatal("ply should be 1-based")
	}
}

// A perfect game by the human is a draw, and there is no mistake to report.
func TestAnalyseCleanDrawHasNoMistake(t *testing.T) {
	// Human plays optimally: centre, then corners as required.
	b := NewBoard(3)
	moves := []int{}
	turn := X
	for Status(Classic, b) == Ongoing {
		cell := BestMove(Classic, b, turn)
		if cell < 0 {
			break
		}
		b[cell] = turn
		moves = append(moves, cell)
		turn = Other(turn)
	}
	if _, ok := Analyse(Classic, moves); ok {
		t.Fatal("a perfect game should report no mistake")
	}
}

// Analysis must reject unusable rules rather than guessing.
func TestAnalyseRejectsBadRules(t *testing.T) {
	if _, ok := Analyse(Rules{Size: 0}, []int{0}); ok {
		t.Fatal("invalid rules should not analyse")
	}
}
