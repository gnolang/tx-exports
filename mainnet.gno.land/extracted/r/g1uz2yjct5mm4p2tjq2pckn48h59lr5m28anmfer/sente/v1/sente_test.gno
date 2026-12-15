package sente

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	goban "gno.land/p/g1uz2yjct5mm4p2tjq2pckn48h59lr5m28anmfer/goban/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

// newGame: alice opens a 9x9 challenge as black, bob accepts.
func newGame(cur realm, hours int) int {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenChallenge(cross(cur), 9, 13, "black", hours)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), id)
	return id
}

// moves plays alternately alice (black) and bob (white).
func moves(cur realm, id int, vs ...string) {
	for _, v := range vs {
		if mustGame(id).g.ToMove() == goban.Black {
			testing.SetRealm(testing.NewUserRealm(alice))
		} else {
			testing.SetRealm(testing.NewUserRealm(bob))
		}
		Play(cross(cur), id, v)
	}
}

func TestOpenChallengeValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "goban: board size must be 9, 13 or 19", func() { OpenChallenge(cross(cur), 10, 13, "black", 24) })
	uassert.AbortsWithMessage(t, cur, "komi must be between 0 and 10.5 points (0 to 21 half points)", func() { OpenChallenge(cross(cur), 9, 30, "black", 24) })
	uassert.AbortsWithMessage(t, cur, `color must be "black" or "white"`, func() { OpenChallenge(cross(cur), 9, 13, "red", 24) })
	uassert.AbortsWithMessage(t, cur, "moveHours must be between 1 and 720", func() { OpenChallenge(cross(cur), 9, 13, "white", 0) })
}

func TestChallengeLifecycle(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenChallenge(cross(cur), 19, 13, "white", 24)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "only the creator can cancel a challenge", func() { CancelChallenge(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), id)
	gm := mustGame(id)
	uassert.Equal(t, bob.String(), gm.black.String())
	uassert.Equal(t, alice.String(), gm.white.String())
	uassert.AbortsWithMessage(t, cur, "this challenge is no longer open", func() { AcceptChallenge(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "you are not a player in this game", func() { Play(cross(cur), id, "D4") })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "it is not your turn", func() { Play(cross(cur), id, "D4") })
	testing.SetRealm(testing.NewUserRealm(bob))
	Play(cross(cur), id, "Q16")
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "goban: point is occupied", func() { Play(cross(cur), id, "q16") })
	uassert.AbortsWithMessage(t, cur, "goban: vertex must look like D4 or pass", func() { Play(cross(cur), id, "I5") })

	testing.SetRealm(testing.NewUserRealm(alice))
	id2 := OpenChallenge(cross(cur), 9, 13, "black", 24)
	CancelChallenge(cross(cur), id2)
	uassert.Equal(t, "Cancelled", mustGame(id2).result)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "this challenge is no longer open", func() { AcceptChallenge(cross(cur), id2) })
}

func TestCaptureKoAndSuicideThroughTheRealm(cur realm, t *testing.T) {
	id := newGame(cur, 24)
	// Black builds three sides of a ko, White the other three; Black's E5 is captured by D5.
	moves(cur, id, "D6", "E6", "C5", "F5", "D4", "E4", "E5", "D5")
	gm := mustGame(id)
	uassert.Equal(t, 1, gm.g.Captures(goban.White))
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "goban: ko, play elsewhere first", func() { Play(cross(cur), id, "E5") })
	moves(cur, id, "H8", "H2", "E5") // after a ko threat exchange, Black retakes
	uassert.Equal(t, 1, gm.g.Captures(goban.Black))

	id2 := newGame(cur, 24)
	moves(cur, id2, "E5", "B9", "E4", "A8")
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "goban: suicide is not allowed", func() { Play(cross(cur), id2, "A9") })
}

// wallGame: black owns columns A-D, white E-J, and a dead white stone sits at B5.
func wallGame(cur realm) int {
	id := newGame(cur, 24)
	for r := 1; r <= 9; r++ {
		n := string(rune('0' + r))
		moves(cur, id, "D"+n, "E"+n)
	}
	moves(cur, id, "pass", "B5", "pass", "pass")
	return id
}

func TestPassPassScoringAndDeadStoneAgreement(cur realm, t *testing.T) {
	ra, rb := getPlayer(alice).rating, getPlayer(bob).rating
	id := wallGame(cur)
	gm := mustGame(id)
	uassert.Equal(t, int(phaseScoring), int(gm.phase))
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "the game is not in play (scoring)", func() { Play(cross(cur), id, "A1") })
	uassert.Equal(t, "W+43.5", gm.g.AreaScore(gm.deadList()).Result()) // B5 not yet marked: A-C is neutral

	ToggleDead(cross(cur), id, "B5")
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptScore(cross(cur), id, gm.rev)
	uassert.True(t, gm.accepted[goban.White])
	testing.SetRealm(testing.NewUserRealm(alice))
	ToggleDead(cross(cur), id, "B5") // unmark: clears bob's acceptance
	uassert.False(t, gm.accepted[goban.White])
	uassert.Equal(t, 0, len(gm.deadList()))
	ToggleDead(cross(cur), id, "b5")
	uassert.AbortsWithMessage(t, cur, "there is no stone at A1", func() { ToggleDead(cross(cur), id, "A1") })
	AcceptScore(cross(cur), id, gm.rev)
	uassert.Equal(t, int(phaseScoring), int(gm.phase)) // one acceptance is not enough
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptScore(cross(cur), id, gm.rev)

	uassert.Equal(t, int(phaseOver), int(gm.phase))
	uassert.Equal(t, "W+15.5", gm.result)
	uassert.Equal(t, int(goban.White), int(gm.winner))
	uassert.Equal(t, ra+rb, getPlayer(alice).rating+getPlayer(bob).rating)
	uassert.True(t, getPlayer(bob).rating > rb)
	uassert.True(t, strings.Contains(Render("game/"+itoa(id)), "white wins by 15.5 points (W+15.5)"))
}

func TestResumePlayAfterPasses(cur realm, t *testing.T) {
	id := newGame(cur, 24)
	moves(cur, id, "E5", "pass", "pass")
	gm := mustGame(id)
	uassert.Equal(t, int(phaseScoring), int(gm.phase))
	testing.SetRealm(testing.NewUserRealm(bob))
	ResumePlay(cross(cur), id)
	uassert.Equal(t, int(phasePlay), int(gm.phase))
	moves(cur, id, "C3") // white resumed on his turn, so black moves first
	uassert.Equal(t, 0, gm.g.ConsecutivePasses())
}

func TestResignationAndRatings(cur realm, t *testing.T) {
	id := newGame(cur, 24)
	moves(cur, id, "E5")
	ra := getPlayer(alice).rating
	testing.SetRealm(testing.NewUserRealm(bob))
	Resign(cross(cur), id)
	gm := mustGame(id)
	uassert.Equal(t, "B+R", gm.result)
	uassert.True(t, getPlayer(alice).rating > ra)
	uassert.AbortsWithMessage(t, cur, "the game is not running", func() { Resign(cross(cur), id) })
}

func TestMoveClockAndTimeoutClaim(cur realm, t *testing.T) {
	id := newGame(cur, 1)
	moves(cur, id, "E5") // white (bob) to move within one hour
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "the clock has not run out yet", func() { ClaimTimeout(cross(cur), id) })
	testing.SkipHeights(721) // 721 blocks x 5 s = 3605 s
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "the clock ran out; the opponent may claim the game", func() { Play(cross(cur), id, "C3") })
	uassert.AbortsWithMessage(t, cur, "you cannot claim a timeout on your own move", func() { ClaimTimeout(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	ClaimTimeout(cross(cur), id)
	uassert.Equal(t, "B+T", mustGame(id).result)
}

func TestPracticeGame(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	id := OpenChallenge(cross(cur), 9, 13, "black", 24)
	AcceptChallenge(cross(cur), id)
	r := getPlayer(carol).rating
	Play(cross(cur), id, "E5") // black
	Play(cross(cur), id, "C3") // white, same player
	uassert.AbortsWithMessage(t, cur, "practice games have no clock", func() { ClaimTimeout(cross(cur), id) })
	Play(cross(cur), id, "pass")
	Play(cross(cur), id, "pass")
	AcceptScore(cross(cur), id, mustGame(id).rev) // one acceptance counts for both sides
	gm := mustGame(id)
	uassert.Equal(t, int(phaseOver), int(gm.phase))
	uassert.Equal(t, r, getPlayer(carol).rating)
}

func TestElo(t *testing.T) {
	uassert.Equal(t, 500, expected(0))
	uassert.Equal(t, 760, expected(200))
	uassert.Equal(t, 240, expected(-200))
	uassert.Equal(t, 991, expected(5000))
	uassert.Equal(t, 16, eloDelta(1500, 1500, 1000))
	uassert.Equal(t, -16, eloDelta(1500, 1500, 0))
	uassert.Equal(t, 0, eloDelta(1500, 1500, 500))
	uassert.Equal(t, 8, eloDelta(1700, 1500, 1000)) // 32 * (1 - 0.760) = 7.68
	uassert.Equal(t, -24, eloDelta(1700, 1500, 0))  // 32 * (0 - 0.760) = -24.3
}

func itoa(i int) string { return strings.TrimLeft(key(i), "0") }

// The scoring window starts at the second pass and is fixed: marking does not
// extend it, and after it nothing but finalising is possible.
func TestScoringWindowIsFixed(cur realm, t *testing.T) {
	id := newGame(cur, 1)
	moves(cur, id, "E5", "C3", "pass", "pass") // black to move
	gm := mustGame(id)
	end := gm.deadline()
	testing.SkipHeights(360) // 30 minutes
	testing.SetRealm(testing.NewUserRealm(bob))
	ToggleDead(cross(cur), id, "E5")
	uassert.Equal(t, end, gm.deadline())
	testing.SkipHeights(400) // past the window
	closed := "the scoring window has closed; either player may finalise the score"
	uassert.AbortsWithMessage(t, cur, closed, func() { ToggleDead(cross(cur), id, "C3") })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, closed, func() { ResumePlay(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, closed, func() { AcceptScore(cross(cur), id, gm.rev) })
	mustContain(t, Render("game/"+itoa(id)), "closed", "## Scoring window closed", "$help&func=ClaimTimeout&id="+itoa(id))
	ClaimTimeout(cross(cur), id) // the side that would lose may finalise too
	uassert.Equal(t, int(phaseOver), int(gm.phase))
}

// At expiry only the marks both players accepted count.
func TestScoringExpiryCountsOnlyMarksBothAccepted(cur realm, t *testing.T) {
	id := wallGame(cur)
	gm := mustGame(id)
	testing.SetRealm(testing.NewUserRealm(alice))
	ToggleDead(cross(cur), id, "B5") // the dead white stone
	AcceptScore(cross(cur), id, gm.rev)
	testing.SetRealm(testing.NewUserRealm(bob))
	ToggleDead(cross(cur), id, "D5") // the whole black wall, which is alive
	AcceptScore(cross(cur), id, gm.rev)
	testing.SkipHeights(24*720 + 1)
	ClaimTimeout(cross(cur), id)
	uassert.Equal(t, "W+15.5", gm.result) // only B5 counts as dead

	// Nobody accepted anything: the board counts as it stands.
	id2 := wallGame(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	ToggleDead(cross(cur), id2, "B5")
	testing.SkipHeights(24*720 + 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimTimeout(cross(cur), id2)
	uassert.Equal(t, "W+43.5", mustGame(id2).result)
	uassert.Equal(t, 0, len(mustGame(id2).deadList()))
}

// An acceptance names the marks revision the player looked at; a mark placed
// in between makes it fail instead of accepting marks nobody saw.
func TestAcceptScoreNeedsTheMarksSeen(cur realm, t *testing.T) {
	id := wallGame(cur)
	gm := mustGame(id)
	uassert.Equal(t, 1, gm.rev) // entering scoring starts a revision
	testing.SetRealm(testing.NewUserRealm(alice))
	ToggleDead(cross(cur), id, "B5") // revision 2: bob reads this board
	ToggleDead(cross(cur), id, "B5") // revision 3: alice unmarks it again
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "the marks changed since revision 2 (now 3); check the board again", func() { AcceptScore(cross(cur), id, 2) })
	uassert.False(t, gm.accepted[goban.White])
	mustContain(t, Render("game/"+itoa(id)), "rev", "marks revision 3", "$help&func=AcceptScore&id="+itoa(id)+"&rev=3")
	AcceptScore(cross(cur), id, 3)
	uassert.True(t, gm.accepted[goban.White])
}

// After ResumePlay the game needs two new passes to stop again.
func TestOnePassAfterResumeDoesNotEndPlay(cur realm, t *testing.T) {
	id := newGame(cur, 24)
	moves(cur, id, "E5", "pass", "pass") // white to move
	gm := mustGame(id)
	rev := gm.rev
	testing.SetRealm(testing.NewUserRealm(bob))
	ResumePlay(cross(cur), id)
	moves(cur, id, "pass") // one pass by black, who moves first after white's resume
	uassert.Equal(t, int(phasePlay), int(gm.phase))
	uassert.Equal(t, 1, gm.g.ConsecutivePasses())
	moves(cur, id, "pass")
	uassert.Equal(t, int(phaseScoring), int(gm.phase))
	uassert.True(t, gm.rev > rev) // an acceptance signed in the earlier phase cannot carry over
}

// A game stops at 1,000 moves (passes count): it goes to scoring and play
// cannot resume, so no loop can grow a game record without bound.
func TestMoveCap(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	id := OpenChallenge(cross(cur), 9, 13, "black", 24)
	AcceptChallenge(cross(cur), id)
	gm := mustGame(id)
	for gm.moves < maxMoves { // pass, pass, resume: the cheapest stalling loop
		Play(cross(cur), id, "pass")
		if gm.phase == phaseScoring && gm.moves < maxMoves {
			ResumePlay(cross(cur), id)
		}
	}
	uassert.Equal(t, maxMoves, len(gm.g.Moves()))
	uassert.Equal(t, int(phaseScoring), int(gm.phase))
	uassert.AbortsWithMessage(t, cur, "the game reached the 1000-move cap; mark dead stones and accept the score", func() { ResumePlay(cross(cur), id) })
	mustContain(t, Render(""), "home", "move 1000 (scoring)")
	if strings.Contains(Render("game/"+itoa(id)), "func=ResumePlay") {
		t.Fatal("a capped game must not offer Resume play")
	}
	AcceptScore(cross(cur), id, gm.rev)
	uassert.Equal(t, int(phaseOver), int(gm.phase))
}

// The curator can put a notice on every page and retire the club (no new
// games); anyone can read the ladder through plain getters.
func TestCuratorNoticeRetireAndLadderGetters(cur realm, t *testing.T) {
	id := newGame(cur, 24)
	testing.SetRealm(testing.NewUserRealm(alice))
	open := OpenChallenge(cross(cur), 9, 13, "black", 24)
	uassert.AbortsWithMessage(t, cur, "only the curator can set the notice", func() { SetNotice(cross(cur), "x") })
	uassert.AbortsWithMessage(t, cur, "only the curator can retire the club", func() { SetRetired(cross(cur), true) })

	testing.SetRealm(testing.NewUserRealm(admin))
	SetNotice(cross(cur), "Sente moved to [v2](/r/x/sente/v2).")
	SetRetired(cross(cur), true)
	for _, p := range []string{"", "about", "ladder", "game/" + itoa(id), "puzzle/1", "nope"} {
		mustContain(t, Render(p), p, "> **Notice:** This club is retired", "Sente moved to [v2](/r/x/sente/v2).")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "the club is retired: no new games", func() { OpenChallenge(cross(cur), 9, 13, "black", 24) })
	uassert.AbortsWithMessage(t, cur, "the club is retired: no new games", func() { AcceptChallenge(cross(cur), open) })
	moves(cur, id, "E5") // running games go on
	testing.SetRealm(testing.NewUserRealm(admin))
	SetRetired(cross(cur), false)
	SetNotice(cross(cur), "")
	if strings.Contains(Render(""), "**Notice:**") {
		t.Fatal("the notice must go away")
	}

	found := false
	for i := 0; i < PlayerCount(); i++ {
		found = found || PlayerAt(i) == alice
	}
	uassert.True(t, found)
	p := getPlayer(alice)
	r, w, l, d, s, ok := PlayerStats(alice)
	uassert.True(t, ok)
	uassert.Equal(t, p.rating, r)
	uassert.Equal(t, p.wins, w)
	uassert.Equal(t, p.losses, l)
	uassert.Equal(t, p.draws, d)
	uassert.Equal(t, len(p.solved), s)
	_, _, _, _, _, ok = PlayerStats(testutils.TestAddress("nobody"))
	uassert.False(t, ok)
}

// A timeout before both sides have moved is unrated: accepting a challenge and
// walking away costs nobody rating or a loss.
func TestEarlyTimeoutIsUnrated(cur realm, t *testing.T) {
	stats := func() [6]int {
		a, b := getPlayer(alice), getPlayer(bob)
		return [6]int{a.rating, a.wins, a.losses, b.rating, b.wins, b.losses}
	}
	id := newGame(cur, 1) // black never moves
	start := stats()
	testing.SkipHeights(721)
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimTimeout(cross(cur), id)
	uassert.Equal(t, "W+T", mustGame(id).result)
	uassert.True(t, start == stats())
	mustContain(t, Render("game/"+itoa(id)), "game", "white wins on time (unrated: the game ended before both sides moved)")

	id = newGame(cur, 1)
	moves(cur, id, "E5") // white never moves
	testing.SkipHeights(721)
	testing.SetRealm(testing.NewUserRealm(alice))
	ClaimTimeout(cross(cur), id)
	uassert.Equal(t, "B+T", mustGame(id).result)
	uassert.True(t, start == stats())

	id = newGame(cur, 1)
	moves(cur, id, "E5", "C3") // both moved: rated
	testing.SkipHeights(721)
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimTimeout(cross(cur), id)
	uassert.True(t, getPlayer(bob).rating > start[3])
	uassert.Equal(t, start[4]+1, getPlayer(bob).wins)
}

// The player to move cannot freeze a lost position by never accepting: the
// opponent resumes, captures the dead stone and wins on the board.
func TestResumeLetsTheOpponentCaptureRefusedDeadStones(cur realm, t *testing.T) {
	id := newGame(cur, 24)
	for r := 1; r <= 9; r++ { // black owns columns A-E, white F-J
		n := string(rune('0' + r))
		moves(cur, id, "E"+n, "F"+n)
	}
	moves(cur, id, "pass", "B5", "A1", "pass", "pass") // scoring; white, with a dead stone at B5, is to move
	gm := mustGame(id)
	uassert.Equal(t, int(goban.White), int(gm.g.ToMove()))
	uassert.Equal(t, "W+33.5", gm.g.AreaScore(gm.deadList()).Result()) // what white gets by never accepting
	testing.SetRealm(testing.NewUserRealm(alice))
	ToggleDead(cross(cur), id, "B5")
	AcceptScore(cross(cur), id, gm.rev) // white never accepts
	ResumePlay(cross(cur), id)          // black is not to move, yet may resume
	uassert.Equal(t, int(phasePlay), int(gm.phase))
	uassert.Equal(t, int(goban.White), int(gm.g.ToMove())) // the resumer's opponent moves first
	moves(cur, id, "pass", "A5", "pass", "C5", "pass", "B4", "pass", "B6", "pass", "pass")
	uassert.Equal(t, 1, gm.g.Captures(goban.Black))
	uassert.Equal(t, int(phaseScoring), int(gm.phase))
	testing.SkipHeights(24*720 + 1) // white still never accepts
	ClaimTimeout(cross(cur), id)
	uassert.Equal(t, "B+2.5", gm.result)
	uassert.Equal(t, int(goban.Black), int(gm.winner))
}

// After a resume the resumer's opponent moves first, with a fresh clock. A
// resume on your own turn is recorded as your pass, so the record alternates.
func TestResumerOpponentMovesFirst(cur realm, t *testing.T) {
	id := newGame(cur, 1)
	moves(cur, id, "E5", "C3", "pass", "pass") // black to move
	gm := mustGame(id)
	testing.SkipHeights(360)
	testing.SetRealm(testing.NewUserRealm(alice))
	ResumePlay(cross(cur), id) // black resumes on his own turn
	uassert.Equal(t, int(goban.White), int(gm.g.ToMove()))
	uassert.Equal(t, 5, gm.moves)
	uassert.True(t, gm.g.Moves()[4].Pass && gm.g.Moves()[4].Color == goban.Black)
	uassert.Equal(t, 0, gm.g.ConsecutivePasses())
	uassert.Equal(t, now()+3600, gm.deadline()) // white's clock starts at the resume
	uassert.AbortsWithMessage(t, cur, "it is not your turn", func() { Play(cross(cur), id, "D4") })

	moves(cur, id, "pass", "pass") // scoring again, white to move
	testing.SetRealm(testing.NewUserRealm(alice))
	ResumePlay(cross(cur), id) // black resumes on white's turn: nothing is added
	uassert.Equal(t, int(goban.White), int(gm.g.ToMove()))
	uassert.Equal(t, 7, gm.moves)

	moves(cur, id, "pass", "pass") // scoring, white to move
	gm.moves = maxMoves - 1        // stand-in: a hand-over pass would be move 1,001
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "the game reached the 1000-move cap; mark dead stones and accept the score", func() { ResumePlay(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	ResumePlay(cross(cur), id) // no hand-over needed: white plays move 1,000
	uassert.Equal(t, maxMoves-1, gm.moves)
}
