package nonogram

import "testing"

func sameInts(a, b []int) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func parseLine(s string) []byte {
	out := make([]byte, len(s))
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '#':
			out[i] = Filled
		case '.':
			out[i] = Empty
		}
	}
	return out
}

func showLine(line []byte) string {
	out := make([]byte, len(line))
	for i, c := range line {
		out[i] = "?#."[c]
	}
	return string(out)
}

func TestCluesOf(t *testing.T) {
	cases := []struct {
		line string
		want []int
		text string
	}{
		{"", []int{}, "0"},
		{".....", []int{}, "0"},
		{"#####", []int{5}, "5"},
		{"#.##.", []int{1, 2}, "1 2"},
		{".#?#.", []int{1, 1}, "1 1"},
		{"##..#", []int{2, 1}, "2 1"},
	}
	for _, tc := range cases {
		got := CluesOf(parseLine(tc.line))
		if !sameInts(got, tc.want) {
			t.Errorf("CluesOf(%q) = %v, want %v", tc.line, got, tc.want)
		}
		if ClueString(got) != tc.text {
			t.Errorf("ClueString(%v) = %q, want %q", got, ClueString(got), tc.text)
		}
	}
}

func TestDeduceKnownCases(t *testing.T) {
	cases := []struct {
		clue []int
		line string
		want string // what the line becomes once every proven cell is written in
	}{
		{[]int{5}, "?????", "#####"},
		{[]int{}, "?????", "....."},
		{[]int{3}, "?????", "??#??"}, // the middle cell is in every placement
		{[]int{4}, "?????", "?###?"},
		{[]int{1}, "?????", "?????"},
		{[]int{2, 2}, "?????", "##.##"},
		{[]int{1, 1, 1}, "?????", "#.#.#"},
		{[]int{2}, "?#???", "?#?.."}, // the run holds cell 1, so cells 3 and 4 are out of reach
		{[]int{2}, "#????", "##..."},
		{[]int{2}, "????#", "...##"},
		{[]int{1, 2}, "?.???", "#.?#?"},
		{[]int{3}, "..???", "..###"},
		{[]int{2, 1}, "??.??????", "??.??????"}, // the run of 2 may sit on either side of the gap
	}
	for _, tc := range cases {
		line := parseLine(tc.line)
		fill, empty, ok := Deduce(tc.clue, line)
		if !ok {
			t.Errorf("Deduce(%v, %q) reported a contradiction", tc.clue, tc.line)
			continue
		}
		for i := range line {
			if v := proven(fill, empty, i); v != Unknown {
				line[i] = v
			}
		}
		want := showLine(parseLine(tc.want))
		if got := showLine(line); got != want {
			t.Errorf("Deduce(%v, %q) proves %q, want %q", tc.clue, tc.line, got, want)
		}
	}
}

func TestDeduceContradictions(t *testing.T) {
	cases := []struct {
		clue []int
		line string
	}{
		{[]int{3}, "#.#??"},
		{[]int{}, "??#??"},
		{[]int{6}, "?????"},
		{[]int{2, 2}, "??.?"},
		{[]int{1}, "#...#"},
		{[]int{5}, "??.??"},
	}
	for _, tc := range cases {
		if _, _, ok := Deduce(tc.clue, parseLine(tc.line)); ok {
			t.Errorf("Deduce(%v, %q) should report a contradiction", tc.clue, tc.line)
		}
	}
}

// Every partial line up to 6 cells, against every clue a line of that length can have,
// compared with a brute-force enumeration of all completions.
func TestDeduceAgainstBruteForce(t *testing.T) {
	checked := 0
	for n := 1; n <= 6; n++ {
		full := 1 << uint(n)
		// All distinct clues for this length, taken from all fully decided lines.
		for target := 0; target < full; target++ {
			solution := make([]byte, n)
			for i := 0; i < n; i++ {
				if target&(1<<uint(i)) != 0 {
					solution[i] = Filled
				} else {
					solution[i] = Empty
				}
			}
			clue := CluesOf(solution)
			if target != firstWithClue(n, clue) {
				continue // this clue was already tested
			}
			partials := 1
			for i := 0; i < n; i++ {
				partials *= 3
			}
			for code := 0; code < partials; code++ {
				line := make([]byte, n)
				rest := code
				for i := 0; i < n; i++ {
					line[i] = byte(rest % 3)
					rest /= 3
				}
				wantFill := make([]bool, n)
				wantEmpty := make([]bool, n)
				found := false
				for cand := 0; cand < full; cand++ {
					fits := true
					candLine := make([]byte, n)
					for i := 0; i < n; i++ {
						if cand&(1<<uint(i)) != 0 {
							candLine[i] = Filled
						} else {
							candLine[i] = Empty
						}
						if line[i] != Unknown && line[i] != candLine[i] {
							fits = false
						}
					}
					if !fits || !sameInts(CluesOf(candLine), clue) {
						continue
					}
					found = true
					for i := 0; i < n; i++ {
						if candLine[i] == Filled {
							wantFill[i] = true
						} else {
							wantEmpty[i] = true
						}
					}
				}
				fill, empty, ok := Deduce(clue, line)
				checked++
				if ok != found {
					t.Fatalf("Deduce(%v, %q) ok = %v, brute force says %v", clue, showLine(line), ok, found)
				}
				if !ok {
					continue
				}
				for i := 0; i < n; i++ {
					if fill[i] != wantFill[i] || empty[i] != wantEmpty[i] {
						t.Fatalf("Deduce(%v, %q) cell %d: canFill %v canEmpty %v, brute force %v %v",
							clue, showLine(line), i, fill[i], empty[i], wantFill[i], wantEmpty[i])
					}
				}
			}
		}
	}
	if checked < 10000 {
		t.Fatalf("only %d cases were checked", checked)
	}
}

func firstWithClue(n int, clue []int) int {
	for target := 0; target < 1<<uint(n); target++ {
		line := make([]byte, n)
		for i := 0; i < n; i++ {
			if target&(1<<uint(i)) != 0 {
				line[i] = Filled
			} else {
				line[i] = Empty
			}
		}
		if sameInts(CluesOf(line), clue) {
			return target
		}
	}
	return -1
}

const heart = ".#.#./#####/#####/.###./..#.."

func TestFromPictureAndSolve(t *testing.T) {
	p, solution, err := FromPicture(heart)
	if err != nil {
		t.Fatal(err)
	}
	if p.W != 5 || p.H != 5 {
		t.Fatalf("size %dx%d, want 5x5", p.W, p.H)
	}
	if !sameInts(p.Rows[0], []int{1, 1}) || !sameInts(p.Rows[4], []int{1}) || !sameInts(p.Cols[2], []int{4}) {
		t.Fatalf("unexpected clues: rows %v cols %v", p.Rows, p.Cols)
	}
	grid, left, ok := p.Solve(nil)
	if !ok || left != 0 {
		t.Fatalf("Solve: ok %v, %d cells left", ok, left)
	}
	for i := range grid {
		if grid[i] != solution[i] {
			t.Fatalf("Solve disagrees with the picture at cell %d", i)
		}
	}
}

func TestSolveStopsWithoutGuessing(t *testing.T) {
	// Two solutions (the two diagonals), so line logic alone can prove nothing.
	p, _, err := FromPicture("#./.#")
	if err != nil {
		t.Fatal(err)
	}
	_, left, ok := p.Solve(nil)
	if !ok || left != 4 {
		t.Fatalf("ambiguous puzzle: ok %v, %d cells left, want all 4 left", ok, left)
	}
}

func TestSolveReportsContradiction(t *testing.T) {
	p, _, _ := FromPicture(heart)
	grid := make([]byte, 25)
	grid[2] = Filled // row 0 is ".#.#.", so the middle cell cannot be filled
	if _, _, ok := p.Solve(grid); ok {
		t.Fatal("a grid that contradicts the clues should not solve")
	}
	if _, _, ok := p.Solve(make([]byte, 3)); ok {
		t.Fatal("a grid of the wrong size should be rejected")
	}
}

func TestForcedFollowsTheGrid(t *testing.T) {
	p, solution, _ := FromPicture(heart)
	grid := make([]byte, 25)
	// On a blank grid the full rows are proven, the top corners are not.
	if v, ok := p.Forced(grid, 1, 0); !ok || v != Filled {
		t.Fatalf("row 1 is a run of 5: got %d ok %v", v, ok)
	}
	if v, ok := p.Forced(grid, 0, 0); !ok || v != Unknown {
		t.Fatalf("the top-left cell is not proven on a blank grid: got %d ok %v", v, ok)
	}
	// Play the whole puzzle one proven cell at a time; it must finish and match the picture.
	left := 25
	for progress := true; progress && left > 0; {
		progress = false
		for r := 0; r < 5; r++ {
			for c := 0; c < 5; c++ {
				if grid[r*5+c] != Unknown {
					continue
				}
				v, ok := p.Forced(grid, r, c)
				if !ok {
					t.Fatalf("contradiction at %d,%d", r, c)
				}
				if v == Unknown {
					continue
				}
				if v != solution[r*5+c] {
					t.Fatalf("Forced proved the wrong value at %d,%d", r, c)
				}
				grid[r*5+c] = v
				left--
				progress = true
			}
		}
	}
	if left != 0 {
		t.Fatalf("%d cells could not be proven one at a time", left)
	}
	if _, ok := p.Forced(grid, 9, 9); ok {
		t.Fatal("out-of-range cells should be rejected")
	}
}

func TestNewRejectsBadClues(t *testing.T) {
	if _, err := New([][]int{{1}, {1}}, [][]int{{1}, {1}}); err != nil {
		t.Fatalf("valid clues rejected: %v", err)
	}
	bad := []struct {
		name       string
		rows, cols [][]int
	}{
		{"run too long", [][]int{{3}, {}}, [][]int{{1}, {1}}},
		{"runs do not fit", [][]int{{1, 1}, {}}, [][]int{{1}, {1}}},
		{"zero-length run", [][]int{{0}, {1}}, [][]int{{1}, {}}},
		{"totals differ", [][]int{{2}, {2}}, [][]int{{1}, {1}}},
		{"no rows", [][]int{}, [][]int{{1}}},
	}
	for _, tc := range bad {
		if _, err := New(tc.rows, tc.cols); err == nil {
			t.Errorf("%s: expected an error", tc.name)
		}
	}
}

func TestFromPictureRejectsBadInput(t *testing.T) {
	for _, pic := range []string{"", "#.#/##", "#x#", "//"} {
		if _, _, err := FromPicture(pic); err == nil {
			t.Errorf("FromPicture(%q) should fail", pic)
		}
	}
}
