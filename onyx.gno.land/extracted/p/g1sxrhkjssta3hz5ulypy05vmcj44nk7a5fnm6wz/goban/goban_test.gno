package goban

import "testing"

func mustPlay(t *testing.T, g *Game, c Color, coord string) int {
	t.Helper()
	x, y, err := g.Board.ParseCoord(coord)
	if err != nil {
		t.Fatalf("parse %s: %v", coord, err)
	}
	n, err := g.Play(c, x, y)
	if err != nil {
		t.Fatalf("play %s %s: %v", c, coord, err)
	}
	return n
}

func TestCoords(t *testing.T) {
	b := NewBoard(19)
	x, y, err := b.ParseCoord("q16")
	if err != nil || x != 15 || y != 3 {
		t.Fatalf("q16 => %d,%d %v", x, y, err)
	}
	if got := b.Coord(15, 3); got != "Q16" {
		t.Fatalf("coord round-trip got %s", got)
	}
	if _, _, err := b.ParseCoord("I5"); err == nil {
		t.Fatal("column I must be rejected")
	}
	if _, _, err := b.ParseCoord("A20"); err == nil {
		t.Fatal("row 20 must be rejected on 19x19")
	}
	b9 := NewBoard(9)
	if _, _, err := b9.ParseCoord("K1"); err == nil {
		t.Fatal("K is off a 9x9 board")
	}
}

func TestTurnOrderAndOccupied(t *testing.T) {
	g := NewGame(9, 13)
	if _, err := g.Play(White, 4, 4); err != ErrNotYourTurn {
		t.Fatalf("white first: %v", err)
	}
	mustPlay(t, g, Black, "E5")
	x, y, _ := g.Board.ParseCoord("E5")
	if _, err := g.Play(White, x, y); err != ErrOccupied {
		t.Fatalf("occupied: %v", err)
	}
}

func TestCornerCapture(t *testing.T) {
	g := NewGame(9, 13)
	mustPlay(t, g, Black, "B9")
	mustPlay(t, g, White, "A9") // white stone in the corner
	n := mustPlay(t, g, Black, "A8")
	if n != 1 {
		t.Fatalf("expected 1 capture, got %d", n)
	}
	if g.Captures[Black] != 1 || g.Board.At(0, 0) != Empty {
		t.Fatal("corner stone should be gone")
	}
}

func TestGroupCapture(t *testing.T) {
	g := NewGame(9, 13)
	// White two-stone group on the top edge at D9,E9 surrounded by black.
	mustPlay(t, g, Black, "C9")
	mustPlay(t, g, White, "D9")
	mustPlay(t, g, Black, "D8")
	mustPlay(t, g, White, "E9")
	mustPlay(t, g, Black, "E8")
	mustPlay(t, g, White, "A1")
	n := mustPlay(t, g, Black, "F9")
	if n != 2 {
		t.Fatalf("expected 2 captured, got %d\n%s", n, g.Board.String())
	}
}

func TestSuicideRejected(t *testing.T) {
	g := NewGame(9, 13)
	mustPlay(t, g, Black, "B9")
	mustPlay(t, g, White, "E5")
	mustPlay(t, g, Black, "A8")
	x, y, _ := g.Board.ParseCoord("A9")
	before := g.Board.String()
	if _, err := g.Play(White, x, y); err != ErrSuicide {
		t.Fatalf("expected suicide error, got %v", err)
	}
	if g.Board.String() != before || g.ToMove != White {
		t.Fatal("rejected move must not change state")
	}
}

func TestCaptureIsNotSuicide(t *testing.T) {
	// Filling the last liberty of your own stone is legal if it captures.
	g := NewGame(9, 13)
	mustPlay(t, g, Black, "B9")
	mustPlay(t, g, White, "A9")
	mustPlay(t, g, Black, "E5")
	mustPlay(t, g, White, "C9")
	mustPlay(t, g, Black, "E6")
	mustPlay(t, g, White, "B8")
	// Black B9 has no liberties left except none -> it was captured by B8.
	if g.Board.At(1, 0) != Empty || g.Captures[White] != 1 {
		t.Fatalf("B9 should have been captured\n%s", g.Board.String())
	}
}

func TestKo(t *testing.T) {
	g := NewGame(9, 13)
	// Classic ko shape around D5/E5.
	mustPlay(t, g, Black, "C5")
	mustPlay(t, g, White, "F5")
	mustPlay(t, g, Black, "D6")
	mustPlay(t, g, White, "E6")
	mustPlay(t, g, Black, "D4")
	mustPlay(t, g, White, "E4")
	mustPlay(t, g, Black, "E5") // black stone that white will capture
	n := mustPlay(t, g, White, "D5")
	if n != 1 {
		t.Fatalf("white should capture E5, got %d\n%s", n, g.Board.String())
	}
	// Immediate recapture repeats the position: forbidden.
	x, y, _ := g.Board.ParseCoord("E5")
	if _, err := g.Play(Black, x, y); err != ErrSuperko {
		t.Fatalf("expected ko error, got %v", err)
	}
	// Ko threat elsewhere, answer, then recapture is legal.
	mustPlay(t, g, Black, "H8")
	mustPlay(t, g, White, "H7")
	if n := mustPlay(t, g, Black, "E5"); n != 1 {
		t.Fatalf("recapture after threat should take 1, got %d", n)
	}
}

func TestPassesAndScoring(t *testing.T) {
	g := NewGame(9, 13) // komi 6.5
	// Black wall on column D, white wall on column F.
	for _, r := range []string{"9", "8", "7", "6", "5", "4", "3", "2", "1"} {
		mustPlay(t, g, Black, "D"+r)
		mustPlay(t, g, White, "F"+r)
	}
	if err := g.Pass(Black); err != nil {
		t.Fatal(err)
	}
	if g.Phase != Playing {
		t.Fatal("one pass must not end play")
	}
	if err := g.Pass(White); err != nil {
		t.Fatal(err)
	}
	if g.Phase != Scoring {
		t.Fatal("two passes must enter scoring")
	}
	s := g.Score()
	// Black: 9 stones + 27 territory (A-C) = 36; White: 9 + 27 (G-J) = 36, + 6.5 komi.
	// Column E is neutral dame.
	if s.BlackStones != 9 || s.BlackTerritory != 27 || s.WhiteTerritory != 27 || s.Neutral != 9 {
		t.Fatalf("unexpected score %+v", s)
	}
	if done, _ := g.Accept(Black); done {
		t.Fatal("one acceptance must not finish")
	}
	done, err := g.Accept(White)
	if err != nil || !done {
		t.Fatalf("both accepted should finish: %v", err)
	}
	if g.Result() != "W+6.5" {
		t.Fatalf("result %s", g.Result())
	}
}

func TestDeadStonesAndResume(t *testing.T) {
	g := NewGame(9, 13)
	for _, r := range []string{"9", "8", "7", "6", "5", "4", "3", "2", "1"} {
		mustPlay(t, g, Black, "D"+r)
		mustPlay(t, g, White, "F"+r)
	}
	mustPlay(t, g, Black, "H5") // a lone black stone inside white's area
	g.Pass(White)
	g.Pass(Black)
	if g.Phase != Scoring {
		t.Fatal("should be scoring")
	}
	before := g.Score()
	if before.WhiteTerritory != 0 {
		t.Fatalf("invader should spoil white's area: %+v", before)
	}
	x, y, _ := g.Board.ParseCoord("H5")
	g.Accept(Black)
	if err := g.ToggleDead(x, y); err != nil {
		t.Fatal(err)
	}
	if g.Accepted[Black] {
		t.Fatal("changing marks must reset acceptance")
	}
	after := g.Score()
	if after.WhiteTerritory != 27 || after.BlackStones != 9 {
		t.Fatalf("dead stone should count as white area: %+v", after)
	}
	if err := g.Resume(); err != nil || g.Phase != Playing || g.Dead != nil {
		t.Fatal("resume should return to play and clear marks")
	}
	if g.ToMove != White {
		t.Fatal("the player who did not pass last moves first after resume")
	}
}

func TestResignAndSGF(t *testing.T) {
	g := NewGame(9, 15)
	mustPlay(t, g, Black, "E5")
	mustPlay(t, g, White, "C3")
	g.Pass(Black)
	if err := g.Resign(White); err != nil {
		t.Fatal(err)
	}
	if g.Result() != "B+R" {
		t.Fatalf("result %s", g.Result())
	}
	got := g.SGF(SGFInfo{BlackName: "alice", WhiteName: "bob]x"})
	want := `(;GM[1]FF[4]CA[UTF-8]AP[Kosumi:1]RU[Chinese]SZ[9]KM[7.5]PB[alice]PW[bob\]x]RE[B+R];B[ee];W[cg];B[])`
	if got != want {
		t.Fatalf("sgf\n got %s\nwant %s", got, want)
	}
	if err := g.Resign(Black); err != ErrNotPlaying {
		t.Fatal("cannot resign a finished game")
	}
}

func TestFormatHalf(t *testing.T) {
	cases := map[int]string{13: "6.5", 8: "4", 1: "0.5", -13: "-6.5", 0: "0"}
	for in, want := range cases {
		if got := FormatHalf(in); got != want {
			t.Fatalf("FormatHalf(%d)=%s want %s", in, got, want)
		}
	}
}
