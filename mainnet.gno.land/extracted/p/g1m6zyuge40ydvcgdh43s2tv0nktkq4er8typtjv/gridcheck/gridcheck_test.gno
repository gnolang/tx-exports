package gridcheck

import "testing"

const (
	sol9 = "534678912/672195348/198342567/859761423/426853791/713924856/961537284/287419635/345286179"
	puz9 = "53..7..../6..195.../.98....6./8...6...3/4..8.3..1/7...2...6/.6....28./...419..5/....8..79"
	sol6 = "123456/456123/231564/564231/312645/645312"
	puz6 = "1....6/..6.2./2..5../..4..1/.1.6../6....2"
)

func mustParse(t *testing.T, s string, n int) Grid {
	t.Helper()
	g, err := Parse(s, n)
	if err != nil {
		t.Fatalf("Parse(%q, %d): %v", s, n, err)
	}
	return g
}

// swap returns a copy of g with cells (r1,c1) and (r2,c2) exchanged.
func swap(g Grid, r1, c1, r2, c2 int) Grid {
	cells := make([]int, len(g.Cells))
	copy(cells, g.Cells)
	a, b := r1*g.N+c1, r2*g.N+c2
	cells[a], cells[b] = cells[b], cells[a]
	return Grid{N: g.N, BoxRows: g.BoxRows, BoxCols: g.BoxCols, Cells: cells}
}

func TestSolvedGridsPass(t *testing.T) {
	if err := Check(mustParse(t, puz9, 9), mustParse(t, sol9, 9)); err != nil {
		t.Fatalf("9x9 classic: %v", err)
	}
	if err := Check(mustParse(t, puz6, 6), mustParse(t, sol6, 6)); err != nil {
		t.Fatalf("6x6: %v", err)
	}
	if err := Check(mustParse(t, "1.../..1./.1../...1", 4), mustParse(t, "1234/3412/2143/4321", 4)); err != nil {
		t.Fatalf("4x4: %v", err)
	}
}

func TestEachRuleCatchesItsOwnBreak(t *testing.T) {
	s := mustParse(t, sol9, 9)
	empty := mustParse(t, "........./........./........./........./........./........./........./........./.........", 9)
	// same box, same row: the row and the box keep their digits, two columns get a repeat
	if err := Check(empty, swap(s, 0, 0, 0, 1)); err != ErrRepeat {
		t.Fatalf("column break: got %v", err)
	}
	// same box, same column: only rows break
	if err := Check(empty, swap(s, 0, 0, 1, 0)); err != ErrRepeat {
		t.Fatalf("row break: got %v", err)
	}
	// cyclic Latin square: rows and columns are fine, boxes repeat
	cyc := make([]byte, 0, 90)
	for r := 0; r < 9; r++ {
		if r > 0 {
			cyc = append(cyc, '/')
		}
		for c := 0; c < 9; c++ {
			cyc = append(cyc, byte('1'+(r+c)%9))
		}
	}
	if err := Check(empty, mustParse(t, string(cyc), 9)); err != ErrRepeat {
		t.Fatalf("box-only break: got %v", err)
	}
	// 6x6 box-only break: rows shifted by 1 keep rows and columns, break 2x3 boxes
	if err := Check(mustParse(t, "....../....../....../....../....../......", 6),
		mustParse(t, "123456/234561/345612/456123/561234/612345", 6)); err != ErrRepeat {
		t.Fatalf("6x6 box-only break: got %v", err)
	}
}

func TestGivensAndBlanks(t *testing.T) {
	p, s := mustParse(t, puz9, 9), mustParse(t, sol9, 9)
	if err := Check(p, swap(s, 0, 0, 0, 2)); err != ErrGiven { // (0,0) is a given 5
		t.Fatalf("changed given: got %v", err)
	}
	blank := swap(s, 0, 0, 0, 0)
	blank.Cells[80] = 0
	if err := Check(p, blank); err != ErrBlank {
		t.Fatalf("blank: got %v", err)
	}
	if err := Check(p, mustParse(t, sol6, 6)); err != ErrMismatch {
		t.Fatalf("size mismatch: got %v", err)
	}
}

func TestParse(t *testing.T) {
	if _, err := Parse("123", 5); err != ErrSize {
		t.Fatalf("size 5: %v", err)
	}
	if _, err := Parse(sol6+"1", 6); err != ErrLength {
		t.Fatalf("too long: %v", err)
	}
	if _, err := Parse("12345/", 6); err != ErrLength {
		t.Fatalf("too short: %v", err)
	}
	if _, err := Parse("723456/456123/231564/564231/312645/645312", 6); err != ErrChar { // 7 in a 6x6
		t.Fatalf("digit above n: %v", err)
	}
	if _, err := Parse("x23456/456123/231564/564231/312645/645312", 6); err != ErrChar {
		t.Fatalf("letter: %v", err)
	}
	g := mustParse(t, "1 2 . 4 | 0 . 2 1\n...4/1234", 4)
	if g.String() != "12.4/..21/...4/1234" || g.Givens() != 10 {
		t.Fatalf("separators/blanks: %q givens=%d", g.String(), g.Givens())
	}
	if Consistent(mustParse(t, puz9, 9)) != nil || Consistent(mustParse(t, puz6, 6)) != nil {
		t.Fatal("published puzzles must be consistent")
	}
}

// Every box is checked, including the last band of a 6x6 (2x3 boxes: 3 bands x 2 stacks).
// Two equal digits in one box, different rows and columns, everything else blank.
func TestEveryBoxIsChecked(t *testing.T) {
	cases := []struct {
		n      int
		r1, c1 int
		r2, c2 int
	}{
		{6, 0, 0, 1, 1}, {6, 0, 3, 1, 4}, {6, 2, 0, 3, 2}, {6, 2, 5, 3, 3}, {6, 4, 0, 5, 1}, {6, 4, 3, 5, 5},
		{9, 0, 0, 1, 1}, {9, 3, 3, 4, 5}, {9, 6, 6, 8, 8}, {9, 7, 0, 8, 2},
		{4, 2, 2, 3, 3}, {4, 0, 2, 1, 3},
	}
	for _, tc := range cases {
		cells := make([]int, tc.n*tc.n)
		cells[tc.r1*tc.n+tc.c1] = 1
		cells[tc.r2*tc.n+tc.c2] = 1
		br, bc, _ := BoxDims(tc.n)
		g := Grid{N: tc.n, BoxRows: br, BoxCols: bc, Cells: cells}
		if err := Consistent(g); err != ErrRepeat {
			t.Fatalf("n=%d (%d,%d)+(%d,%d): got %v, want ErrRepeat", tc.n, tc.r1, tc.c1, tc.r2, tc.c2, err)
		}
	}
}
