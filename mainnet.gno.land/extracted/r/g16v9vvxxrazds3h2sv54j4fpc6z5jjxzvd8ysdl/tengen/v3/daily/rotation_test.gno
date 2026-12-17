package daily

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func nextDay() {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(24 * time.Hour)
	ctx.Height += 17280
	testing.SetContext(ctx)
}

func wrongLegalAnswer(p Puzzle) string {
	b, _, _ := goban.DecodeSGF(p.SGF)
	for _, m := range b.LegalMoves() {
		if c := goban.FormatCoord(m, b.Size); c != p.Solution {
			return c
		}
	}
	return ""
}

func TestDailyRotationShowsEveryPuzzleOncePerCycle(t *testing.T) {
	seen := map[int]bool{}
	first := GetTodayPuzzle().ID
	for i := 0; i < PuzzleCount(); i++ {
		id := GetTodayPuzzle().ID
		uassert.False(t, seen[id], "puzzle repeated inside one cycle")
		seen[id] = true
		nextDay()
	}
	uassert.Equal(t, PuzzleCount(), len(seen))
	uassert.Equal(t, first, GetTodayPuzzle().ID, "cycle wraps after every puzzle was shown")
}

func TestArchiveRejectsUnknownPuzzleAndCountsEachSolveOnce(cur realm, t *testing.T) {
	resetDailyState()
	dan := testutils.TestAddress("dan")
	testing.SetRealm(testing.NewUserRealm(dan))
	uassert.AbortsWithMessage(t, cur, "daily: puzzle not found", func() { SolvePuzzle(cross(cur), 999, "A1") })

	p := CuratedPuzzles[3]
	uassert.False(t, SolvePuzzle(cross(cur), p.ID, wrongLegalAnswer(p)))
	uassert.Equal(t, 0, GetStats(dan).TotalSolved)
	uassert.True(t, SolvePuzzle(cross(cur), p.ID, p.Solution))
	uassert.True(t, SolvePuzzle(cross(cur), p.ID, p.Solution))
	uassert.Equal(t, 1, GetStats(dan).TotalSolved)
}

func TestArchivePracticeDoesNotTouchTheDailyStreak(cur realm, t *testing.T) {
	resetDailyState()
	erin := testutils.TestAddress("erin")
	testing.SetRealm(testing.NewUserRealm(erin))
	today := GetTodayPuzzle()
	uassert.True(t, SolvePuzzle(cross(cur), today.ID, today.Solution))
	st := GetStats(erin)
	uassert.Equal(t, 0, st.CurrentStreak)
	uassert.Equal(t, 1, st.TotalSolved)
	// The daily answer is still available and starts the streak; the puzzle is not counted twice.
	uassert.True(t, SolveDaily(cross(cur), today.Solution))
	st = GetStats(erin)
	uassert.Equal(t, 1, st.CurrentStreak)
	uassert.Equal(t, 1, st.TotalSolved)
}

func TestStreakTableRanksLongestCurrentStreakFirst(cur realm, t *testing.T) {
	resetDailyState()
	fay := testutils.TestAddress("fay")
	gus := testutils.TestAddress("gus")

	p := GetTodayPuzzle()
	testing.SetRealm(testing.NewUserRealm(fay))
	uassert.True(t, SolveDaily(cross(cur), p.Solution))
	testing.SetRealm(testing.NewUserRealm(gus))
	uassert.True(t, SolveDaily(cross(cur), p.Solution))

	nextDay()
	p2 := GetTodayPuzzle()
	testing.SetRealm(testing.NewUserRealm(gus))
	uassert.True(t, SolveDaily(cross(cur), p2.Solution))
	testing.SetRealm(testing.NewUserRealm(fay))
	uassert.False(t, SolveDaily(cross(cur), wrongLegalAnswer(p2)))

	table := renderStreakTable(10)
	gusAt := strings.Index(table, gus.String())
	fayAt := strings.Index(table, fay.String())
	uassert.True(t, gusAt > 0 && fayAt > 0, table)
	uassert.True(t, gusAt < fayAt, "streak 2 ranks above streak 0")
	uassert.Equal(t, 2, GetStats(gus).CurrentStreak)
	uassert.Equal(t, 0, GetStats(fay).CurrentStreak)
	uassert.Equal(t, 1, GetStats(fay).BestStreak)
}

func TestUnknownSolverHasEmptyStats(t *testing.T) {
	resetDailyState()
	st := GetStats(testutils.TestAddress("nobody"))
	uassert.Equal(t, 0, st.TotalSolved)
	uassert.Equal(t, 0, st.CurrentStreak)
	uassert.Equal(t, int64(0), st.LastDailyDay)
}
