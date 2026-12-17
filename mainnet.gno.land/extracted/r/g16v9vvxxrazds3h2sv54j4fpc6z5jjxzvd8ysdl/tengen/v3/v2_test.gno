package tengen

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// The race v2 closes: White's confirm was built while the selection was revision N,
// Black toggles a group (revision N+1) and White's transaction lands afterwards.
func TestConfirmNamesTheRevisionItAgreesTo(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 75, "black", "", 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "E5")
	testing.SetRealm(testing.NewUserRealm(bob))
	PlayMove(cross(cur), gid, "J9")
	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), gid)

	seenByWhite := GetGame(gid).DeadRevision
	uassert.Equal(t, uint64(1), seenByWhite)

	testing.SetRealm(testing.NewUserRealm(alice))
	MarkDeadGroup(cross(cur), gid, "J9")
	uassert.Equal(t, uint64(2), GetGame(gid).DeadRevision)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur,
		"tengen: the dead-stone selection changed (now revision 2); review it and confirm again",
		func() { ConfirmDeadStones(cross(cur), gid, seenByWhite) })
	uassert.False(t, GetGame(gid).DeadAgreedWhite)

	ConfirmDeadStones(cross(cur), gid, 2)
	testing.SetRealm(testing.NewUserRealm(alice))
	ConfirmDeadStones(cross(cur), gid, 2)
	gv := GetGame(gid)
	uassert.Equal(t, "Finished", gv.Status)
	uassert.Equal(t, alice.String(), gv.Winner.String())
	uassert.True(t, gv.Rated)

	// A dispute also moves the revision, so a confirm from before it cannot land after it.
	testing.SetRealm(testing.NewUserRealm(alice))
	gid2 := CreateChallenge(cross(cur), 9, 75, "black", "", 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid2)
	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), gid2)
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), gid2)
	before := GetGame(gid2).DeadRevision
	DisputeDeadStones(cross(cur), gid2)
	uassert.True(t, GetGame(gid2).DeadRevision > before)
}

func TestMoveLimitStartsScoring(cur realm, t *testing.T) {
	resetRealm()
	movesPerPoint = 1
	defer func() { movesPerPoint = MaxMovesPerPoint }()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 75, "black", "", 1000)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)
	uassert.Equal(t, 81, GetGame(gid).MaxMoves)

	cols := "ABCDEFGHJ"
	plies := 0
	for row := 1; row <= 9 && plies < 81; row++ {
		for c := 0; c < 9 && plies < 81; c++ {
			if row == 9 && c >= 4 {
				break
			}
			testing.SetRealm(testing.NewUserRealm(alice))
			PlayMove(cross(cur), gid, string(cols[c])+itoa(row))
			plies++
			if plies == 81 {
				break
			}
			testing.SetRealm(testing.NewUserRealm(bob))
			Pass(cross(cur), gid)
			plies++
		}
	}
	gv := GetGame(gid)
	uassert.Equal(t, 81, gv.MoveCount)
	uassert.Equal(t, "Scoring", gv.Status)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "tengen: game is not active", func() { PlayMove(cross(cur), gid, "J9") })
}

func TestTimeoutBeforeBothPlayedIsNotRated(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 75, "black", "", 10)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "E5")

	testing.SkipHeights(11)
	ClaimTimeout(cross(cur), gid)
	gv := GetGame(gid)
	uassert.Equal(t, "B+Time", gv.Result)
	uassert.False(t, gv.Rated)
	uassert.Equal(t, DefaultRating, GetPlayer(alice).Rating)
	uassert.Equal(t, DefaultRating, GetPlayer(bob).Rating)
	uassert.Equal(t, 0, GetPlayer(alice).Wins)

	// Once both have moved, a timeout is rated as before.
	testing.SetRealm(testing.NewUserRealm(alice))
	gid2 := CreateChallenge(cross(cur), 9, 75, "black", "", 10)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid2)
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid2, "E5")
	testing.SetRealm(testing.NewUserRealm(bob))
	PlayMove(cross(cur), gid2, "C3")
	testing.SkipHeights(11)
	ClaimTimeout(cross(cur), gid2)
	gv2 := GetGame(gid2)
	uassert.Equal(t, "W+Time", gv2.Result)
	uassert.True(t, gv2.Rated)
	uassert.Equal(t, 1516, GetPlayer(bob).Rating)
}

func itoa(n int) string {
	if n < 10 {
		return string(rune('0' + n))
	}
	return string(rune('0'+n/10)) + string(rune('0'+n%10))
}

func TestScoringPageConfirmsTheShownRevision(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 75, "black", "", 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(alice))
	Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(bob))
	Pass(cross(cur), gid)

	page := Render("game/1")
	uassert.True(t, strings.Contains(page, "Selection revision 1."))
	uassert.True(t, strings.Contains(page, "ConfirmDeadStones&gameID=1&revision=1"))
}

func TestUnratedTimeoutSaysSoOnTheGamePage(cur realm, t *testing.T) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 75, "black", "", 10)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)
	testing.SkipHeights(11)
	ClaimTimeout(cross(cur), gid)
	uassert.True(t, strings.Contains(Render("game/1"), "Not rated: one player never made a move"))
}
