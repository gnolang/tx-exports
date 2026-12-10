package refract

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestSeeds(cur realm, t *testing.T) {
	uassert.Equal(t, len(seedPuzzles), PuzzleCount())
	for i, s := range seedPuzzles {
		uassert.True(t, strings.HasPrefix(Check(i+1, s.solution), "ok: "), s.name)
	}
	uassert.True(t, strings.HasPrefix(Check(1, "r999"), "error"))
}

func TestSubmitAndLeaderboard(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	msg := Submit(cross(cur), 1, seedPuzzles[0].solution)
	uassert.True(t, strings.Contains(msg, "Solved First Light"), msg)
	// a clumsy solution: turn mirror there and back costs more
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), 1, seedPuzzles[0].solution)
	Submit(cross(cur), 2, seedPuzzles[1].solution)

	p := puzzles[0]
	uassert.Equal(t, 2, p.Solvers)
	uassert.Equal(t, 1, p.Record)
	v := players.Get(bob.String())
	uassert.Equal(t, 6, v.(*Player).Stars)
	top := topPlayers(10)
	uassert.Equal(t, bob, top[0].Addr)
	uassert.True(t, strings.Contains(LeaderboardJSON(5), bob.String()))
	uassert.True(t, strings.Contains(PlayerJSON(alice.String()), "\"best\":{\"1\":[1,3]}"), PlayerJSON(alice.String()))
	uassert.True(t, strings.Contains(SolvesJSON(1), alice.String()))

}

func TestBadSubmit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("carol")))
	uassert.AbortsContains(t, cur, "", func() { Submit(cross(cur), 1, "") })
	uassert.AbortsContains(t, cur, "no such puzzle", func() { Submit(cross(cur), 999, "r130") })
}

func TestCreatePuzzle(cur realm, t *testing.T) {
	dave := testutils.TestAddress("dave")
	testing.SetRealm(testing.NewUserRealm(dave))
	id := CreatePuzzle(cross(cur), "Dave's Den", "v1;5;3;...............;S01W1-,M310r,T32W-;m0h0", "r311")
	uassert.Equal(t, len(seedPuzzles)+1, id)
	uassert.Equal(t, dave, puzzles[id-1].Creator)
	uassert.True(t, strings.Contains(Render(""), "Dave's Den"))
	uassert.True(t, strings.Contains(Render("puzzle/"+itoa(id)), "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(Render("player/"+dave.String()), "puzzles made"))
	uassert.AbortsContains(t, cur, "already solved", func() {
		CreatePuzzle(cross(cur), "Too Easy", "v1;5;3;...............;S01W1-,T41W-;m0h0", "")
	})
	uassert.AbortsContains(t, cur, "name", func() {
		CreatePuzzle(cross(cur), "<script>", "v1;5;3;...............;S01W1-,M310r,T32W-;m0h0", "r311")
	})
	uassert.AbortsContains(t, cur, "only the admin", func() { SetHidden(cross(cur), id, true) })
	testing.SetRealm(testing.NewUserRealm(admin))
	SetHidden(cross(cur), id, true)
	uassert.False(t, strings.Contains(Render(""), "Dave's Den"))
}

func TestRecord(cur realm, t *testing.T) {
	// find a seed and beat the creator record is impossible (par is optimal), so
	// check the record stays with the creator at par.
	p := puzzles[2]
	erin := testutils.TestAddress("erin")
	testing.SetRealm(testing.NewUserRealm(erin))
	Submit(cross(cur), 3, seedPuzzles[2].solution)
	uassert.Equal(t, admin, p.Holder)
	uassert.True(t, strings.Contains(StateJSON(), "\"leaders\""))
	uassert.True(t, strings.HasPrefix(Render("api/state"), "{\"count\":"))
	uassert.True(t, strings.Contains(Render("api/solves/3"), erin.String()))
	uassert.Equal(t, "null", Render("api/puzzle/0"))
	uassert.True(t, strings.Contains(Render("make"), "CreatePuzzle"))
}

func itoa(n int) string {
	s := ""
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}
