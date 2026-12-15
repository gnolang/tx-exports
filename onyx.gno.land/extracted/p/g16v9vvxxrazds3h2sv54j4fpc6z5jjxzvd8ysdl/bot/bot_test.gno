package bot

import (
	"testing"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/engine/v2"
	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
)

type stubPassBot struct{}

func (stubPassBot) Move(b *goban.Board, color goban.Stone) goban.Point {
	return goban.NoPoint
}

func playCoords(t *testing.T, b *goban.Board, coords ...string) {
	t.Helper()
	for _, c := range coords {
		if _, err := b.PlayCoord(c); err != nil {
			t.Fatalf("setup move %s: %v", c, err)
		}
	}
}

func TestTacticalMatchesEngineV2(t *testing.T) {
	b, _ := goban.NewBoard(9)
	playCoords(t, b, "D5", "E5", "F5", "A9", "E6", "A8")
	ch := engine.BestMove(b)
	pt, why := Choose(Tactical{}, b, goban.Black)
	if ch.Pass {
		if pt != goban.NoPoint {
			t.Fatalf("expected pass, got %v", pt)
		}
	} else if pt != ch.Point {
		t.Fatalf("tactical move %v != engine %v", pt, ch.Point)
	}
	if why != ch.Reason {
		t.Fatalf("reason %q != engine %q", why, ch.Reason)
	}
}

func TestHunterTakesCapture(t *testing.T) {
	b, _ := goban.NewBoard(9)
	// White stone at E5 surrounded on three sides; E4 captures.
	playCoords(t, b, "D5", "E5", "F5", "A9", "E6", "A8")
	pt, why := Choose(Hunter{}, b, goban.Black)
	if got := goban.FormatCoord(pt, 9); got != "E4" {
		t.Fatalf("want E4 capture, got %s (%s)", got, why)
	}
}

func TestCenterOpensAtTengen(t *testing.T) {
	b, _ := goban.NewBoard(9)
	pt, why := Choose(Center{}, b, goban.Black)
	if got := goban.FormatCoord(pt, 9); got != "E5" {
		t.Fatalf("want E5 opening, got %s (%s)", got, why)
	}
	if why != "takes tengen" {
		t.Fatalf("unexpected reason: %q", why)
	}
}

func TestChoosePlainBotPass(t *testing.T) {
	b, _ := goban.NewBoard(9)
	pt, why := Choose(stubPassBot{}, b, goban.Black)
	if pt != goban.NoPoint {
		t.Fatalf("want NoPoint, got %v", pt)
	}
	if why != "passes" {
		t.Fatalf("want passes reason, got %q", why)
	}
}

func TestBuiltInBotsLegalAndDeterministic(t *testing.T) {
	pairs := [][2]Bot{
		{Tactical{}, Hunter{}},
		{Hunter{}, Center{}},
		{Center{}, Tactical{}},
	}
	for pi, pair := range pairs {
		b1, _ := goban.NewBoard(9)
		b2, _ := goban.NewBoard(9)
		for ply := 0; ply < 30 && !b1.IsOver(); ply++ {
			active := pair[ply%2]
			p1 := active.Move(b1, b1.Turn)
			p2 := active.Move(b2, b2.Turn)
			if p1 != p2 {
				t.Fatalf("pair %d ply %d non-deterministic: %v vs %v", pi, ply, p1, p2)
			}
			if p1 == goban.NoPoint {
				if err := b1.Pass(); err != nil {
					t.Fatal(err)
				}
				if err := b2.Pass(); err != nil {
					t.Fatal(err)
				}
				continue
			}
			if _, err := b1.Play(p1.X, p1.Y); err != nil {
				t.Fatalf("pair %d ply %d illegal move %v: %v", pi, ply, p1, err)
			}
			if _, err := b2.Play(p2.X, p2.Y); err != nil {
				t.Fatal(err)
			}
		}
	}
}
