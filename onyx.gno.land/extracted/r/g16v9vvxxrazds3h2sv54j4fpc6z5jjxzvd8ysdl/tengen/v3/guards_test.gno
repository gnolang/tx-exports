package tengen

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/nt/uassert/v0"
)

// startGame creates a block-clock 9x9 game where alice is Black and bob is White.
func startGame(cur realm, komi int, timeoutBlocks int64) uint64 {
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, komi, "black", bob.String(), timeoutBlocks)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)
	return gid
}

func TestUnknownGameIDsAbortEverywhere(cur realm, t *testing.T) {
	resetRealm()
	alice, _, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, id := range []uint64{0, 1, 999} {
		uassert.AbortsWithMessage(t, cur, "tengen: game not found", func() { PlayMove(cross(cur), id, "E5") })
		uassert.AbortsWithMessage(t, cur, "tengen: game not found", func() { AcceptChallenge(cross(cur), id) })
		uassert.AbortsWithMessage(t, cur, "tengen: game not found", func() { ClaimTimeout(cross(cur), id) })
		uassert.PanicsWithMessage(t, cur, "tengen: game not found", func() { GetGame(id) })
	}
	out := Render("game/42")
	uassert.True(t, strings.Contains(out, "Game #42 does not exist."), out)
}

func TestKomiBoundsAreEnforced(cur realm, t *testing.T) {
	resetRealm()
	alice, _, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "tengen: komiTenths must be between -500 and 500", func() {
		CreateChallenge(cross(cur), 9, 501, "black", "", 10)
	})
	uassert.AbortsWithMessage(t, cur, "tengen: komiTenths must be between -500 and 500", func() {
		CreateCorrespondenceChallenge(cross(cur), 19, -501, "auto", "", 3)
	})
	gid := CreateChallenge(cross(cur), 9, -500, "black", "", 10)
	uassert.Equal(t, -500, GetGame(gid).KomiTenths)
}

func TestScoringActionsOutsideScoringAbort(cur realm, t *testing.T) {
	resetRealm()
	alice, _, _ := testAddrs()
	gid := startGame(cur, 75, 20)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "tengen: game is not in scoring phase", func() { MarkDeadGroup(cross(cur), gid, "E5") })
	uassert.AbortsWithMessage(t, cur, "tengen: game is not in scoring phase", func() { ConfirmDeadStones(cross(cur), gid, GetGame(gid).DeadRevision) })
	uassert.AbortsWithMessage(t, cur, "tengen: game is not in scoring phase", func() { DisputeDeadStones(cross(cur), gid) })
}

func TestOnlyPlayersCanTouchScoring(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, charlie := testAddrs()
	gid := startGame(cur, 75, 20)
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "E5")
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), gid)
	uassert.Equal(t, "Scoring", GetGame(gid).Status)

	testing.SetRealm(testing.NewUserRealm(charlie))
	uassert.AbortsWithMessage(t, cur, "tengen: only players can mark dead stones", func() { MarkDeadGroup(cross(cur), gid, "E5") })
	uassert.AbortsWithMessage(t, cur, "tengen: caller is not a player in this game", func() { ConfirmDeadStones(cross(cur), gid, GetGame(gid).DeadRevision) })
	uassert.AbortsWithMessage(t, cur, "tengen: only players can dispute dead stones", func() { DisputeDeadStones(cross(cur), gid) })
	uassert.AbortsWithMessage(t, cur, "tengen: game is not active", func() { PlayMove(cross(cur), gid, "A1") })
}

func TestTimeoutNeedsAStartedGame(cur realm, t *testing.T) {
	resetRealm()
	alice, _, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 75, "black", "", 1)
	testing.SkipHeights(5)
	uassert.AbortsWithMessage(t, cur, "tengen: game is not active or scoring", func() { ClaimTimeout(cross(cur), gid) })
	CancelChallenge(cross(cur), gid)
	uassert.AbortsWithMessage(t, cur, "tengen: game is not active or scoring", func() { ClaimTimeout(cross(cur), gid) })
}

func TestAcceptedChallengeCannotBeCancelled(cur realm, t *testing.T) {
	resetRealm()
	alice, _, _ := testAddrs()
	gid := startGame(cur, 75, 20)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "tengen: only open challenges can be cancelled", func() { CancelChallenge(cross(cur), gid) })
	uassert.Equal(t, "Active", GetGame(gid).Status)
}

func TestFinishedGameSGFDecodesToTheSamePosition(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	gid := startGame(cur, 75, 20)
	moves := []string{"E5", "D5", "D4", "C4", "E4", "D6", "E6", "C5"}
	for i, mv := range moves {
		if i%2 == 0 {
			testing.SetRealm(testing.NewUserRealm(alice))
		} else {
			testing.SetRealm(testing.NewUserRealm(bob))
		}
		PlayMove(cross(cur), gid, mv)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Resign(cross(cur), gid)

	sgf := GetGameSGF(gid)
	uassert.True(t, strings.Contains(sgf, "RE[W+R]"), sgf)
	uassert.True(t, strings.Contains(sgf, "PB["+alice.String()+"]"))
	uassert.True(t, strings.Contains(sgf, "KM[7.5]"))
	b, meta, err := goban.DecodeSGF(sgf)
	uassert.NoError(t, err)
	uassert.Equal(t, len(moves), b.MoveCount())
	uassert.Equal(t, "W+R", meta.Result)
	uassert.Equal(t, mustGetGame(gid).Board.Hash, b.Hash)
}

func TestScoredGameSVGShowsTerritory(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	gid := startGame(cur, 75, 20)
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "E5")
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(alice))
	ConfirmDeadStones(cross(cur), gid, GetGame(gid).DeadRevision)
	testing.SetRealm(testing.NewUserRealm(bob))
	ConfirmDeadStones(cross(cur), gid, GetGame(gid).DeadRevision)

	gv := GetGame(gid)
	uassert.Equal(t, "B+73.5", gv.Result)
	svg := GetGameSVG(gid)
	uassert.True(t, strings.HasPrefix(svg, "<svg"), "svg document")
	uassert.True(t, strings.Contains(svg, "</svg>"))
	uassert.True(t, len(mustGetGame(gid).Score.TerritoryMap) == 81)
}

func TestPlayerHistoryAndRecordAcrossGames(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	g1 := startGame(cur, 75, 20)
	testing.SetRealm(testing.NewUserRealm(bob))
	Resign(cross(cur), g1) // alice wins
	g2 := startGame(cur, 75, 20)
	testing.SetRealm(testing.NewUserRealm(alice))
	Resign(cross(cur), g2) // bob wins

	pa := GetPlayer(alice)
	pb := GetPlayer(bob)
	uassert.Equal(t, 2, pa.GamesPlayed)
	uassert.Equal(t, 2, pb.GamesPlayed)
	uassert.Equal(t, 1, pa.Wins)
	uassert.Equal(t, 1, pa.Losses)
	uassert.Equal(t, 1, pb.Wins)
	uassert.Equal(t, 1, pb.Losses)
	// 1500/1500 -> 1516/1484, then the 1484 player beats the 1516 player: +17/-17.
	uassert.Equal(t, 1499, pa.Rating)
	uassert.Equal(t, 1501, pb.Rating)

	page := Render("player/" + alice.String())
	uassert.True(t, strings.Contains(page, "1499"), page)
}

func TestUnknownPlayerStartsAtDefaultRating(t *testing.T) {
	resetRealm()
	_, _, charlie := testAddrs()
	p := GetPlayer(charlie)
	uassert.Equal(t, DefaultRating, p.Rating)
	uassert.Equal(t, 0, p.GamesPlayed)
}

func TestEloIsSymmetricAndBounded(t *testing.T) {
	for _, pair := range [][2]int{{1500, 1500}, {1200, 1800}, {1800, 1200}, {2400, 900}} {
		b1, w1 := computeEloDelta(pair[0], pair[1], 1.0)
		w2, b2 := computeEloDelta(pair[1], pair[0], 0.0)
		uassert.Equal(t, b1, b2, "same result from either seat")
		uassert.Equal(t, w1, w2, "same result from either seat")
		// A heavy favourite can gain 0 after rounding; nobody gains more than K.
		uassert.True(t, b1-pair[0] >= 0 && b1-pair[0] <= KFactor)
		uassert.True(t, pair[1]-w1 >= 0 && pair[1]-w1 <= KFactor)
		uassert.Equal(t, b1-pair[0], pair[1]-w1, "zero-sum at equal K")
	}
	nb, nw := computeEloDelta(MinRating, MinRating, 0.0)
	uassert.True(t, nb >= MinRating && nw >= MinRating)
}

func TestRenderEscapesUnknownPaths(t *testing.T) {
	resetRealm()
	out := Render("nope/[x](javascript:alert(1))")
	uassert.True(t, strings.Contains(out, "Unknown path"), out)
	uassert.False(t, strings.Contains(out, "](javascript:"), out)
}

func TestScoringPageExplainsTheClockAndOffersTimeoutWhenDue(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	gid := startGame(cur, 75, 5)
	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), gid)

	page := Render("game/" + strconv.FormatUint(gid, 10))
	uassert.True(t, strings.Contains(page, "marking stones does not reset it"), page)
	uassert.False(t, strings.Contains(page, "Claim Timeout"), "not due yet")

	testing.SkipHeights(6)
	page = Render("game/" + strconv.FormatUint(gid, 10))
	uassert.True(t, strings.Contains(page, "Claim Timeout"), "due after the scoring clock ran out")
}
