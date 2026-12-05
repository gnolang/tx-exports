package cup

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v2"
)

func testPlayers() (address, address, address, address) {
	return testutils.TestAddress("p1"),
		testutils.TestAddress("p2"),
		testutils.TestAddress("p3"),
		testutils.TestAddress("p4")
}

func resetCups() {
	nextCupID = 0
	cups = avl.NewTree()
}

// playTengenResign creates a correspondence match in r/tengen and finishes it cleanly
// by having loser resign.
func playTengenResign(cur realm, black, white address, size, komiTenths int, blackWins bool, days int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(black))
	gid := tengen.CreateCorrespondenceChallenge(cross(cur), size, komiTenths, "black", white.String(), days)
	testing.SetRealm(testing.NewUserRealm(white))
	tengen.AcceptChallenge(cross(cur), gid)

	if blackWins {
		testing.SetRealm(testing.NewUserRealm(white))
		tengen.Resign(cross(cur), gid)
	} else {
		testing.SetRealm(testing.NewUserRealm(black))
		tengen.Resign(cross(cur), gid)
	}
	return gid
}

// playTengenDraw finishes a zero-komi game as Jigo via two passes and dead-stone confirmation.
func playTengenDraw(cur realm, black, white address, size int, days int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(black))
	gid := tengen.CreateCorrespondenceChallenge(cross(cur), size, 0, "black", white.String(), days)
	testing.SetRealm(testing.NewUserRealm(white))
	tengen.AcceptChallenge(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(black))
	tengen.Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(white))
	tengen.Pass(cross(cur), gid)
	testing.SetRealm(testing.NewUserRealm(black))
	tengen.ConfirmDeadStones(cross(cur), gid, tengen.GetGame(gid).DeadRevision)
	testing.SetRealm(testing.NewUserRealm(white))
	tengen.ConfirmDeadStones(cross(cur), gid, tengen.GetGame(gid).DeadRevision)
	return gid
}

func TestRoundRobinFullTournamentThreePlayersWithByes(cur realm, t *testing.T) {
	resetCups()
	p1, p2, p3, _ := testPlayers()

	testing.SetRealm(testing.NewUserRealm(p1))
	cid := CreateCup(cross(cur), "Autumn 9x9 Round Robin", "round-robin", 9, 75, 4, 3)
	uassert.Equal(t, uint64(1), cid)
	uassert.Equal(t, uint64(1), CupCount())

	testing.SetRealm(testing.NewUserRealm(p2))
	JoinCup(cross(cur), cid)
	testing.SetRealm(testing.NewUserRealm(p3))
	JoinCup(cross(cur), cid)

	// Start with 3 players -> odd count generates 3 rounds with 1 bye each.
	testing.SetRealm(testing.NewUserRealm(p1))
	StartCup(cross(cur), cid)

	cv := GetCup(cid)
	uassert.Equal(t, StatusInProgress, cv.Status)
	uassert.Equal(t, 3, cv.TotalRounds)
	uassert.Equal(t, 1, cv.CurrentRound)

	cupObj := mustGetCup(cid)
	for r := 1; r <= 3; r++ {
		for _, m := range cupObj.Rounds[r-1] {
			if m.IsBye {
				continue
			}
			// Make p1 always win when p1 plays; otherwise p2 beats p3.
			blackWins := m.Black == p1 || (m.Black == p2 && m.White == p3)
			gid := playTengenResign(cur, m.Black, m.White, 9, 75, blackWins, 3)

			testing.SetRealm(testing.NewUserRealm(m.Black))
			LinkMatch(cross(cur), cid, r, m.Index, gid)
			RecordMatchResult(cross(cur), cid, r, m.Index)
		}
	}

	cv = GetCup(cid)
	uassert.Equal(t, StatusCompleted, cv.Status)
	uassert.Equal(t, p1.String(), cv.Champion.String())
	uassert.Equal(t, 6, cupObj.Standings[p1.String()].PointsX2) // 2 wins + 1 bye = 3.0 pts (6 x2)
	uassert.Equal(t, 4, cupObj.Standings[p2.String()].PointsX2) // 1 win + 1 bye = 2.0 pts
	uassert.Equal(t, 2, cupObj.Standings[p3.String()].PointsX2) // 0 wins + 1 bye = 1.0 pt
}

func TestSwissTournamentFourPlayersAutoPairingsAndSOS(cur realm, t *testing.T) {
	resetCups()
	p1, p2, p3, p4 := testPlayers()

	testing.SetRealm(testing.NewUserRealm(p1))
	cid := CreateCup(cross(cur), "Winter Swiss Open", "swiss", 9, 75, 4, 7)

	testing.SetRealm(testing.NewUserRealm(p2))
	JoinCup(cross(cur), cid)
	testing.SetRealm(testing.NewUserRealm(p3))
	JoinCup(cross(cur), cid)
	// Non-creator cannot start before maxPlayers reached.
	uassert.AbortsWithMessage(t, cur, "cup: only creator can start before tournament is full", func() {
		StartCup(cross(cur), cid)
	})
	testing.SetRealm(testing.NewUserRealm(p4))
	JoinCup(cross(cur), cid)

	// Anyone can start once maxPlayers (4) joined.
	StartCup(cross(cur), cid)
	cv := GetCup(cid)
	uassert.Equal(t, 3, cv.TotalRounds)
	uassert.Equal(t, 1, cv.CurrentRound)

	cupObj := mustGetCup(cid)
	// Round 1: p1 and p2 win their pairings.
	for _, m := range cupObj.Rounds[0] {
		blackWins := m.Black == p1 || m.Black == p2
		gid := playTengenResign(cur, m.Black, m.White, 9, 75, blackWins, 7)
		testing.SetRealm(testing.NewUserRealm(p1))
		LinkMatch(cross(cur), cid, 1, m.Index, gid)
		RecordMatchResult(cross(cur), cid, 1, m.Index)
	}
	uassert.Equal(t, 2, GetCup(cid).CurrentRound)
	uassert.Equal(t, 2, len(cupObj.Rounds))

	// Round 2: p1 beats opponent, p3 beats p4.
	for _, m := range cupObj.Rounds[1] {
		var blackWins bool
		if m.Black == p1 || m.White == p1 {
			blackWins = m.Black == p1
		} else {
			blackWins = m.Black == p3
		}
		gid := playTengenResign(cur, m.Black, m.White, 9, 75, blackWins, 7)
		testing.SetRealm(testing.NewUserRealm(p1))
		LinkMatch(cross(cur), cid, 2, m.Index, gid)
		RecordMatchResult(cross(cur), cid, 2, m.Index)
	}
	uassert.Equal(t, 3, GetCup(cid).CurrentRound)

	// Round 3: p1 beats remaining opponent -> 3.0 pts undefeated champion.
	for _, m := range cupObj.Rounds[2] {
		var blackWins bool
		if m.Black == p1 || m.White == p1 {
			blackWins = m.Black == p1
		} else {
			blackWins = m.Black == p2
		}
		gid := playTengenResign(cur, m.Black, m.White, 9, 75, blackWins, 7)
		testing.SetRealm(testing.NewUserRealm(p1))
		LinkMatch(cross(cur), cid, 3, m.Index, gid)
		RecordMatchResult(cross(cur), cid, 3, m.Index)
	}

	cv = GetCup(cid)
	uassert.Equal(t, StatusCompleted, cv.Status)
	uassert.Equal(t, p1.String(), cv.Champion.String())
	uassert.Equal(t, 6, cupObj.Standings[p1.String()].PointsX2)
}

func TestCupDrawResultAndValidationGuards(cur realm, t *testing.T) {
	resetCups()
	p1, p2, p3, p4 := testPlayers()

	testing.SetRealm(testing.NewUserRealm(p1))
	uassert.AbortsWithMessage(t, cur, "cup: format must be round-robin or swiss", func() {
		CreateCup(cross(cur), "Bad Cup", "knockout", 9, 0, 4, 3)
	})
	uassert.AbortsWithMessage(t, cur, "cup: board size must be 9, 13, or 19", func() {
		CreateCup(cross(cur), "Bad Size", "swiss", 11, 0, 4, 3)
	})

	cid := CreateCup(cross(cur), "Zero Komi League", "round-robin", 9, 0, 3, 2)
	testing.SetRealm(testing.NewUserRealm(p2))
	JoinCup(cross(cur), cid)
	uassert.AbortsWithMessage(t, cur, "cup: player already registered", func() {
		JoinCup(cross(cur), cid)
	})
	testing.SetRealm(testing.NewUserRealm(p3))
	JoinCup(cross(cur), cid)
	testing.SetRealm(testing.NewUserRealm(p4))
	uassert.AbortsWithMessage(t, cur, "cup: tournament is full", func() {
		JoinCup(cross(cur), cid)
	})

	testing.SetRealm(testing.NewUserRealm(p1))
	StartCup(cross(cur), cid)
	cupObj := mustGetCup(cid)
	// Pick the non-bye match in Round 1 and play a draw on tengen.
	for _, m := range cupObj.Rounds[0] {
		if m.IsBye {
			continue
		}
		// Linking wrong board size must abort.
		badGame := playTengenResign(cur, m.Black, m.White, 13, 0, true, 2)
		testing.SetRealm(testing.NewUserRealm(p1))
		uassert.AbortsWithMessage(t, cur, "cup: game board size does not match tournament", func() {
			LinkMatch(cross(cur), cid, 1, m.Index, badGame)
		})

		drawGame := playTengenDraw(cur, m.Black, m.White, 9, 2)
		testing.SetRealm(testing.NewUserRealm(p1))
		LinkMatch(cross(cur), cid, 1, m.Index, drawGame)
		RecordMatchResult(cross(cur), cid, 1, m.Index)
		uassert.Equal(t, 1, cupObj.Standings[m.Black.String()].Draws)
		uassert.Equal(t, 1, cupObj.Standings[m.White.String()].Draws)
	}
}

func TestCupRenderRoutes(cur realm, t *testing.T) {
	resetCups()
	p1, p2, p3, _ := testPlayers()
	testing.SetRealm(testing.NewUserRealm(p1))
	cid := CreateCup(cross(cur), "Tengen Showcase Cup", "round-robin", 9, 75, 4, 3)

	listOut := Render("")
	uassert.True(t, strings.Contains(listOut, "Tengen Cup — On-Chain Go Tournaments"))
	uassert.True(t, strings.Contains(listOut, "Tengen Showcase Cup"))
	uassert.True(t, strings.Contains(listOut, `exec="CreateCup"`))

	testing.SetRealm(testing.NewUserRealm(p2))
	JoinCup(cross(cur), cid)
	testing.SetRealm(testing.NewUserRealm(p3))
	JoinCup(cross(cur), cid)
	testing.SetRealm(testing.NewUserRealm(p1))
	StartCup(cross(cur), cid)

	detail := Render("cup/" + strconv.FormatUint(cid, 10))
	uassert.True(t, strings.Contains(detail, "Tengen Showcase Cup"))
	uassert.True(t, strings.Contains(detail, "Standings (3/4 players)"))
	uassert.True(t, strings.Contains(detail, "Round 1"))
	uassert.True(t, strings.Contains(detail, "CreateCorrespondenceChallenge"))

	nf := Render("cup/999")
	uassert.True(t, strings.Contains(nf, "Tournament Not Found"))
}

// startThreePlayerCup creates a 3-player round-robin (one bye per round) and returns
// the cup and its first real (non-bye) pairing.
func startThreePlayerCup(cur realm, name string, days int64) (uint64, *Match) {
	p1, p2, p3, _ := testPlayers()
	testing.SetRealm(testing.NewUserRealm(p1))
	cid := CreateCup(cross(cur), name, "round-robin", 9, 75, 3, days)
	testing.SetRealm(testing.NewUserRealm(p2))
	JoinCup(cross(cur), cid)
	testing.SetRealm(testing.NewUserRealm(p3))
	JoinCup(cross(cur), cid)
	testing.SetRealm(testing.NewUserRealm(p1))
	StartCup(cross(cur), cid)
	for _, m := range mustGetCup(cid).Rounds[0] {
		if !m.IsBye {
			return cid, m
		}
	}
	panic("no real pairing in round 1")
}

func TestCupRejectsGamesPlayedBeforeTheStart(cur realm, t *testing.T) {
	resetCups()
	p1, p2, p3, _ := testPlayers()
	// Every possible pair already has an old game in which Black won.
	old12 := playTengenResign(cur, p1, p2, 9, 75, true, 3)
	old21 := playTengenResign(cur, p2, p1, 9, 75, true, 3)
	old13 := playTengenResign(cur, p1, p3, 9, 75, true, 3)
	old31 := playTengenResign(cur, p3, p1, 9, 75, true, 3)
	old23 := playTengenResign(cur, p2, p3, 9, 75, true, 3)
	old32 := playTengenResign(cur, p3, p2, 9, 75, true, 3)
	testing.SkipHeights(1)

	cid, m := startThreePlayerCup(cur, "History Check Cup", 3)
	var old uint64
	for _, g := range []uint64{old12, old21, old13, old31, old23, old32} {
		gv := tengen.GetGame(g)
		if gv.Black == m.Black && gv.White == m.White {
			old = g
		}
	}
	uassert.True(t, old != 0)
	testing.SetRealm(testing.NewUserRealm(m.Black))
	uassert.AbortsWithMessage(t, cur, "cup: game was created before the tournament started", func() {
		LinkMatch(cross(cur), cid, 1, m.Index, old)
	})
}

func TestCupLinkedGameCannotBeSwappedOrReused(cur realm, t *testing.T) {
	resetCups()
	cid, m := startThreePlayerCup(cur, "No Swap Cup", 3)

	// White wins the real tournament game.
	real := playTengenResign(cur, m.Black, m.White, 9, 75, false, 3)
	testing.SetRealm(testing.NewUserRealm(m.White))
	LinkMatch(cross(cur), cid, 1, m.Index, real)

	// Black plays another game they win and tries to swap it in before the result is recorded.
	other := playTengenResign(cur, m.Black, m.White, 9, 75, true, 3)
	testing.SetRealm(testing.NewUserRealm(m.Black))
	uassert.AbortsWithMessage(t, cur, "cup: match already has a linked game", func() {
		LinkMatch(cross(cur), cid, 1, m.Index, other)
	})

	RecordMatchResult(cross(cur), cid, 1, m.Index)
	cup := mustGetCup(cid)
	recorded := cup.Rounds[0][m.Index]
	uassert.True(t, recorded.Finished)
	uassert.Equal(t, "W+R", recorded.Result)
	uassert.True(t, recorded.Winner == m.White, "the real game's winner counts")
	uassert.Equal(t, 1, cup.Standings[m.Black.String()].Losses)
	uassert.True(t, cup.LinkedGames[real])
	uassert.False(t, cup.LinkedGames[other])
}

func TestCupGameCountsForOnePairingOnly(cur realm, t *testing.T) {
	resetCups()
	p1, p2, p3, p4 := testPlayers()
	testing.SetRealm(testing.NewUserRealm(p1))
	cid := CreateCup(cross(cur), "Reuse Guard Cup", "round-robin", 9, 75, 4, 3)
	for _, p := range []address{p2, p3, p4} {
		testing.SetRealm(testing.NewUserRealm(p))
		JoinCup(cross(cur), cid)
	}
	testing.SetRealm(testing.NewUserRealm(p1))
	StartCup(cross(cur), cid)
	cup := mustGetCup(cid)

	// Round 1 pairing A/B gets a game; that same game must not count for a later round.
	m1 := cup.Rounds[0][0]
	g := playTengenResign(cur, m1.Black, m1.White, 9, 75, true, 3)
	testing.SetRealm(testing.NewUserRealm(p1))
	LinkMatch(cross(cur), cid, 1, m1.Index, g)
	for r := 1; r < len(cup.Rounds); r++ {
		for _, m := range cup.Rounds[r] {
			if m.Black == m1.Black && m.White == m1.White {
				uassert.AbortsWithMessage(t, cur, "cup: game is already linked to another pairing", func() {
					LinkMatch(cross(cur), cid, r+1, m.Index, g)
				})
			}
		}
	}
	uassert.True(t, cup.LinkedGames[g])
}

func TestCupRequiresTheTournamentTimeControl(cur realm, t *testing.T) {
	resetCups()
	cid, m := startThreePlayerCup(cur, "Clock Check Cup", 5)

	// Correspondence with the wrong days per move.
	wrongDays := playTengenResign(cur, m.Black, m.White, 9, 75, true, 3)
	testing.SetRealm(testing.NewUserRealm(m.Black))
	uassert.AbortsWithMessage(t, cur, "cup: game time control does not match tournament", func() {
		LinkMatch(cross(cur), cid, 1, m.Index, wrongDays)
	})

	// Block-clock game.
	testing.SetRealm(testing.NewUserRealm(m.Black))
	blitz := tengen.CreateChallenge(cross(cur), 9, 75, "black", m.White.String(), 30)
	testing.SetRealm(testing.NewUserRealm(m.White))
	tengen.AcceptChallenge(cross(cur), blitz)
	testing.SetRealm(testing.NewUserRealm(m.Black))
	uassert.AbortsWithMessage(t, cur, "cup: game time control does not match tournament", func() {
		LinkMatch(cross(cur), cid, 1, m.Index, blitz)
	})

	// Matching correspondence game links fine.
	ok := playTengenResign(cur, m.Black, m.White, 9, 75, true, 5)
	testing.SetRealm(testing.NewUserRealm(m.Black))
	LinkMatch(cross(cur), cid, 1, m.Index, ok)
	uassert.Equal(t, ok, mustGetCup(cid).Rounds[0][m.Index].GameID)
}

func TestCupOutsidersCannotLinkGames(cur realm, t *testing.T) {
	resetCups()
	cid, m := startThreePlayerCup(cur, "Outsider Cup", 3)
	g := playTengenResign(cur, m.Black, m.White, 9, 75, true, 3)
	outsider := testutils.TestAddress("outsider")
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "cup: only match players or organizer may link game", func() {
		LinkMatch(cross(cur), cid, 1, m.Index, g)
	})
}
