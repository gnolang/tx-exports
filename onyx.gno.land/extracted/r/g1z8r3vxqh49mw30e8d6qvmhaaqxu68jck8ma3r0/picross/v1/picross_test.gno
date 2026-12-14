package picross

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
)

// mugSolution is the picture of puzzle #0 (day #0, revealed after day #0).
const mugSolution = "........../.xxxxxxx../.x.x.x.x../.xxxxxxx../.x.....xxx/.x.....x.x/.x.....x.x/.x.....xxx/.xxxxxxx../..xxxxx..."

// heartSolution is the picture of puzzle #4.
const heartSolution = "........../.xx....xx./xxxx..xxxx/xxxxxxxxxx/xxxxxxxxxx/.xxxxxxxx./..xxxxxx../...xxxx.../....xx..../.........."

func resetState() {
	days = avl.NewTree()
	players = avl.NewTree()
	totalSolves = 0
}

func TestSeedPuzzles(t *testing.T) {
	uassert.Equal(t, 16, PuzzleCount())
	for _, p := range puzzles {
		uassert.Equal(t, 10, p.W)
		uassert.Equal(t, 10, p.H)
		uassert.True(t, p.Title != "")
	}
}

func TestVerifyByClues(t *testing.T) {
	p := puzzles[0]
	grid, err := parseGrid(mugSolution, p.W, p.H)
	urequire.NoError(t, err)
	urequire.NoError(t, p.Verify(grid))

	// flip one cell: must fail with a helpful message
	bad := []byte(mugSolution)
	bad[0] = 'x'
	grid, err = parseGrid(string(bad), p.W, p.H)
	urequire.NoError(t, err)
	err = p.Verify(grid)
	urequire.Error(t, err)
	uassert.True(t, strings.Contains(err.Error(), "row 1"))
}

func TestVerifyAcceptsAnyValidGrid(t *testing.T) {
	// A 5x5 puzzle with two valid solutions: any of them must be accepted.
	id, err := addPuzzle("Diagonal", "↘", "1;1;0;0;0", "1;1;0;0;0")
	urequire.NoError(t, err)
	p := puzzles[id]
	g1, _ := parseGrid("x..../.x.../...../...../.....", 5, 5)
	g2, _ := parseGrid(".x.../x..../...../...../.....", 5, 5)
	uassert.NoError(t, p.Verify(g1))
	uassert.NoError(t, p.Verify(g2))
	puzzles = puzzles[:id] // drop test puzzle
}

func TestParseGrid(t *testing.T) {
	_, err := parseGrid("xx", 10, 10)
	uassert.Error(t, err)
	_, err = parseGrid(strings.Repeat("x", 101), 10, 10)
	uassert.Error(t, err)
	_, err = parseGrid(strings.Repeat("?", 100), 10, 10)
	uassert.Error(t, err)
	// alternative alphabets and separators
	g, err := parseGrid("#.1-_\n0 x,X/.|.", 5, 2)
	urequire.NoError(t, err)
	uassert.True(t, g[0][0] && !g[0][1] && g[0][2] && !g[0][3] && !g[0][4])
	uassert.True(t, !g[1][0] && g[1][1] && g[1][2] && !g[1][3] && !g[1][4])
}

func TestParseCluesAndAddPuzzleValidation(t *testing.T) {
	_, err := addPuzzle("x", "", "1;1;1;1", "1;1;1;1")
	uassert.Error(t, err) // too small
	_, err = addPuzzle("x", "", "6;0;0;0;0", "1;1;1;1;1")
	uassert.Error(t, err) // does not fit
	_, err = addPuzzle("x", "", "1;0;0;0;0", "1;1;0;0;0")
	uassert.Error(t, err) // sums differ
	_, err = addPuzzle("x", "", "1 0;0;0;0;0", "1;0;0;0;0")
	uassert.Error(t, err) // 0 must be alone
	uassert.Equal(t, 16, PuzzleCount())
}

func TestSubmitScoringAndStreaks(cur realm, t *testing.T) {
	resetState()
	r := submit(alice, 0, mugSolution, 100, 1000)
	uassert.Equal(t, 1, r.solve.Rank)
	uassert.Equal(t, 15, r.solve.Points) // 10 + first bonus 5
	r = submit(bob, 0, mugSolution, 101, 1001)
	uassert.Equal(t, 2, r.solve.Rank)
	uassert.Equal(t, 13, r.solve.Points)
	r = submit(carol, 0, mugSolution, 102, 1002)
	uassert.Equal(t, 11, r.solve.Points)
	r = submit(dave, 0, mugSolution, 103, 1003)
	uassert.Equal(t, 10, r.solve.Points)

	// double submit is refused
	uassert.PanicsWithMessage(t, cur, "you already solved day #0, come back tomorrow", func() {
		submit(alice, 0, mugSolution, 104, 1004)
	})
	// wrong answer is refused
	uassert.PanicsContains(t, cur, "wrong solution", func() {
		submit(alice, 4, mugSolution, 105, 1005)
	})

	// alice continues her streak on day 1 and 2 (rotation: day n -> puzzle n)
	p1 := PuzzleForDay(1)
	uassert.Equal(t, 1, p1.ID)
	day4 := PuzzleForDay(4)
	uassert.Equal(t, "Heart", day4.Title)
	r = submit(alice, 4, heartSolution, 200, 2000)
	uassert.Equal(t, 1, r.player.Streak) // gap: streak restarted
	pl := getPlayer(alice)
	uassert.Equal(t, 2, pl.Solves)
	uassert.Equal(t, 2, pl.Firsts)
	uassert.Equal(t, 30, pl.Points)
	uassert.Equal(t, 5, totalSolves)

	// the first accepted grid is stored as the day's picture
	uassert.Equal(t, mugSolution, getDay(0).Picture)
}

func TestStreakBonus(t *testing.T) {
	resetState()
	// fake consecutive days by pinning the mug puzzle to each day
	for n := 0; n < 8; n++ {
		days.Set(dayKey(n), &Day{N: n, PuzzleID: 0})
	}
	var last submitResult
	for n := 0; n < 8; n++ {
		last = submit(bob, n, mugSolution, int64(n), int64(n))
	}
	uassert.Equal(t, 8, last.player.Streak)
	uassert.Equal(t, 8, last.player.BestStreak)
	// 10 base + 5 first + 5 capped streak bonus
	uassert.Equal(t, 20, last.solve.Points)
}

func TestSubmitCrossing(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, 0, Today())
	msg := Submit(cross(cur), mugSolution)
	uassert.True(t, strings.Contains(msg, "rank #1"), msg)
	uassert.Equal(t, "correct! submit it with Submit", Check(mugSolution))
	uassert.True(t, strings.HasPrefix(Check(heartSolution), "not yet"))

	home := Render("")
	uassert.True(t, strings.Contains(home, "Tavern Picross"))
	uassert.True(t, strings.Contains(home, "Today's puzzle"))
	uassert.True(t, strings.Contains(home, "+15"))
	uassert.False(t, strings.Contains(home, "Tavern Mug"), "title must stay hidden today")

	uassert.True(t, strings.Contains(Render("p/"+alice.String()), "| 15 | 1 | 1 |"))
	uassert.True(t, strings.Contains(Render("leaderboard"), "| 1 | "))
	uassert.True(t, strings.Contains(Render("check/"+mugSolution), "Correct!"))
	uassert.True(t, strings.Contains(Render("check/"+heartSolution), "Not yet"))
	uassert.True(t, strings.Contains(Render("check/abc"), "Invalid grid"))
	uassert.True(t, strings.Contains(Render("archive"), "first day"))
	uassert.True(t, strings.Contains(Render("rules"), "Scoring"))
	uassert.True(t, strings.Contains(Render("nope"), "not found"))
}

func TestAdmin(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "unauthorized: admin only", func() {
		AddPuzzle(cross(cur), "Dot", "•", "1;0;0;0;0", "1;0;0;0;0")
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	id := AddPuzzle(cross(cur), "Dot", "•", "1;0;0;0;0", "1;0;0;0;0")
	uassert.Equal(t, 16, id)
	uassert.Equal(t, 17, PuzzleCount())
	SetAdmin(cross(cur), bob)
	uassert.Equal(t, bob, Admin())
}
