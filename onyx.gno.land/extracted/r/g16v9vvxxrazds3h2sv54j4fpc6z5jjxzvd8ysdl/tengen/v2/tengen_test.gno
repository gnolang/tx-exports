package tengen

import (
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func testAddrs() (address, address, address) {
	return testutils.TestAddress("alice"), testutils.TestAddress("bob"), testutils.TestAddress("charlie")
}

func resetRealm() {
	nextGameID = 0
	games = avl.NewTree()
	players = avl.NewTree()
}

func TestCreateAndCancelOpenChallenge(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))

	gid := CreateChallenge(cross(cur), 9, 75, "black", "", 100)
	uassert.Equal(t, uint64(1), gid)
	uassert.Equal(t, uint64(1), GameCount())

	gv := GetGame(gid)
	uassert.Equal(t, "Open", gv.Status)
	uassert.Equal(t, 9, gv.Size)
	uassert.Equal(t, 75, gv.KomiTenths)
	uassert.Equal(t, alice.String(), gv.Creator.String())

	// Non-creator cannot cancel.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "tengen: only the creator can cancel a challenge", func() {
		CancelChallenge(cross(cur), gid)
	})

	// Creator can cancel.
	testing.SetRealm(testing.NewUserRealm(alice))
	CancelChallenge(cross(cur), gid)
	uassert.Equal(t, "Finished", GetGame(gid).Status)
	uassert.Equal(t, "Cancelled", GetGame(gid).Result)

	// Cannot cancel twice or accept cancelled challenge.
	uassert.AbortsWithMessage(t, cur, "tengen: only open challenges can be cancelled", func() {
		CancelChallenge(cross(cur), gid)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "tengen: challenge is not open", func() {
		AcceptChallenge(cross(cur), gid)
	})
}

func TestDirectChallengeAndValidation(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, charlie := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsWithMessage(t, cur, "tengen: board size must be 9, 13, or 19", func() {
		CreateChallenge(cross(cur), 11, 75, "black", "", 100)
	})
	uassert.AbortsWithMessage(t, cur, "tengen: cannot challenge yourself", func() {
		CreateChallenge(cross(cur), 9, 75, "black", alice.String(), 100)
	})
	uassert.AbortsWithMessage(t, cur, "tengen: invalid opponent address", func() {
		CreateChallenge(cross(cur), 9, 75, "black", "not-an-address", 100)
	})
	uassert.AbortsWithMessage(t, cur, "tengen: colorPref must be black, white, or auto", func() {
		CreateChallenge(cross(cur), 9, 75, "green", "", 100)
	})

	gid := CreateChallenge(cross(cur), 13, 65, "white", bob.String(), 0)
	uassert.Equal(t, DefaultTimeoutBlocks, GetGame(gid).TimeoutBlocks)

	// Creator cannot accept own challenge.
	uassert.AbortsWithMessage(t, cur, "tengen: cannot accept your own challenge", func() {
		AcceptChallenge(cross(cur), gid)
	})

	// Charlie cannot accept a direct challenge to Bob.
	testing.SetRealm(testing.NewUserRealm(charlie))
	uassert.AbortsWithMessage(t, cur, "tengen: direct challenge is reserved for another address", func() {
		AcceptChallenge(cross(cur), gid)
	})

	// Bob accepts; Alice chose white, so Bob is Black.
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)
	gv := GetGame(gid)
	uassert.Equal(t, "Active", gv.Status)
	uassert.Equal(t, bob.String(), gv.Black.String())
	uassert.Equal(t, alice.String(), gv.White.String())
}

func TestFull9x9GameWithCapturesDeadStonesAndElo(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 0, "black", "", 50)

	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)

	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "B1")
	testing.SetRealm(testing.NewUserRealm(bob))
	PlayMove(cross(cur), gid, "A1")
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "A2")

	gv := GetGame(gid)
	uassert.Equal(t, 1, gv.BlackCaptures)
	uassert.Equal(t, 3, gv.MoveCount)

	// Wrong player cannot move.
	uassert.AbortsWithMessage(t, cur, "tengen: not your turn", func() {
		PlayMove(cross(cur), gid, "E5")
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	PlayMove(cross(cur), gid, "J9")
	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), gid)

	gv = GetGame(gid)
	uassert.Equal(t, "Scoring", gv.Status)

	// Black marks J9 dead -> Black confirms -> White toggles J9 (resets Black's confirmation!).
	testing.SetRealm(testing.NewUserRealm(alice))
	MarkDeadGroup(cross(cur), gid, "J9")
	ConfirmDeadStones(cross(cur), gid, GetGame(gid).DeadRevision)
	uassert.True(t, GetGame(gid).DeadAgreedBlack)
	uassert.False(t, GetGame(gid).DeadAgreedWhite)

	testing.SetRealm(testing.NewUserRealm(bob))
	MarkDeadGroup(cross(cur), gid, "J9")
	uassert.False(t, GetGame(gid).DeadAgreedBlack)

	// Mark J9 dead again, both confirm.
	testing.SetRealm(testing.NewUserRealm(alice))
	MarkDeadGroup(cross(cur), gid, "J9")
	ConfirmDeadStones(cross(cur), gid, GetGame(gid).DeadRevision)
	testing.SetRealm(testing.NewUserRealm(bob))
	ConfirmDeadStones(cross(cur), gid, GetGame(gid).DeadRevision)

	gv = GetGame(gid)
	uassert.Equal(t, "Finished", gv.Status)
	uassert.Equal(t, alice.String(), gv.Winner.String())
	uassert.Equal(t, "B+81", gv.Result)

	// Verify Elo updated (1500 vs 1500, K=32 -> 1516 vs 1484).
	pa := GetPlayer(alice)
	pb := GetPlayer(bob)
	uassert.Equal(t, 1516, pa.Rating)
	uassert.Equal(t, 1, pa.Wins)
	uassert.Equal(t, 1484, pb.Rating)
	uassert.Equal(t, 1, pb.Losses)

	// Finished game is immutable.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "tengen: game is not active", func() {
		PlayMove(cross(cur), gid, "E5")
	})
	uassert.AbortsWithMessage(t, cur, "tengen: game is not in progress", func() {
		Resign(cross(cur), gid)
	})
}

func TestDeadStoneDisputeResumesPlay(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 75, "black", "", 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)

	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "E5")
	testing.SetRealm(testing.NewUserRealm(bob))
	PlayMove(cross(cur), gid, "C3")

	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), gid)
	uassert.Equal(t, "Scoring", GetGame(gid).Status)

	DisputeDeadStones(cross(cur), gid)
	gv := GetGame(gid)
	uassert.Equal(t, "Active", gv.Status)
	uassert.Equal(t, "Black", gv.Turn)

	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "G7")
	uassert.Equal(t, 5, GetGame(gid).MoveCount)
}

func TestResignBothSidesAndUnauthorized(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, charlie := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid1 := CreateChallenge(cross(cur), 9, 75, "black", "", 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid1)

	testing.SetRealm(testing.NewUserRealm(charlie))
	uassert.AbortsWithMessage(t, cur, "tengen: caller is not a player in this game", func() {
		Resign(cross(cur), gid1)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	Resign(cross(cur), gid1)
	gv1 := GetGame(gid1)
	uassert.Equal(t, "Finished", gv1.Status)
	uassert.Equal(t, "W+R", gv1.Result)
	uassert.Equal(t, bob.String(), gv1.Winner.String())

	testing.SetRealm(testing.NewUserRealm(alice))
	gid2 := CreateChallenge(cross(cur), 9, 75, "black", "", 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid2)
	Resign(cross(cur), gid2)
	gv2 := GetGame(gid2)
	uassert.Equal(t, "B+R", gv2.Result)
	uassert.Equal(t, alice.String(), gv2.Winner.String())
}

func TestTimeoutClaimActiveAndScoring(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 75, "black", "", 20)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)

	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "E5")

	testing.SkipHeights(10)
	uassert.AbortsWithMessage(t, cur, "tengen: timeout has not expired yet", func() {
		ClaimTimeout(cross(cur), gid)
	})

	testing.SkipHeights(11)
	ClaimTimeout(cross(cur), gid)
	gv := GetGame(gid)
	uassert.Equal(t, "Finished", gv.Status)
	uassert.Equal(t, "B+Time", gv.Result)
	uassert.Equal(t, alice.String(), gv.Winner.String())

	testing.SetRealm(testing.NewUserRealm(alice))
	gid2 := CreateChallenge(cross(cur), 9, 75, "black", "", 10)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid2)
	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), gid2)
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), gid2)
	testing.SetRealm(testing.NewUserRealm(alice))
	ConfirmDeadStones(cross(cur), gid2, GetGame(gid2).DeadRevision)

	testing.SkipHeights(11)
	ClaimTimeout(cross(cur), gid2)
	gv2 := GetGame(gid2)
	uassert.Equal(t, "B+Time", gv2.Result)
}

func TestEloDrawAndFloor(t *testing.T) {
	nb, nw := computeEloDelta(1500, 1500, 0.5)
	uassert.Equal(t, 1500, nb)
	uassert.Equal(t, 1500, nw)

	nb2, nw2 := computeEloDelta(1200, 1800, 1.0)
	uassert.True(t, nb2-1200 >= 28)
	uassert.True(t, 1800-nw2 >= 28)

	nb3, _ := computeEloDelta(105, 1800, 0.0)
	uassert.True(t, nb3 >= MinRating)
}

func TestAutoColorAssignmentAndDrawInRealm(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 0, "auto", "", 50)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)

	gv := GetGame(gid)
	uassert.True(t, gv.Black != "" && gv.White != "" && gv.Black != gv.White)

	testing.SetRealm(testing.NewUserRealm(gv.Black))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(gv.White))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(gv.Black))
	ConfirmDeadStones(cross(cur), gid, GetGame(gid).DeadRevision)
	testing.SetRealm(testing.NewUserRealm(gv.White))
	ConfirmDeadStones(cross(cur), gid, GetGame(gid).DeadRevision)

	gv = GetGame(gid)
	uassert.Equal(t, "Jigo", gv.Result)
	uassert.Equal(t, "", gv.Winner.String())
	uassert.Equal(t, 1, GetPlayer(alice).Draws)
	uassert.Equal(t, 1, GetPlayer(bob).Draws)
}

func TestRenderSnapshotsAllRoutes(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid1 := CreateChallenge(cross(cur), 9, 75, "black", "", 100)
	gid2 := CreateChallenge(cross(cur), 9, 75, "black", "", 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid2)
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid2, "E5")

	home := Render("")
	uassert.True(t, strings.Contains(home, "Tengen — Permanent Correspondence Go"))
	uassert.True(t, strings.Contains(home, `exec="CreateChallenge"`))
	uassert.True(t, strings.Contains(home, `exec="CreateCorrespondenceChallenge"`))
	uassert.True(t, strings.Contains(home, "#"+strconv.FormatUint(gid1, 10)))
	uassert.True(t, strings.Contains(home, "#"+strconv.FormatUint(gid2, 10)))

	gamePage := Render("game/" + strconv.FormatUint(gid2, 10))
	uassert.True(t, strings.Contains(gamePage, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(gamePage, "One-Click Move Grid (9x9)"))
	uassert.True(t, strings.Contains(gamePage, "Pass Turn"))
	uassert.True(t, strings.Contains(gamePage, "1. B E5"))

	sgfPage := Render("sgf/" + strconv.FormatUint(gid2, 10))
	uassert.True(t, strings.Contains(sgfPage, "(;FF[4]GM[1]"))
	uassert.True(t, strings.Contains(sgfPage, ";B[ee]"))

	svgRaw := GetGameSVG(gid2)
	uassert.True(t, strings.HasPrefix(svgRaw, `<svg xmlns="http://www.w3.org/2000/svg"`))

	svgPage := Render("svg/" + strconv.FormatUint(gid2, 10))
	uassert.True(t, strings.Contains(svgPage, "Tengen Position Card — Game #"))
	uassert.True(t, strings.Contains(svgPage, "Share This Position"))

	challHome := Render("challenge")
	uassert.True(t, strings.Contains(challHome, "Challenge Me on Tengen"))
	challPage := Render("challenge/" + alice.String())
	uassert.True(t, strings.Contains(challPage, alice.String()))
	uassert.True(t, strings.Contains(challPage, "CreateCorrespondenceChallenge"))

	sgfRaw := GetGameSGF(gid2)
	uassert.True(t, strings.Contains(sgfRaw, ";B[ee]"))

	pPage := Render("player/" + alice.String())
	uassert.True(t, strings.Contains(pPage, alice.String()))
	uassert.True(t, strings.Contains(pPage, "1500"))

	ladderPage := Render("ladder")
	uassert.True(t, strings.Contains(ladderPage, "Tengen Elo Ladder"))

	nf := Render("unknown/**bad**")
	uassert.True(t, strings.Contains(nf, "Not Found"))
	uassert.False(t, strings.Contains(nf, "**bad**"))
}

func Test19x19MatchAndScoringRender(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 19, 75, "black", "", 200)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)

	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "Q16")
	testing.SetRealm(testing.NewUserRealm(bob))
	PlayMove(cross(cur), gid, "D4")
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "Q4")

	// 19x19 game page should NOT embed the 9x9 link grid, should embed PlayMove form.
	g19 := Render("game/" + strconv.FormatUint(gid, 10))
	uassert.True(t, strings.Contains(g19, "19x19"))
	uassert.True(t, strings.Contains(g19, `exec="PlayMove"`))
	uassert.False(t, strings.Contains(g19, "One-Click Move Grid (9x9)"))

	// Pass twice into Scoring and check scoring UI.
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), gid)
	s19 := Render("game/" + strconv.FormatUint(gid, 10))
	uassert.True(t, strings.Contains(s19, "Dead-Stone Agreement"))
	uassert.True(t, strings.Contains(s19, "Projected Chinese Score"))
	uassert.True(t, strings.Contains(s19, "Confirm Dead Stones"))
	uassert.True(t, strings.Contains(s19, "Dispute"))
}

func TestRealmRejectsSuicideKoAndInvalidDeadMark(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 75, "black", "", 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)

	// Surround A1 with Black B1, A2; White plays A1 -> suicide aborted!
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "B1")
	testing.SetRealm(testing.NewUserRealm(bob))
	PlayMove(cross(cur), gid, "E5")
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "A2")
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "goban: suicidal move is illegal", func() {
		PlayMove(cross(cur), gid, "A1")
	})

	// Enter scoring and try marking an empty point dead -> aborts.
	PlayMove(cross(cur), gid, "D4")
	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), gid)
	uassert.AbortsWithMessage(t, cur, "tengen: intersection is empty", func() {
		MarkDeadGroup(cross(cur), gid, "A1")
	})
}

func TestLadderOrderingMultiplePlayers(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, charlie := testAddrs()

	// Alice beats Bob, Charlie beats Bob -> Alice & Charlie above Bob.
	testing.SetRealm(testing.NewUserRealm(alice))
	g1 := CreateChallenge(cross(cur), 9, 75, "black", "", 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), g1)
	Resign(cross(cur), g1)

	testing.SetRealm(testing.NewUserRealm(charlie))
	g2 := CreateChallenge(cross(cur), 9, 75, "black", "", 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), g2)
	Resign(cross(cur), g2)

	ladder := Render("ladder")
	posAlice := strings.Index(ladder, alice.String())
	posCharlie := strings.Index(ladder, charlie.String())
	posBob := strings.Index(ladder, bob.String())
	uassert.True(t, posAlice > 0 && posCharlie > 0 && posBob > 0)
	uassert.True(t, posAlice < posBob && posCharlie < posBob)
}

func TestCorrespondenceChallengeClockAndShareableRoutes(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsWithMessage(t, cur, "tengen: daysPerMove must be between 1 and 30", func() {
		CreateCorrespondenceChallenge(cross(cur), 9, 75, "black", "", 31)
	})

	gid := CreateCorrespondenceChallenge(cross(cur), 9, 75, "black", "", 3)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)

	gv := GetGame(gid)
	uassert.Equal(t, TimeModeDays, gv.TimeMode)
	uassert.Equal(t, int64(3*SecondsPerDay), gv.TimeoutSeconds)

	gamePage := Render("game/" + strconv.FormatUint(gid, 10))
	uassert.True(t, strings.Contains(gamePage, "3d/move"))
	uassert.True(t, strings.Contains(gamePage, "left"))

	// Even advancing many blocks must NOT trigger day-based correspondence timeout before 3 days pass.
	testing.SkipHeights(5000)
	uassert.AbortsWithMessage(t, cur, "tengen: correspondence timeout has not expired yet", func() {
		ClaimTimeout(cross(cur), gid)
	})

	// Advance wall-clock time past 3 days -> timeout succeeds with W+Time (Black to play).
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(73 * time.Hour)
	testing.SetContext(ctx)
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimTimeout(cross(cur), gid)

	gv = GetGame(gid)
	uassert.Equal(t, "Finished", gv.Status)
	uassert.Equal(t, "W+Time", gv.Result)
	uassert.Equal(t, bob.String(), gv.Winner.String())
}

func TestScoringToggleCannotPostponeTimeout(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, charlie := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 75, "black", "", 10)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "E5")
	testing.SetRealm(testing.NewUserRealm(bob))
	PlayMove(cross(cur), gid, "C3")
	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), gid)
	uassert.Equal(t, "Scoring", GetGame(gid).Status)
	start := GetGame(gid).LastMoveBlock

	// Alice confirms; Bob keeps toggling a group to wipe her confirmation.
	testing.SetRealm(testing.NewUserRealm(alice))
	ConfirmDeadStones(cross(cur), gid, GetGame(gid).DeadRevision)
	for i := 0; i < 3; i++ {
		testing.SkipHeights(4)
		testing.SetRealm(testing.NewUserRealm(bob))
		MarkDeadGroup(cross(cur), gid, "E5")
	}
	// Toggling neither moved the clock nor kept Alice's confirmation.
	uassert.Equal(t, start, GetGame(gid).LastMoveBlock)
	uassert.False(t, GetGame(gid).DeadAgreedBlack)

	// 12 blocks after the second pass the scoring clock (10) has run out.
	testing.SetRealm(testing.NewUserRealm(charlie))
	ClaimTimeout(cross(cur), gid)
	gv := GetGame(gid)
	uassert.Equal(t, "Finished", gv.Status)
	// Nobody confirmed the final marking (E5 is currently marked dead by Bob's odd toggles):
	// the board is scored as it stands, with no stone removed.
	uassert.Equal(t, "W+7.5", gv.Result)
	uassert.Equal(t, bob.String(), gv.Winner.String())
}

func TestScoringTimeoutWithoutConfirmationScoresBoardAsItStands(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 5, "black", "", 10)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "E5")
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), gid)
	uassert.Equal(t, "Scoring", GetGame(gid).Status)

	testing.SkipHeights(5)
	uassert.AbortsWithMessage(t, cur, "tengen: timeout has not expired yet", func() {
		ClaimTimeout(cross(cur), gid)
	})
	testing.SkipHeights(6)
	ClaimTimeout(cross(cur), gid)
	gv := GetGame(gid)
	// One black stone owns the whole 9x9 board under area scoring: 81 - 0.5 komi.
	uassert.Equal(t, "B+80.5", gv.Result)
	uassert.Equal(t, alice.String(), gv.Winner.String())
	uassert.Equal(t, 1516, GetPlayer(alice).Rating)
}
