package dojo

import (
	"strings"
	"testing"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

func reset() {
	games = avl.NewTree()
	nextID = 1
	playerWins, engineWins, totalPlies = 0, 0, 0
	activeByPly = map[string]int{}
}

func TestEngineAnswersInSameTransaction(cur realm, t *testing.T) {
	reset()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewGame(cross(cur), "black")
	reply := Play(cross(cur), id, "E5")
	g := mustGame(id)
	uassert.Equal(t, 2, g.Board.MoveCount())
	uassert.True(t, g.Board.Turn == goban.Black) // back to the player
	uassert.True(t, reply != "" && reply != "E5")
	uassert.Equal(t, 2, len(g.Reasons))
}

func TestEngineOpensWhenPlayerTakesWhite(cur realm, t *testing.T) {
	reset()
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(bob))
	id := NewGame(cross(cur), "white")
	g := mustGame(id)
	uassert.Equal(t, 1, g.Board.MoveCount())
	uassert.True(t, g.Board.Turn == goban.White)
}

func TestOneOpenGameAndOwnershipGuards(cur realm, t *testing.T) {
	reset()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewGame(cross(cur), "black")
	uassert.AbortsWithMessage(t, cur, "dojo: you already have an open game #1; finish or resign it first", func() {
		NewGame(cross(cur), "black")
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "dojo: not your game", func() { Play(cross(cur), id, "E5") })
	uassert.AbortsWithMessage(t, cur, "dojo: not your game", func() { Resign(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	Resign(cross(cur), id)
	g := mustGame(id)
	uassert.True(t, g.Over)
	uassert.Equal(t, "W+R", g.Result)
	uassert.Equal(t, 0, OpenGame(alice))
	// A new game is allowed after resigning.
	uassert.Equal(t, 2, NewGame(cross(cur), "black"))
}

func TestIllegalMoveIsRefusedAndStateUnchanged(cur realm, t *testing.T) {
	reset()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewGame(cross(cur), "black")
	Play(cross(cur), id, "E5")
	g := mustGame(id)
	before := g.Board.MoveCount()
	uassert.AbortsWithMessage(t, cur, "dojo: goban: intersection is already occupied", func() { Play(cross(cur), id, "E5") })
	uassert.Equal(t, before, g.Board.MoveCount())
}

func TestFullGameEndsScoredAndCounted(cur realm, t *testing.T) {
	reset()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewGame(cross(cur), "black")
	g := mustGame(id)
	// The player always plays the engine's own suggestion for Black, then passes when
	// the engine would; the game must end, be scored and update the record.
	for i := 0; i < 200 && !g.Over; i++ {
		ch := engineSuggest(g)
		Play(cross(cur), id, ch)
	}
	urequire.True(t, g.Over)
	uassert.True(t, strings.HasPrefix(g.Result, "B+") || strings.HasPrefix(g.Result, "W+") || g.Result == "Jigo")
	pw, ew, plies := Stats()
	uassert.Equal(t, 1, pw+ew)
	uassert.Equal(t, g.Board.MoveCount(), plies)
	uassert.True(t, strings.Contains(Render("game/1"), "Result: "+g.Result))
	uassert.True(t, strings.Contains(Render(""), "Players "))
}

func engineSuggest(g *game) string {
	ch := suggestFor(g.Board)
	if ch == "" {
		return "pass"
	}
	return ch
}

func TestBoardHandedOutIsACopy(cur realm, t *testing.T) {
	reset()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewGame(cross(cur), "black")
	Play(cross(cur), id, "E5")

	b := GetBoard(id)
	urequire.NoError(t, b.Pass())
	uassert.Equal(t, 3, b.MoveCount())

	g := GetGame(id)
	uassert.Equal(t, 2, g.Moves)
	uassert.Equal(t, "Black", g.Turn)
	uassert.Equal(t, "Black", g.PlayerColor)
	uassert.Equal(t, 2, GetBoard(id).MoveCount())
}
