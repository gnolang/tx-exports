package lode

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// shortestRoute finds a fewest-steps route from start to ladder without digging.
func shortestRoute(c string) string {
	s, e := strings.IndexByte(c, Start), strings.IndexByte(c, Exit)
	prev := make([]int, len(c))
	for i := range prev {
		prev[i] = -2
	}
	prev[s] = -1
	q := []int{s}
	for len(q) > 0 {
		i := q[0]
		q = q[1:]
		if i == e {
			break
		}
		for _, n := range neighbours(i%W, i/W) {
			if prev[n] == -2 && c[n] != Rock && c[n] != Geode {
				prev[n] = i
				q = append(q, n)
			}
		}
	}
	route := ""
	for at := e; prev[at] != -1; at = prev[at] {
		p := prev[at]
		switch at - p {
		case 1:
			route = "R" + route
		case -1:
			route = "L" + route
		case W:
			route = "D" + route
		default:
			route = "U" + route
		}
	}
	return route
}

func TestSubmitRanksAndRecords(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")
	day := Today()
	c := Cave(day)
	route := shortestRoute(c)
	want, err := Simulate(c, route)
	uassert.Equal(t, "", err)
	uassert.Equal(t, Escaped, want.Status)

	// Alice escapes first; Bob matches her score later; Carol's lantern goes out.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, want.Score, Submit(cross(cur), route))
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, want.Score, Submit(cross(cur), strings.ToLower(route)))
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.Equal(t, 0, Submit(cross(cur), strings.Repeat("RL", 15)))

	board := Board(day)
	uassert.Equal(t, 3, len(board))
	uassert.Equal(t, string(alice), string(board[0].Player)) // tie goes to the earlier run
	uassert.Equal(t, string(bob), string(board[1].Player))
	uassert.Equal(t, string(carol), string(board[2].Player))
	uassert.Equal(t, 0, board[2].Score)

	// A worse retry counts as a try but keeps the best.
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), strings.Repeat("RL", 15))
	board = Board(day)
	uassert.Equal(t, string(alice), string(board[0].Player))
	uassert.Equal(t, 2, board[0].Attempts)
	uassert.Equal(t, want.Score, board[0].Score)

	p := GetPlayer(alice)
	uassert.Equal(t, 2, p.Runs)
	uassert.Equal(t, 1, p.Escapes)
	uassert.Equal(t, 1, p.LanternOut)
	uassert.Equal(t, 1, p.DaysPlayed)
	uassert.Equal(t, 1, p.Streak)

	runsN, playersN := Totals()
	uassert.Equal(t, 4, runsN)
	uassert.Equal(t, 3, playersN)
	uassert.Equal(t, route, GetRun(1).Route)
	uassert.Equal(t, route, GetRun(2).Route) // stored in capitals

	// Rule-breaking routes are refused and leave no trace.
	uassert.AbortsWithMessage(t, cur, "the route walks out of the cave", func() { Submit(cross(cur), "L") })
	uassert.AbortsWithMessage(t, cur, "use only the letters U, D, L and R", func() { Submit(cross(cur), "R?") })
	runsN, _ = Totals()
	uassert.Equal(t, 4, runsN)
}

func TestJSONAndPages(cur realm, t *testing.T) {
	day := Today()
	route := shortestRoute(Cave(day))
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("dave")))
	Submit(cross(cur), route)

	uassert.True(t, strings.HasPrefix(StateJSON(), `{"day":`+itoa(day)+`,"cave":"`+Cave(day)+`"`))
	uassert.True(t, strings.Contains(BoardJSON(day), `"player":"`+string(testutils.TestAddress("dave"))+`"`))
	uassert.Equal(t, "null", PlayerJSON(testutils.TestAddress("nobody")))
	uassert.True(t, strings.Contains(PlayerJSON(testutils.TestAddress("dave")), `"runs":1`))

	home := Render("")
	uassert.True(t, strings.Contains(home, "Lantern & Lode"))
	uassert.True(t, strings.Contains(home, "$help&func=Submit"))
	uassert.True(t, strings.Contains(Render("day/"+itoa(day)), "Cave #"+itoa(day)))
	uassert.True(t, strings.Contains(Render("run/1"), "👣"))
	uassert.True(t, strings.Contains(Render("player/"+string(testutils.TestAddress("dave"))), "Runs"))
	uassert.True(t, strings.Contains(Render("nope"), "Not found"))
}
