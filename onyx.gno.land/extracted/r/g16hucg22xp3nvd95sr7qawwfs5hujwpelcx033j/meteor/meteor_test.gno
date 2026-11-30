package meteor

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Tests share realm state, so every test uses its own players and days
// and only asserts on its own entries, never on global counts that
// other tests could change.

// findPlayer returns the board entry for one player, if present.
func findPlayer(board []scoreEntry, name string) (scoreEntry, bool) {
	for _, e := range board {
		if e.Player == name {
			return e, true
		}
	}
	return scoreEntry{}, false
}

// countPlayer returns how many entries one player has on a board.
func countPlayer(board []scoreEntry, name string) int {
	n := 0
	for _, e := range board {
		if e.Player == name {
			n++
		}
	}
	return n
}

func TestSubmitAndTop(t *testing.T) {
	SubmitScore("g1alice", 1500, "astra", "")
	SubmitScore("g1bob", 2500, "raven", "")
	SubmitScore("g1carol", 900, "zero", "")
	top := GetTop()
	ia, ib, ic := -1, -1, -1
	for i, e := range top {
		if e.Player == "g1alice" {
			ia = i
		}
		if e.Player == "g1bob" {
			ib = i
		}
		if e.Player == "g1carol" {
			ic = i
		}
	}
	uassert.Equal(t, true, ib >= 0 && ia >= 0 && ic >= 0, "all three on the board")
	uassert.Equal(t, true, ib < ia && ia < ic, "best first: bob, alice, carol")
	bob, _ := findPlayer(top, "g1bob")
	uassert.Equal(t, 2500, bob.Score, "bob score kept")
	uassert.Equal(t, "raven", bob.Character, "bob character kept")
}

func TestOnlyBestPerPlayer(t *testing.T) {
	SubmitScore("g1dave", 1000, "astra", "")
	SubmitScore("g1dave", 800, "astra", "")
	dave, _ := findPlayer(GetTop(), "g1dave")
	uassert.Equal(t, 1000, dave.Score, "worse re-submit changes nothing")
	SubmitScore("g1dave", 1200, "raven", "")
	uassert.Equal(t, 1, countPlayer(GetTop(), "g1dave"), "one entry per player")
	dave, _ = findPlayer(GetTop(), "g1dave")
	uassert.Equal(t, 1200, dave.Score, "better re-submit replaces")
	uassert.Equal(t, "raven", dave.Character, "character updates with the better run")
}

func TestBoardCapsAtTen(t *testing.T) {
	// Scores far above every other test's, so these twelve own the
	// top of the board no matter which order tests run in.
	for i := 1; i <= 12; i++ {
		SubmitScore("g1cap"+strings.Repeat("x", i), 10000+i*100, "astra", "")
	}
	top := GetTop()
	uassert.Equal(t, 10, len(top), "board caps at 10")
	uassert.Equal(t, 11200, top[0].Score, "top score kept")
	uassert.Equal(t, 10300, top[9].Score, "lowest kept is 10300, 10100 and 10200 dropped")
	_, low1 := findPlayer(top, "g1capx")
	uassert.Equal(t, false, low1, "lowest scorer dropped from the board")
}

func TestDailyBoardSeparate(t *testing.T) {
	day := "METEOR-2026-11-30"
	SubmitScore("g1erin", 2000, "zero", day)
	SubmitScore("g1erin", 5000, "zero", "")
	d := GetDaily(day)
	uassert.Equal(t, 1, len(d), "one daily entry")
	uassert.Equal(t, 2000, d[0].Score, "daily score separate from classic")
	uassert.Equal(t, day, d[0].DayID, "daily entry keeps its day id")
	uassert.Equal(t, 0, len(GetDaily("METEOR-2026-12-01")), "other day is empty")
}

func TestRejectsBadInput(t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for bad input")
		}
	}()
	SubmitScore("", 100, "astra", "")
}

func TestRejectsBadScore(t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for score 0")
		}
	}()
	SubmitScore("g1frank", 0, "astra", "")
}

func TestRejectsBadCharacter(t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for unknown character")
		}
	}()
	SubmitScore("g1grace", 100, "pikachu", "")
}

func TestRejectsBadDayID(t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for bad day id")
		}
	}()
	SubmitScore("g1heidi", 100, "astra", "yesterday")
}

func TestRender(t *testing.T) {
	// Score above the cap test's range so it lands in the top 10.
	SubmitScore("g1ivan", 15000, "astra", "")
	out := Render("")
	uassert.Equal(t, true, strings.Contains(out, "Meteor Rush leaderboard"), "render has title")
	uassert.Equal(t, true, strings.Contains(out, "g1ivan"), "render lists the player")
	uassert.Equal(t, true, strings.Contains(out, "15000"), "render lists the score")
	dayOut := Render("daily/METEOR-2026-12-25")
	uassert.Equal(t, true, strings.Contains(dayOut, "No runs yet"), "empty daily board says so")
	badOut := Render("daily/nope")
	uassert.Equal(t, true, strings.Contains(badOut, "bad day id"), "bad day id is a plain error line")
}
