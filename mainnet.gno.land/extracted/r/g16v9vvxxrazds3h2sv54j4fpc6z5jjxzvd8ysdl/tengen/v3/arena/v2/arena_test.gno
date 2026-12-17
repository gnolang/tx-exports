package arena

import (
	"strings"
	"testing"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

type fixedBot struct {
	pt goban.Point
}

func (f fixedBot) Move(b *goban.Board, color goban.Stone) goban.Point {
	return f.pt
}

// mutatingBot tries to tamper with the board passed to Move; the arena must
// isolate match state by passing a clone.
type mutatingBot struct{}

func (mutatingBot) Move(b *goban.Board, color goban.Stone) goban.Point {
	b.Grid[0] = goban.Black
	b.BlackCaptures = 99
	for y := 0; y < b.Size; y++ {
		for x := 0; x < b.Size; x++ {
			if b.At(x, y) == goban.Empty && b.IsLegal(x, y) {
				return goban.Point{X: x, Y: y}
			}
		}
	}
	return goban.NoPoint
}

func TestBuiltInBotsAndValidation(cur realm, t *testing.T) {
	resetState()
	ids := ListBots()
	uassert.Equal(t, 3, len(ids))
	uassert.True(t, GetBot("tactical").BuiltIn)
	uassert.True(t, GetBot("hunter").BuiltIn)
	uassert.True(t, GetBot("center").BuiltIn)

	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsWithMessage(t, cur, "arena: bot id already registered: tactical", func() {
		RegisterBot(cross(cur), "tactical", "Dup", "dup", fixedBot{goban.NoPoint})
	})
	uassert.AbortsWithMessage(t, cur, "arena: bot id may contain only lowercase letters, digits and '-'", func() {
		RegisterBot(cross(cur), "Bad_ID", "Bad", "bad", fixedBot{goban.NoPoint})
	})
	uassert.AbortsWithMessage(t, cur, "arena: bot implementation cannot be nil", func() {
		RegisterBot(cross(cur), "nil-bot", "Nil", "nil", nil)
	})
	uassert.AbortsWithMessage(t, cur, "arena: black and white bots must be distinct", func() {
		StartMatch(cross(cur), "tactical", "tactical")
	})
}

func TestRegisterExternalRealmBot(cur realm, t *testing.T) {
	resetState()
	extPath := "gno.land/r/demo/custombot"
	testing.SetRealm(testing.NewCodeRealm(extPath))

	RegisterBot(cross(cur), "demo-passer", "Demo Passer", "External realm bot", fixedBot{goban.NoPoint})
	entry := GetBot("demo-passer")
	uassert.False(t, entry.BuiltIn)
	uassert.Equal(t, extPath, entry.Origin)
	uassert.Equal(t, "Demo Passer", entry.Name)

	page := Render("bot/demo-passer")
	uassert.True(t, strings.Contains(page, extPath))
}

func TestAlternatingMovesAndBoardIsolation(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	RegisterBot(cross(cur), "tamper", "Tamper Bot", "Tries to mutate board", mutatingBot{})
	id := StartMatch(cross(cur), "center", "tamper")

	// Ply 1: Center opens at Tengen (E5).
	StepMatch(cross(cur), id, 1)
	m := mustMatch(id)
	uassert.Equal(t, 1, m.Board.MoveCount())
	uassert.True(t, m.Board.Moves[0].Color == goban.Black)
	uassert.Equal(t, "E5", goban.FormatCoord(m.Board.Moves[0].Point, BoardSize))
	uassert.True(t, m.Board.Turn == goban.White)

	// Ply 2: tamper bot plays as White; its mutation of the cloned board must not leak.
	StepMatch(cross(cur), id, 1)
	uassert.Equal(t, 2, m.Board.MoveCount())
	uassert.True(t, m.Board.Moves[1].Color == goban.White)
	uassert.Equal(t, 0, m.Board.BlackCaptures)
	uassert.True(t, m.Board.Turn == goban.Black)

	// Ply 3: Black again.
	StepMatch(cross(cur), id, 1)
	uassert.Equal(t, 3, m.Board.MoveCount())
	uassert.True(t, m.Board.Moves[2].Color == goban.Black)
}

func TestIllegalMoveRejectedAndForfeited(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	// Case 1: occupied point (E5 is already taken by Center on ply 1).
	RegisterBot(cross(cur), "always-e5", "Always E5", "Plays E5 even if occupied", fixedBot{goban.Point{X: 4, Y: 4}})
	id1 := StartMatch(cross(cur), "center", "always-e5")
	StepMatch(cross(cur), id1, 1) // Black plays E5
	res := StepMatch(cross(cur), id1, 1)
	m1 := mustMatch(id1)
	uassert.True(t, m1.Over)
	uassert.Equal(t, "B+F", res)
	uassert.Equal(t, "B+F", m1.Result)
	uassert.Equal(t, "center", m1.WinnerID)
	uassert.Equal(t, 1, m1.Board.MoveCount()) // illegal move was not recorded
	uassert.True(t, strings.Contains(m1.IllegalMove, "occupied"))
	uassert.Equal(t, 1, GetBot("always-e5").Forfeits)
	uassert.Equal(t, 1, GetBot("always-e5").Losses)
	uassert.Equal(t, 1, GetBot("center").Wins)

	// Case 2: out-of-bounds point (other than goban.NoPoint).
	RegisterBot(cross(cur), "oob-bot", "OOB Bot", "Returns (99,99)", fixedBot{goban.Point{X: 99, Y: 99}})
	id2 := StartMatch(cross(cur), "oob-bot", "hunter")
	res2 := StepMatch(cross(cur), id2, 1)
	m2 := mustMatch(id2)
	uassert.True(t, m2.Over)
	uassert.Equal(t, "W+F", res2)
	uassert.Equal(t, "hunter", m2.WinnerID)
	uassert.Equal(t, 0, m2.Board.MoveCount())
	uassert.True(t, strings.Contains(m2.IllegalMove, "out of bounds"))

	// Stepping a finished match must abort.
	uassert.AbortsWithMessage(t, cur, "arena: match is already over", func() {
		StepMatch(cross(cur), id2, 1)
	})
}

func TestFullMatchEndsScoredAndUpdatesStandings(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	id := StartMatch(cross(cur), "tactical", "hunter")
	m := mustMatch(id)
	for calls := 0; calls < 60 && !m.Over; calls++ {
		StepMatch(cross(cur), id, 4)
	}
	urequire.True(t, m.Over, "match should finish")
	uassert.Equal(t, "", m.IllegalMove)
	uassert.True(t, strings.HasPrefix(m.Result, "B+") || strings.HasPrefix(m.Result, "W+") || m.Result == "Jigo", "result="+m.Result)

	bBot := GetBot("tactical")
	wBot := GetBot("hunter")
	uassert.Equal(t, 1, bBot.Wins+wBot.Wins+bBot.Draws)
	uassert.Equal(t, m.Board.MoveCount(), bBot.Plies+wBot.Plies)

	home := Render("")
	uassert.True(t, strings.Contains(home, "Tengen Bot Arena"), "home title")
	uassert.True(t, strings.Contains(home, "Match 1"), "home match label")
	uassert.True(t, strings.Contains(home, ":match/1"), "home match link")
	matchPage := Render("match/1")
	uassert.True(t, strings.Contains(matchPage, "Result: "+m.Result), "match page result")
}

func TestGasStepSinglePly(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	id := StartMatch(cross(cur), "tactical", "hunter")
	StepMatch(cross(cur), id, 1)
}

func TestGasStepFourPlies(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	id := StartMatch(cross(cur), "tactical", "hunter")
	StepMatch(cross(cur), id, 4)
}

func TestGasStepTenPlies(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	id := StartMatch(cross(cur), "tactical", "hunter")
	StepMatch(cross(cur), id, MaxStepsPerCall)
}

type panickingBot struct{}

func (panickingBot) Move(b *goban.Board, color goban.Stone) goban.Point {
	panic("external bot exploded")
}

type dirtyReasonBot struct{}

func (dirtyReasonBot) Move(b *goban.Board, color goban.Stone) goban.Point {
	return goban.NoPoint
}

func (dirtyReasonBot) MoveWithReason(b *goban.Board, color goban.Stone) (goban.Point, string) {
	return goban.NoPoint, "bad | `code`\n# injected heading\r" + strings.Repeat("x", 150)
}

func TestPanickingBotAbortsWithoutMutatingState(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	RegisterBot(cross(cur), "boom-bot", "Boom Bot", "Panics on move", panickingBot{})
	id := StartMatch(cross(cur), "boom-bot", "hunter")
	uassert.AbortsWithMessage(t, cur, "external bot exploded", func() {
		StepMatch(cross(cur), id, 1)
	})

	m := mustMatch(id)
	uassert.False(t, m.Over)
	uassert.Equal(t, 0, m.Board.MoveCount())
}

func TestReasonSanitizedAndCapped(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	RegisterBot(cross(cur), "dirty-bot", "Dirty Bot", "Returns markdown injection in reason", dirtyReasonBot{})
	id := StartMatch(cross(cur), "dirty-bot", "hunter")
	StepMatch(cross(cur), id, 1)

	m := mustMatch(id)
	urequire.Equal(t, 1, len(m.Reasons))
	r := m.Reasons[0]
	uassert.True(t, len(r) <= 120, "reason len must be <= 120")
	uassert.False(t, strings.Contains(r, "\n"), "no newline")
	uassert.False(t, strings.Contains(r, "\r"), "no cr")
	uassert.False(t, strings.Contains(r, "|"), "no pipe")
	uassert.False(t, strings.Contains(r, "`"), "no backtick")

	page := Render("match/" + "1")
	uassert.False(t, strings.Contains(page, "\n# injected heading"))
}

func TestStalledMatchClosesWithoutResult(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	RegisterBot(cross(cur), "boom-bot", "Boom Bot", "Panics on move", panickingBot{})
	id := StartMatch(cross(cur), "hunter", "boom-bot")
	StepMatch(cross(cur), id, 1) // Black plays; White can never answer
	uassert.AbortsWithMessage(t, cur, "external bot exploded", func() {
		StepMatch(cross(cur), id, 1)
	})
	uassert.AbortsWithMessage(t, cur, "arena: match is not stalled; blocks left: 2000", func() {
		CloseStalled(cross(cur), id)
	})

	testing.SkipHeights(StallBlocks)
	uassert.True(t, strings.Contains(Render("match/1"), "close it with no result"))
	CloseStalled(cross(cur), id)
	m := GetMatch(id)
	uassert.True(t, m.Over)
	uassert.Equal(t, "Void", m.Result)
	uassert.Equal(t, "", m.WinnerID)
	uassert.Equal(t, 0, GetBot("hunter").Wins)
	uassert.Equal(t, 0, GetBot("boom-bot").Losses)
	uassert.AbortsWithMessage(t, cur, "arena: match is already over", func() {
		CloseStalled(cross(cur), id)
	})
}

type linkBot struct{}

func (linkBot) Move(b *goban.Board, color goban.Stone) goban.Point { return goban.NoPoint }

func (linkBot) MoveWithReason(b *goban.Board, color goban.Stone) (goban.Point, string) {
	return goban.NoPoint, "[free GNOT](https://example.com) <b>x</b> " + strings.Repeat("\u00e9", 150)
}

func TestBotTextIsShownAsText(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	RegisterBot(cross(cur), "link-bot", "Link Bot", "see [my site](https://example.com)", linkBot{})
	id := StartMatch(cross(cur), "link-bot", "hunter")
	StepMatch(cross(cur), id, 1)

	for _, page := range []string{Render("match/1"), Render("bot/link-bot"), Render("")} {
		uassert.False(t, strings.Contains(page, "](https://example.com)"), "link must be escaped")
		uassert.False(t, strings.Contains(page, "<b>"), "html must be escaped")
	}
	r := GetReason(id, 1)
	uassert.Equal(t, MaxReasonLen, len([]rune(r)))
	uassert.False(t, strings.Contains(r, "\uFFFD"), "cut between characters")
	uassert.Equal(t, "", GetReason(id, 2))
}
