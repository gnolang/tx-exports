package cup

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v2"
)

func TestCreateCupValidatesEveryParameter(cur realm, t *testing.T) {
	resetCups()
	p1, _, _, _ := testPlayers()
	testing.SetRealm(testing.NewUserRealm(p1))
	cases := map[string]func(){
		"cup: name must be between 3 and 64 characters": func() { CreateCup(cross(cur), "  ab ", "swiss", 9, 75, 4, 3) },
		"cup: komiTenths must be between -500 and 500":  func() { CreateCup(cross(cur), "Komi Cup", "swiss", 9, 501, 4, 3) },
		"cup: maxPlayers must be between 3 and 16":      func() { CreateCup(cross(cur), "Tiny Cup", "swiss", 9, 75, 2, 3) },
		"cup: daysPerMove must be between 1 and 30":     func() { CreateCup(cross(cur), "Slow Cup", "swiss", 9, 75, 4, 31) },
	}
	for msg, fn := range cases {
		uassert.AbortsWithMessage(t, cur, msg, fn)
	}
	uassert.AbortsWithMessage(t, cur, "cup: maxPlayers must be between 3 and 16", func() {
		CreateCup(cross(cur), "Huge Cup", "swiss", 9, 75, 17, 3)
	})
	long := strings.Repeat("x", 65)
	uassert.AbortsWithMessage(t, cur, "cup: name must be between 3 and 64 characters", func() {
		CreateCup(cross(cur), long, "swiss", 9, 75, 4, 3)
	})
	// Defaults: empty format is round-robin, 0 days becomes the Tengen default.
	cid := CreateCup(cross(cur), "Defaults Cup", "", 19, 65, 3, 0)
	cv := GetCup(cid)
	uassert.Equal(t, FormatRoundRobin, cv.Format)
	uassert.Equal(t, tengen.DefaultDaysPerMove, cv.DaysPerMove)
	uassert.Equal(t, uint64(0), CupCount()-cid)
}

func TestUnknownCupAndPairingIndexesAbort(cur realm, t *testing.T) {
	resetCups()
	p1, _, _, _ := testPlayers()
	testing.SetRealm(testing.NewUserRealm(p1))
	uassert.AbortsWithMessage(t, cur, "cup: tournament not found", func() { JoinCup(cross(cur), 7) })
	cid, m := startThreePlayerCup(cur, "Index Cup", 3)
	testing.SetRealm(testing.NewUserRealm(m.Black))
	uassert.AbortsWithMessage(t, cur, "cup: invalid round number", func() { LinkMatch(cross(cur), cid, 0, 0, 1) })
	uassert.AbortsWithMessage(t, cur, "cup: invalid round number", func() { RecordMatchResult(cross(cur), cid, 99, 0) })
	uassert.AbortsWithMessage(t, cur, "cup: invalid match index", func() { LinkMatch(cross(cur), cid, 1, 9, 1) })
}

func TestRegistrationAndStartGuards(cur realm, t *testing.T) {
	resetCups()
	p1, p2, p3, p4 := testPlayers()
	testing.SetRealm(testing.NewUserRealm(p1))
	cid := CreateCup(cross(cur), "Start Guard Cup", "swiss", 9, 75, 4, 3)
	uassert.AbortsWithMessage(t, cur, "cup: need at least 3 players to start", func() { StartCup(cross(cur), cid) })

	testing.SetRealm(testing.NewUserRealm(p2))
	JoinCup(cross(cur), cid)
	testing.SetRealm(testing.NewUserRealm(p3))
	JoinCup(cross(cur), cid)
	// A player who is not the organizer cannot start before the cup is full.
	uassert.AbortsWithMessage(t, cur, "cup: only creator can start before tournament is full", func() { StartCup(cross(cur), cid) })

	testing.SetRealm(testing.NewUserRealm(p1))
	uassert.AbortsWithMessage(t, cur, "cup: tournament is not in progress", func() { RecordMatchResult(cross(cur), cid, 1, 0) })
	StartCup(cross(cur), cid)
	uassert.AbortsWithMessage(t, cur, "cup: tournament already started", func() { StartCup(cross(cur), cid) })
	testing.SetRealm(testing.NewUserRealm(p4))
	uassert.AbortsWithMessage(t, cur, "cup: tournament registration is closed", func() { JoinCup(cross(cur), cid) })
}

func TestAFullCupCanBeStartedByAnyEntrant(cur realm, t *testing.T) {
	resetCups()
	p1, p2, p3, _ := testPlayers()
	testing.SetRealm(testing.NewUserRealm(p1))
	cid := CreateCup(cross(cur), "Full House Cup", "round-robin", 9, 75, 3, 3)
	testing.SetRealm(testing.NewUserRealm(p2))
	JoinCup(cross(cur), cid)
	testing.SetRealm(testing.NewUserRealm(p3))
	JoinCup(cross(cur), cid)
	StartCup(cross(cur), cid)
	uassert.Equal(t, StatusInProgress, GetCup(cid).Status)
	uassert.Equal(t, 3, GetCup(cid).TotalRounds)
}

func TestByePairingsTakeNoGame(cur realm, t *testing.T) {
	resetCups()
	cid, _ := startThreePlayerCup(cur, "Bye Cup", 3)
	cup := mustGetCup(cid)
	var bye *Match
	for _, m := range cup.Rounds[0] {
		if m.IsBye {
			bye = m
		}
	}
	uassert.True(t, bye != nil && bye.Finished, "bye is scored at start")
	uassert.Equal(t, "BYE", bye.Result)
	testing.SetRealm(testing.NewUserRealm(bye.Black))
	uassert.AbortsWithMessage(t, cur, "cup: bye pairing does not take a game", func() { LinkMatch(cross(cur), cid, 1, bye.Index, 1) })
	uassert.AbortsWithMessage(t, cur, "cup: bye is scored automatically", func() { RecordMatchResult(cross(cur), cid, 1, bye.Index) })
	uassert.Equal(t, 1, cup.Standings[bye.Black.String()].Byes)
}

func TestLinkedGameMustMatchPairingAndSettings(cur realm, t *testing.T) {
	resetCups()
	cid, m := startThreePlayerCup(cur, "Settings Cup", 3)

	// Colors reversed.
	swapped := playTengenResign(cur, m.White, m.Black, 9, 75, true, 3)
	testing.SetRealm(testing.NewUserRealm(m.Black))
	uassert.AbortsWithMessage(t, cur, "cup: game players/colors do not match tournament pairing", func() {
		LinkMatch(cross(cur), cid, 1, m.Index, swapped)
	})

	// Different komi.
	komi := playTengenResign(cur, m.Black, m.White, 9, 65, true, 3)
	testing.SetRealm(testing.NewUserRealm(m.Black))
	uassert.AbortsWithMessage(t, cur, "cup: game komi does not match tournament", func() {
		LinkMatch(cross(cur), cid, 1, m.Index, komi)
	})

	// Challenge not accepted yet.
	testing.SetRealm(testing.NewUserRealm(m.Black))
	open := tengen.CreateCorrespondenceChallenge(cross(cur), 9, 75, "black", m.White.String(), 3)
	uassert.AbortsWithMessage(t, cur, "cup: game must be accepted before linking", func() {
		LinkMatch(cross(cur), cid, 1, m.Index, open)
	})
}

func TestResultsNeedALinkedFinishedGameAndCountOnce(cur realm, t *testing.T) {
	resetCups()
	cid, m := startThreePlayerCup(cur, "Record Cup", 3)
	testing.SetRealm(testing.NewUserRealm(m.Black))
	uassert.AbortsWithMessage(t, cur, "cup: link the Tengen game before recording result", func() {
		RecordMatchResult(cross(cur), cid, 1, m.Index)
	})

	testing.SetRealm(testing.NewUserRealm(m.Black))
	gid := tengen.CreateCorrespondenceChallenge(cross(cur), 9, 75, "black", m.White.String(), 3)
	testing.SetRealm(testing.NewUserRealm(m.White))
	tengen.AcceptChallenge(cross(cur), gid)
	LinkMatch(cross(cur), cid, 1, m.Index, gid)
	uassert.AbortsWithMessage(t, cur, "cup: linked Tengen game is not finished yet", func() {
		RecordMatchResult(cross(cur), cid, 1, m.Index)
	})

	tengen.Resign(cross(cur), gid) // White resigns: Black wins
	// Anyone may import the finished result.
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("observer")))
	RecordMatchResult(cross(cur), cid, 1, m.Index)
	uassert.AbortsWithMessage(t, cur, "cup: match result already recorded", func() {
		RecordMatchResult(cross(cur), cid, 1, m.Index)
	})
	testing.SetRealm(testing.NewUserRealm(m.Black))
	uassert.AbortsWithMessage(t, cur, "cup: match already finished", func() {
		LinkMatch(cross(cur), cid, 1, m.Index, gid)
	})
	uassert.Equal(t, 2, mustGetCup(cid).Standings[m.Black.String()].PointsX2-2*mustGetCup(cid).Standings[m.Black.String()].Byes)
}
