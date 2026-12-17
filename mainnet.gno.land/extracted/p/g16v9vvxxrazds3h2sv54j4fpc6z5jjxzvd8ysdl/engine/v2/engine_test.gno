package engine

import (
	"testing"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
)

func play(t *testing.T, b *goban.Board, coords ...string) {
	t.Helper()
	for _, c := range coords {
		if _, err := b.PlayCoord(c); err != nil {
			t.Fatalf("setup move %s: %v", c, err)
		}
	}
}

func coordOf(b *goban.Board, ch Choice) string {
	if ch.Pass {
		return "PASS"
	}
	return goban.FormatCoord(ch.Point, b.Size)
}

func TestCapturesWhenItCan(t *testing.T) {
	b, _ := goban.NewBoard(9)
	// White stone at E5 with three black neighbours; Black to play the last liberty.
	play(t, b, "D5", "E5", "F5", "A9", "E6", "A8")
	ch := BestMove(b)
	if got := coordOf(b, ch); got != "E4" {
		t.Fatalf("want capture at E4, got %s (%s)", got, ch.Reason)
	}
	if ch.Reason != "captures" {
		t.Fatalf("reason = %q", ch.Reason)
	}
}

func TestEscapesAtari(t *testing.T) {
	b, _ := goban.NewBoard(9)
	// Black E5 surrounded on three sides by White; Black to move must extend to E4.
	play(t, b, "E5", "D5", "A9", "F5", "A8", "E6")
	ch := BestMove(b)
	if got := coordOf(b, ch); got != "E4" {
		t.Fatalf("want escape at E4, got %s (%s)", got, ch.Reason)
	}
}

func TestNeverFillsOwnEye(t *testing.T) {
	// Black owns a living shape; White stones elsewhere. Black must not play inside its eyes.
	b, _ := goban.NewBoardWithSetup(9,
		pts(b9(), "B1", "B2", "A2", "C1", "C2", "D1", "D2", "E2", "E1"),
		pts(b9(), "H8", "J7"),
		goban.Black)
	ch := BestMove(b)
	got := coordOf(b, ch)
	if got == "A1" {
		t.Fatalf("engine filled its own eye at A1")
	}
}

func TestMoveIsAlwaysLegalInSelfPlay(t *testing.T) {
	b, _ := goban.NewBoard(9)
	for i := 0; i < 200 && !b.IsOver(); i++ {
		ch := BestMove(b)
		if ch.Pass {
			if err := b.Pass(); err != nil {
				t.Fatal(err)
			}
			continue
		}
		if _, err := b.Play(ch.Point.X, ch.Point.Y); err != nil {
			t.Fatalf("move %d %s illegal: %v", i, coordOf(b, ch), err)
		}
	}
	if !b.IsOver() {
		t.Fatalf("self-play did not end in 200 plies (moves=%d)", b.MoveCount())
	}
}

func TestDeterministic(t *testing.T) {
	b1, _ := goban.NewBoard(9)
	b2, _ := goban.NewBoard(9)
	play(t, b1, "E5", "C3", "G7")
	play(t, b2, "E5", "C3", "G7")
	if a, c := BestMove(b1), BestMove(b2); a != c {
		t.Fatalf("same position, different answers: %+v vs %+v", a, c)
	}
}

func b9() int { return 9 }

func pts(size int, coords ...string) []goban.Point {
	var out []goban.Point
	for _, c := range coords {
		p, err := goban.ParseCoord(c, size)
		if err != nil {
			panic(err)
		}
		out = append(out, p)
	}
	return out
}
