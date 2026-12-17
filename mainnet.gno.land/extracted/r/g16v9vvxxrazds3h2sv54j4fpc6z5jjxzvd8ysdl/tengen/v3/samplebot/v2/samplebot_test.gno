package samplebot

import (
	"strings"
	"testing"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/bot"
	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
	"gno.land/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3/arena/v2"
)

func TestCornerBotClaimsStarPointOnEmptyBoard(t *testing.T) {
	b, err := goban.NewBoard(9)
	urequire.NoError(t, err)

	pt, reason := bot.Choose(CornerBot{}, b, goban.Black)
	uassert.True(t, pt != goban.NoPoint, "should not pass on empty board")
	uassert.True(t, b.IsLegal(pt.X, pt.Y), "move must be legal")
	uassert.Equal(t, "claims star point", reason)
}

func TestCornerBotTakesImmediateCapture(t *testing.T) {
	b, err := goban.NewBoard(9)
	urequire.NoError(t, err)

	// Surround White stone at (0,0) leaving only (0,1) open.
	_, err = b.Play(1, 0) // B
	urequire.NoError(t, err)
	_, err = b.Play(0, 0) // W
	urequire.NoError(t, err)

	pt, reason := bot.Choose(CornerBot{}, b, goban.Black)
	uassert.Equal(t, 0, pt.X)
	uassert.Equal(t, 1, pt.Y)
	uassert.Equal(t, "captures opponent stones", reason)
}

func TestRegisterAndPlayInArena(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	Register(cross(cur))
	entry := arena.GetBot(BotID)
	uassert.False(t, entry.BuiltIn)
	uassert.Equal(t, BotName, entry.Name)
	uassert.True(t, strings.HasSuffix(entry.Origin, "/tengen/v3/samplebot/v2"), "origin="+entry.Origin)

	id := arena.StartMatch(cross(cur), BotID, "tactical")
	arena.StepMatch(cross(cur), id, 4)
	m := arena.GetMatch(id)
	uassert.Equal(t, 4, m.Plies)
	uassert.Equal(t, "", m.IllegalMove)
	uassert.Equal(t, "claims star point", arena.GetReason(id, 1))

	page := Render("")
	uassert.True(t, strings.Contains(page, BotID))
}

// TestAnotherRealmCannotChangeAMatch calls the mutating methods of p/goban on
// what the arena hands out. With the first arena, which returned its live
// *goban.Board, the Pass below was written into the match.
func TestAnotherRealmCannotChangeAMatch(cur realm, t *testing.T) {
	id := arena.StartMatch(cross(cur), "tactical", "hunter")
	arena.StepMatch(cross(cur), id, 2)

	b := arena.GetBoard(id)
	urequire.NoError(t, b.Pass())
	uassert.Equal(t, 3, b.MoveCount())

	uassert.Equal(t, 2, arena.GetMatch(id).Plies)
	uassert.Equal(t, 2, arena.GetBoard(id).MoveCount())
	uassert.True(t, strings.HasPrefix(arena.GetMatchSGF(id), "(;"))
}
