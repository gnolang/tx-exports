package goban

import "testing"

// diagram builds a 9x9 position, top row first: X black, O white, . empty.
func diagram(t *testing.T, rows ...string) *Game {
	t.Helper()
	g, err := NewGame(9, 13)
	if err != nil {
		t.Fatal(err)
	}
	for y, row := range rows {
		for x := 0; x < len(row); x++ {
			switch row[x] {
			case 'X':
				must(t, g.Setup(x, y, Black))
			case 'O':
				must(t, g.Setup(x, y, White))
			}
		}
	}
	return g
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

// play parses a vertex and plays it, failing the test on any error.
func play(t *testing.T, g *Game, v string) int {
	t.Helper()
	x, y, pass, err := ParseVertex(v, g.Size())
	must(t, err)
	if pass {
		must(t, g.Pass())
		return 0
	}
	n, err := g.Play(x, y)
	if err != nil {
		t.Fatalf("play %s: %v", v, err)
	}
	return n
}

func playErr(t *testing.T, g *Game, v string) error {
	t.Helper()
	x, y, _, err := ParseVertex(v, g.Size())
	must(t, err)
	_, err = g.Play(x, y)
	return err
}

func at(g *Game, v string) Color {
	x, y, _, _ := ParseVertex(v, g.Size())
	return g.At(x, y)
}

func TestNewGameSizes(t *testing.T) {
	for _, s := range []int{9, 13, 19} {
		g, err := NewGame(s, 13)
		if err != nil || g.Size() != s || g.ToMove() != Black {
			t.Fatalf("size %d: %v", s, err)
		}
	}
	for _, s := range []int{0, 7, 10, 21} {
		if _, err := NewGame(s, 13); err != ErrSize {
			t.Fatalf("size %d: want ErrSize, got %v", s, err)
		}
	}
}

func TestOccupiedAndOffBoard(t *testing.T) {
	g, _ := NewGame(9, 13)
	play(t, g, "E5")
	if err := playErr(t, g, "E5"); err != ErrOccupied {
		t.Fatalf("want ErrOccupied, got %v", err)
	}
	if _, err := g.Play(9, 0); err != ErrOffBoard {
		t.Fatalf("want ErrOffBoard, got %v", err)
	}
	if _, err := g.Play(-1, 3); err != ErrOffBoard {
		t.Fatalf("want ErrOffBoard, got %v", err)
	}
	if g.ToMove() != White {
		t.Fatal("failed moves must not change the turn")
	}
}

func TestCaptureCenterEdgeCorner(t *testing.T) {
	g := diagram(t,
		"OX.......",
		".........",
		"....X....",
		"...XOX...",
		".........",
		".........",
		".........",
		".........",
		"...XOX...",
	)
	if n := play(t, g, "E5"); n != 1 || at(g, "E6") != Empty { // centre: last liberty below
		t.Fatalf("centre capture: n=%d", n)
	}
	g.Pass()
	if n := play(t, g, "E2"); n != 1 || at(g, "E1") != Empty { // edge
		t.Fatalf("edge capture: n=%d", n)
	}
	g.Pass()
	if n := play(t, g, "A8"); n != 1 || at(g, "A9") != Empty { // corner
		t.Fatalf("corner capture: n=%d", n)
	}
	if g.Captures(Black) != 3 || g.Captures(White) != 0 {
		t.Fatalf("captures: black %d white %d", g.Captures(Black), g.Captures(White))
	}
}

func TestCaptureTwoGroupsAtOnce(t *testing.T) {
	g := diagram(t,
		".........",
		".........",
		".........",
		"...X.XX..",
		"..XO.OOX.",
		"...X.XX..",
		".........",
		".........",
		".........",
	)
	// E5 is the last liberty of both D5 and the F5-G5 pair.
	if n := play(t, g, "E5"); n != 3 {
		t.Fatalf("want 3 stones captured from two groups, got %d", n)
	}
	for _, v := range []string{"D5", "F5", "G5"} {
		if at(g, v) != Empty {
			t.Fatalf("%s should be captured", v)
		}
	}
	if g.Liberties(4, 4) != 4 {
		t.Fatalf("E5 should have 4 liberties, has %d", g.Liberties(4, 4))
	}
}

func TestSuicideIsRejected(t *testing.T) {
	g := diagram(t,
		".X.......",
		"X........",
		".........",
		".........",
		"....X....",
		"...X.X...",
		"....X....",
		".........",
		".........",
	)
	g.Pass() // white to move
	if err := playErr(t, g, "A9"); err != ErrSuicide {
		t.Fatalf("corner suicide: want ErrSuicide, got %v", err)
	}
	if err := playErr(t, g, "E4"); err != ErrSuicide {
		t.Fatalf("centre suicide: want ErrSuicide, got %v", err)
	}
	if at(g, "E4") != Empty || at(g, "A9") != Empty || g.ToMove() != White {
		t.Fatal("a rejected suicide must leave board and turn unchanged")
	}
}

func TestMultiStoneSuicideIsRejected(t *testing.T) {
	g := diagram(t,
		"X.O......",
		"OOO......",
		".........",
		".........",
		".........",
		".........",
		".........",
		".........",
		".........",
	)
	// B9 would join A9 into a pair with no liberty and capture nothing.
	if err := playErr(t, g, "B9"); err != ErrSuicide {
		t.Fatalf("two-stone suicide: want ErrSuicide, got %v", err)
	}
	if at(g, "B9") != Empty || g.Liberties(0, 0) != 1 {
		t.Fatal("rejected move must leave the board unchanged")
	}
}

func TestCapturingMoveIsNotSuicide(t *testing.T) {
	g := diagram(t,
		".XO......",
		"XO.......",
		"O........",
		".........",
		".........",
		".........",
		".........",
		".........",
		".........",
	)
	g.Pass() // white to move
	// White A9 has no liberty of its own but captures black B9 (whose only
	// liberty was A9) and black A8 likewise.
	if n := play(t, g, "A9"); n != 2 {
		t.Fatalf("want 2 captured, got %d", n)
	}
}

func TestSimpleKo(t *testing.T) {
	g := diagram(t,
		".........",
		".........",
		".........",
		"...XO....",
		"..X.XO...",
		"...XO....",
		".........",
		".........",
		".........",
	)
	g.Pass()
	if n := play(t, g, "D5"); n != 1 { // white captures E5: a ko shape
		t.Fatalf("white should capture one stone, got %d", n)
	}
	if err := playErr(t, g, "E5"); err != ErrKo {
		t.Fatalf("immediate retake: want ErrKo, got %v", err)
	}
	play(t, g, "H2") // ko threat
	play(t, g, "H3") // answer
	if n := play(t, g, "E5"); n != 1 {
		t.Fatalf("retake after an exchange should capture 1, got %d", n)
	}
	if err := playErr(t, g, "D5"); err != ErrKo {
		t.Fatalf("white immediate retake: want ErrKo, got %v", err)
	}
	g.Pass() // a pass also clears the ko
	g.Pass()
	if n := play(t, g, "D5"); n != 1 {
		t.Fatalf("retake after passes should capture 1, got %d", n)
	}
}

func TestPassesAndReset(t *testing.T) {
	g, _ := NewGame(9, 13)
	g.Pass()
	g.Pass()
	if g.ConsecutivePasses() != 2 || g.ToMove() != Black {
		t.Fatalf("passes=%d", g.ConsecutivePasses())
	}
	play(t, g, "E5")
	if g.ConsecutivePasses() != 0 {
		t.Fatal("a stone must reset the pass count")
	}
	if len(g.Moves()) != 3 || !g.Moves()[0].Pass || g.Moves()[2].Color != Black {
		t.Fatalf("record: %v", g.Moves())
	}
}

func TestSetupOnlyBeforePlay(t *testing.T) {
	g, _ := NewGame(9, 13)
	must(t, g.Setup(0, 0, White))
	if err := g.Setup(0, 0, Black); err != ErrOccupied {
		t.Fatalf("want ErrOccupied, got %v", err)
	}
	play(t, g, "E5")
	if err := g.Setup(1, 1, Black); err != ErrSetup {
		t.Fatalf("want ErrSetup, got %v", err)
	}
}

func TestGroupAndLiberties(t *testing.T) {
	g := diagram(t,
		"XX.......",
		"X........",
		".........",
		".........",
		".........",
		".........",
		".........",
		".........",
		".........",
	)
	if n := len(g.Group(0, 0)); n != 3 {
		t.Fatalf("group size %d", n)
	}
	if l := g.Liberties(1, 0); l != 3 { // C9, B8, A7
		t.Fatalf("liberties %d", l)
	}
	if g.Group(5, 5) != nil || g.Liberties(5, 5) != 0 {
		t.Fatal("empty point has no group")
	}
}

func TestAreaScoreAndDeadStones(t *testing.T) {
	rows := []string{}
	for i := 0; i < 9; i++ {
		rows = append(rows, "...XO....")
	}
	g := diagram(t, rows...)
	s := g.AreaScore(nil)
	// Black: columns A-D = 36 points; White: E-J = 45 points + 6.5 komi.
	if s.Black != 72 || s.White != 103 || s.Result() != "W+15.5" {
		t.Fatalf("score %d/%d %s", s.Black, s.White, s.Result())
	}
	// A white stone invaded black's area and died there.
	rows[4] = ".O.XO...."
	g = diagram(t, rows...)
	// Unmarked, the A-C area touches both colours: neutral. Black has 9 stones,
	// White 45 points plus the invader plus komi.
	if s := g.AreaScore(nil); s.Black != 18 || s.White != 105 || s.Result() != "W+43.5" {
		t.Fatalf("without dead marks: %d/%d %s", s.Black, s.White, s.Result())
	}
	s = g.AreaScore([][2]int{{1, 4}})
	if s.Black != 72 || s.White != 103 || s.Owner[4*9+1] != Black {
		t.Fatalf("dead stone not counted for black: %d/%d owner=%v", s.Black, s.White, s.Owner[4*9+1])
	}
	if at(g, "B5") != White {
		t.Fatal("AreaScore must not change the board")
	}
}

func TestNeutralPointsAndDraw(t *testing.T) {
	g, _ := NewGame(9, 0)
	s := g.AreaScore(nil)
	if s.Black != 0 || s.White != 0 || s.Result() != "0" {
		t.Fatalf("empty board: %d/%d %s", s.Black, s.White, s.Result())
	}
	if (Score{Black: 7, White: 0}).Result() != "B+3.5" || (Score{Black: 0, White: 1}).Result() != "W+0.5" {
		t.Fatal("result format")
	}
}

func TestVertexNotation(t *testing.T) {
	cases := []struct {
		v          string
		size, x, y int
	}{{"D4", 19, 3, 15}, {"j9", 9, 8, 0}, {"A1", 9, 0, 8}, {"T19", 19, 18, 0}, {"K10", 13, 9, 3}}
	for _, c := range cases {
		x, y, pass, err := ParseVertex(c.v, c.size)
		if err != nil || pass || x != c.x || y != c.y {
			t.Fatalf("%s: got %d,%d %v %v", c.v, x, y, pass, err)
		}
	}
	for _, bad := range []string{"I5", "K10", "A0", "Z1", "", "D", "D99"} {
		if _, _, _, err := ParseVertex(bad, 9); err != ErrVertex {
			t.Fatalf("%q should be rejected", bad)
		}
	}
	if _, _, pass, _ := ParseVertex(" Pass ", 9); !pass {
		t.Fatal("pass")
	}
	for y := 0; y < 19; y++ {
		for x := 0; x < 19; x++ {
			v := Vertex(x, y, 19)
			x2, y2, _, err := ParseVertex(v, 19)
			if err != nil || x2 != x || y2 != y {
				t.Fatalf("round trip %d,%d -> %s", x, y, v)
			}
		}
	}
	if Vertex(9, 0, 9) != "" {
		t.Fatal("off-board vertex")
	}
}

func TestSGF(t *testing.T) {
	g, _ := NewGame(9, 13)
	must(t, g.Setup(2, 2, Black))
	play(t, g, "E5")
	play(t, g, "pass")
	got := g.SGF("g1black", "Wh]ite", "B+R")
	want := "(;GM[1]FF[4]CA[UTF-8]AP[Sente]SZ[9]RU[Chinese]KM[6.5]PB[g1black]PW[Wh\\]ite]RE[B+R]AB[cc];B[ee];W[])"
	if got != want {
		t.Fatalf("sgf\n got %s\nwant %s", got, want)
	}
	empty, _ := NewGame(9, 13)
	if got := empty.SGF("", "", ""); got != "(;GM[1]FF[4]CA[UTF-8]AP[Sente]SZ[9]RU[Chinese]KM[6.5])" {
		t.Fatalf("unknown players must leave out PB and PW: %s", got)
	}
}

func TestResetPasses(t *testing.T) {
	g, _ := NewGame(9, 0)
	g.Pass()
	g.Pass()
	g.ResetPasses()
	if g.ConsecutivePasses() != 0 || g.ToMove() != Black || len(g.Moves()) != 2 {
		t.Fatalf("passes=%d toMove=%v moves=%d", g.ConsecutivePasses(), g.ToMove(), len(g.Moves()))
	}
}
