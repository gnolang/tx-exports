package kiforahall

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1sxrhkjssta3hz5ulypy05vmcj44nk7a5fnm6wz/goban"
	"gno.land/p/nt/testutils/v0"
)

// Every puzzle's answer must capture strictly more stones than any other
// legal black move — so each puzzle has exactly one best answer.
func TestPuzzlesHaveUniqueBestAnswer(t *testing.T) {
	for n := 1; n <= len(puzzles); n++ {
		best, bestAt, ties := -1, "", 0
		for y := 0; y < duelSize; y++ {
			for x := 0; x < duelSize; x++ {
				b := PuzzleBoard(n)
				if b.At(x, y) != goban.Empty {
					continue
				}
				c, err := b.Place(x, y, goban.Black)
				if err != nil {
					continue
				}
				if c > best {
					best, bestAt, ties = c, b.Coord(x, y), 1
				} else if c == best {
					ties++
				}
			}
		}
		if best < 1 || ties != 1 || bestAt != puzzles[n-1].Answer {
			t.Fatalf("puzzle %d (%s): best=%s captures=%d ties=%d, answer says %s", n, puzzles[n-1].Title, bestAt, best, ties, puzzles[n-1].Answer)
		}
		for _, r := range puzzles[n-1].Rows {
			if len(r) != duelSize {
				t.Fatalf("puzzle %d has a bad row %q", n, r)
			}
		}
	}
}

func TestAtariDuelFirstCaptureWins(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenDuel(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinDuel(cross(cur), id)
	// black surrounds a white stone in the corner: B9 & A8 after white A9
	moves := []struct {
		who  address
		pt   string
	}{{alice, "B9"}, {bob, "A9"}, {alice, "A8"}}
	for _, m := range moves {
		testing.SetRealm(testing.NewUserRealm(m.who))
		DuelMove(cross(cur), id, m.pt)
	}
	d := mustDuel(id)
	if d.Status != DuelFinished || d.Winner != alice || d.Reason != "capture" {
		t.Fatalf("want alice to win by capture, got %s %s %s", d.Status, d.Winner, d.Reason)
	}
	if !strings.Contains(Render("api/duels"), `"wins":1`) {
		t.Fatalf("leaderboard missing win: %s", Render("api/duels"))
	}
	if !strings.Contains(Render("api/duel/1"), `"board":"wb`) && !strings.Contains(Render("api/duel/1"), `"board":".b`) {
		t.Fatalf("unexpected board json: %s", Render("api/duel/1"))
	}
}

func TestSolveCountsAndStreak(cur realm, t *testing.T) {
	carol := testutils.TestAddress("carol")
	testing.SetRealm(testing.NewUserRealm(carol))
	n := DailyPuzzle()
	if Solve(cross(cur), n, "J1") && puzzles[n-1].Answer != "J1" {
		t.Fatal("wrong answer accepted")
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	if !Solve(cross(cur), n, puzzles[n-1].Answer) {
		t.Fatal("right answer rejected")
	}
	h := hunter(carol)
	if len(h.Solved) != 1 || h.Streak != 1 || h.Attempts != 2 {
		t.Fatalf("unexpected hunter state %+v", h)
	}
	if !strings.Contains(Render("api/hunt/"+carol.String()), `"streak":1`) {
		t.Fatal("hunt json missing progress")
	}
}

func TestBotDuel(cur realm, t *testing.T) {
	dave := testutils.TestAddress("dave")
	testing.SetRealm(testing.NewUserRealm(dave))
	id := BotDuel(cross(cur))
	d := mustDuel(id)
	if !d.Bot || d.Status != DuelActive {
		t.Fatal("bot duel not active")
	}
	// play until the duel ends; the bot must always answer legally
	pts := []string{"E5", "D4", "F6", "C3", "G7", "B2", "H8", "A1", "J9", "E3", "C5", "G5", "E7", "D6", "F4", "H2", "B8", "J1", "A9", "D2"}
	for _, p := range pts {
		if d.Status != DuelActive {
			break
		}
		x, y, _ := d.Game.Board.ParseCoord(p)
		if d.Game.Board.At(x, y) != goban.Empty {
			continue
		}
		before := len(d.Game.Moves)
		testing.SetRealm(testing.NewUserRealm(dave))
		DuelMove(cross(cur), id, p)
		if d.Status == DuelActive && len(d.Game.Moves) != before+2 {
			t.Fatalf("bot did not answer after %s", p)
		}
	}
	if !strings.Contains(Render("api/duel/"+strconv.Itoa(id)), `"bot":true`) {
		t.Fatal("duel json missing bot flag")
	}
	t.Logf("bot duel ended: status=%s winner=%s reason=%s moves=%d", d.Status, d.Winner, d.Reason, len(d.Game.Moves))
}

func TestGnowebPages(cur realm, t *testing.T) {
	erin := testutils.TestAddress("erin")
	testing.SetRealm(testing.NewUserRealm(erin))
	open := OpenDuel(cross(cur))
	testing.SetRealm(testing.NewUserRealm(erin))
	bot := BotDuel(cross(cur))
	testing.SetRealm(testing.NewUserRealm(erin))
	DuelMove(cross(cur), bot, "E5")

	home := Render("")
	for _, want := range []string{"func=OpenDuel", "func=BotDuel", "func=JoinDuel", ":duel/" + strconv.Itoa(bot), ":hunt/"} {
		if !strings.Contains(home, want) {
			t.Fatalf("hall page missing %q", want)
		}
	}
	op := Render("duel/" + strconv.Itoa(open))
	if !strings.Contains(op, "Take the white seat") || !strings.Contains(op, "func=JoinDuel") {
		t.Fatal("open duel page has no join link")
	}
	bp := Render("duel/" + strconv.Itoa(bot))
	for _, want := range []string{"func=DuelMove", "func=ResignDuel", "data:image/svg+xml;base64,", "1.B E5"} {
		if !strings.Contains(bp, want) {
			t.Fatalf("duel page missing %q", want)
		}
	}
	hp := Render("hunt/3")
	if !strings.Contains(hp, "func=Solve") || !strings.Contains(hp, "Pillar") {
		t.Fatal("puzzle page has no answer link")
	}
	if !strings.Contains(Render("hunt"), "Today's puzzle") {
		t.Fatal("hunt shows today's puzzle")
	}
	if !strings.Contains(Render("duel/999"), "Not found") || !strings.Contains(Render("hunt/99"), "Not found") {
		t.Fatal("bad ids should render not found")
	}
}
