package daily

import (
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetDailyState() {
	statsByAddr = avl.NewTree()
	dailySolves = avl.NewTree()
}

func TestAllCuratedPuzzlesValidAndLegal(t *testing.T) {
	uassert.Equal(t, 14, PuzzleCount())
	for _, p := range CuratedPuzzles {
		b, _, err := goban.DecodeSGF(p.SGF)
		uassert.NoError(t, err, p.Title)
		pt, err := goban.ParseCoord(p.Solution, b.Size)
		uassert.NoError(t, err, p.Title)
		_, err = b.Play(pt.X, pt.Y)
		uassert.NoError(t, err, p.Title+" solution "+p.Solution)
	}
}

func TestPuzzle5SnapbackAndPuzzle14TripleCapture(t *testing.T) {
	// Puzzle 5: throw-in B9, White captures A9, Black snaps back B9 capturing 5 stones.
	b5, _, err := goban.DecodeSGF(CuratedPuzzles[4].SGF)
	uassert.NoError(t, err)
	_, err = b5.PlayCoord("B9")
	uassert.NoError(t, err)
	cap1, err := b5.PlayCoord("A9")
	uassert.NoError(t, err)
	uassert.Equal(t, 1, len(cap1))
	cap2, err := b5.PlayCoord("B9")
	uassert.NoError(t, err)
	uassert.Equal(t, 5, len(cap2))

	// Puzzle 14: E9 captures 3 White stones simultaneously.
	b14, _, err := goban.DecodeSGF(CuratedPuzzles[13].SGF)
	uassert.NoError(t, err)
	cap3, err := b14.PlayCoord("E9")
	uassert.NoError(t, err)
	uassert.Equal(t, 3, len(cap3))
}

func TestSolveDailyStreakAndDuplicateGuard(cur realm, t *testing.T) {
	resetDailyState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	p := GetTodayPuzzle()
	testing.SetRealm(testing.NewUserRealm(alice))

	// Bob answers with a wrong legal move: false, and today's single answer is used up.
	b, _, _ := goban.DecodeSGF(p.SGF)
	wrong := ""
	for _, m := range b.LegalMoves() {
		c := goban.FormatCoord(m, b.Size)
		if c != p.Solution {
			wrong = c
			break
		}
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.False(t, SolveDaily(cross(cur), wrong))
	uassert.Equal(t, 0, GetStats(bob).TotalSolved)
	uassert.AbortsWithMessage(t, cur, "daily: already answered today's puzzle; a new one opens at 00:00 UTC", func() {
		SolveDaily(cross(cur), p.Solution)
	})

	// Alice's correct answer increments streak and total solved.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.True(t, SolveDaily(cross(cur), p.Solution))
	st := GetStats(alice)
	uassert.Equal(t, 1, st.CurrentStreak)
	uassert.Equal(t, 1, st.BestStreak)
	uassert.Equal(t, 1, st.TotalSolved)

	// Cannot solve twice on the same UTC day.
	uassert.AbortsWithMessage(t, cur, "daily: already solved today's puzzle", func() {
		SolveDaily(cross(cur), p.Solution)
	})

	// Advance 1 day (17280 blocks * 5s = 86400s) -> streak continues to 2!
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(24 * time.Hour)
	ctx.Height += 17280
	testing.SetContext(ctx)

	pDay2 := GetTodayPuzzle()
	uassert.True(t, pDay2.ID != p.ID)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.True(t, SolveDaily(cross(cur), pDay2.Solution))
	st2 := GetStats(alice)
	uassert.Equal(t, 2, st2.CurrentStreak)
	uassert.Equal(t, 2, st2.BestStreak)
	uassert.Equal(t, 2, st2.TotalSolved)

	// Advance 2 days (skip a day) -> Bob solves once (streak 1), Alice resets to 1 (BestStreak remains 2).
	ctx = testing.GetContext()
	ctx.Time = ctx.Time.Add(48 * time.Hour)
	ctx.Height += 34560
	testing.SetContext(ctx)

	pDay4 := GetTodayPuzzle()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.True(t, SolveDaily(cross(cur), pDay4.Solution))
	st4 := GetStats(alice)
	uassert.Equal(t, 1, st4.CurrentStreak)
	uassert.Equal(t, 2, st4.BestStreak)
	uassert.Equal(t, 3, st4.TotalSolved)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.True(t, SolveDaily(cross(cur), pDay4.Solution))
	uassert.Equal(t, 1, GetStats(bob).CurrentStreak)
}

func TestWrongDailyAnswerEndsStreakAndIllegalMovesDoNotCount(cur realm, t *testing.T) {
	resetDailyState()
	carol := testutils.TestAddress("carol")
	testing.SetRealm(testing.NewUserRealm(carol))

	p := GetTodayPuzzle()
	uassert.True(t, SolveDaily(cross(cur), p.Solution))
	uassert.Equal(t, 1, GetStats(carol).CurrentStreak)

	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(24 * time.Hour)
	ctx.Height += 17280
	testing.SetContext(ctx)

	p2 := GetTodayPuzzle()
	b, _, _ := goban.DecodeSGF(p2.SGF)
	// An occupied intersection is an illegal move: it aborts and the answer is not used.
	occupied := ""
	for y := 0; y < b.Size && occupied == ""; y++ {
		for x := 0; x < b.Size; x++ {
			if b.At(x, y) != goban.Empty {
				occupied = goban.FormatCoord(goban.Point{X: x, Y: y}, b.Size)
				break
			}
		}
	}
	uassert.AbortsWithMessage(t, cur, "goban: intersection is already occupied", func() {
		SolveDaily(cross(cur), occupied)
	})
	uassert.Equal(t, 1, GetStats(carol).CurrentStreak)

	wrong := ""
	for _, m := range b.LegalMoves() {
		if c := goban.FormatCoord(m, b.Size); c != p2.Solution {
			wrong = c
			break
		}
	}
	uassert.False(t, SolveDaily(cross(cur), wrong))
	st := GetStats(carol)
	uassert.Equal(t, 0, st.CurrentStreak)
	uassert.Equal(t, 1, st.BestStreak)
	uassert.AbortsWithMessage(t, cur, "daily: already answered today's puzzle; a new one opens at 00:00 UTC", func() {
		SolveDaily(cross(cur), p2.Solution)
	})
}

func TestSolveArchivePuzzleAndRenderRoutes(cur realm, t *testing.T) {
	resetDailyState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.True(t, SolvePuzzle(cross(cur), 6, "D4"))
	uassert.Equal(t, 1, GetStats(alice).TotalSolved)
	uassert.Equal(t, 0, GetStats(alice).CurrentStreak) // archive doesn't alter daily streak

	// Solving same archive puzzle again does not double-count TotalSolved.
	uassert.True(t, SolvePuzzle(cross(cur), 6, "D4"))
	uassert.Equal(t, 1, GetStats(alice).TotalSolved)

	uassert.AbortsWithMessage(t, cur, "daily: puzzle not found", func() {
		SolvePuzzle(cross(cur), 999, "D4")
	})

	home := Render("")
	uassert.True(t, strings.Contains(home, "Tengen Daily Tsumego"))
	uassert.True(t, strings.Contains(home, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(home, `exec="SolveDaily"`))
	// Today's home page must NOT leak today's solution!
	p := TodayPuzzle()
	uassert.False(t, strings.Contains(home, p.Explanation))

	arch := Render("archive")
	uassert.True(t, strings.Contains(arch, "Straight-Three Vital Point"))
	uassert.True(t, strings.Contains(arch, "Triple Simultaneous Capture"))

	pPage := Render("puzzle/" + strconv.Itoa(p.ID))
	uassert.True(t, strings.Contains(pPage, p.Title))
	uassert.True(t, strings.Contains(pPage, `exec="SolvePuzzle"`))

	streaks := Render("streaks")
	uassert.True(t, strings.Contains(streaks, alice.String()))

	nf := Render("missing/**x**")
	uassert.True(t, strings.Contains(nf, "Not Found"))
	uassert.False(t, strings.Contains(nf, "**x**"))
}

func TestDailyPageStatesTheOneAnswerRule(t *testing.T) {
	resetDailyState()
	out := Render("")
	uassert.True(t, strings.Contains(out, "One answer per address per UTC day"))
}

func TestDailyTitleShowsTheDate(t *testing.T) {
	out := Render("")
	want := "Tengen Daily Tsumego — " + time.Unix(TodayDay()*86400, 0).UTC().Format("Monday 2 January 2006")
	if !strings.Contains(out, want) {
		t.Fatalf("daily title should show the date, got: %s", out[:120])
	}
	if strings.Contains(out, "Day #") {
		t.Fatalf("daily title should not show a day number")
	}
}
