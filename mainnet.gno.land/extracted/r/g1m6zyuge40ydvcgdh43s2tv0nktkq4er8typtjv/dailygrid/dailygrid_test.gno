package dailygrid

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
)

// A test-only puzzle (not in the seed book, so its answer leaks nothing).
const (
	tPuzzle = ".4..6./.....5/.34.../..53.2/1.26.4/4....."
	tAnswer = "541263/326415/234156/615342/152634/463521"
	tWrong  = "145263/326415/234156/615342/152634/463521" // keeps givens, full, but repeats in columns
)

var (
	alice = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
	bob   = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	carol = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
)

func setup() {
	book = []entry{{6, tPuzzle}, {6, tPuzzle}, {6, tPuzzle}, {6, tPuzzle}, {6, tPuzzle}, {6, tPuzzle}, {6, tPuzzle}}
	rounds = avl.NewTree()
	players = avl.NewTree()
	testNow = epoch + 3600
}


func TestDigestPinned(cur realm, t *testing.T) {
	setup()
	// printf '%s' 'dailygrid|0|<alice>|<answer>|s1' | sha256sum
	uassert.Equal(t, "b76f75b02655ad4136c3829fbf8ffd954bc634ddfb1b4bf612d415d4d687e55e", Digest(0, alice.String(), tAnswer, "s1"))
	// separators and blanks style do not matter, the canonical grid does
	uassert.Equal(t, Digest(0, alice.String(), tAnswer, "s1"), Digest(0, alice.String(), strings.ReplaceAll(tAnswer, "/", " "), "s1"))
	uassert.NotEqual(t, Digest(0, alice.String(), tAnswer, "s1"), Digest(0, bob.String(), tAnswer, "s1"))
	uassert.NotEqual(t, Digest(0, alice.String(), tAnswer, "s1"), Digest(1, alice.String(), tAnswer, "s1"))
	uassert.PanicsWithMessage(t, cur, "dailygrid: salt must be 1..64 bytes", func() { Digest(0, alice.String(), tAnswer, "") })
	uassert.PanicsWithMessage(t, cur, "dailygrid: salt must be 1..64 bytes", func() { Digest(0, alice.String(), tAnswer, strings.Repeat("x", 65)) })
	uassert.PanicsWithMessage(t, cur, "dailygrid: no such round", func() { Digest(99, alice.String(), tAnswer, "s1") })
}

func TestCommitRevealCorrect(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), Digest(0, alice.String(), tAnswer, "s1"))
	uassert.AbortsWithMessage(t, cur, "dailygrid: round still open, reveal from 2026-12-09 00:00 UTC", func() {
		Reveal(cross(cur), 0, tAnswer, "s1")
	})
	testNow = roundEnd(0) + 10
	out := Reveal(cross(cur), 0, tAnswer, "s1")
	uassert.True(t, strings.HasPrefix(out, "correct: round 0 solved, committed 1h 00m"), out)
	s, w, c, b := Stats(alice.String())
	uassert.Equal(t, 1, s)
	uassert.Equal(t, 0, w)
	uassert.Equal(t, 1, c)
	uassert.Equal(t, 1, b)
	uassert.AbortsWithMessage(t, cur, "dailygrid: already revealed", func() {
		Reveal(cross(cur), 0, tAnswer, "s1")
	})
}

func TestRevealMismatchIsRetryable(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), Digest(0, alice.String(), tAnswer, "right"))
	testNow = roundEnd(0) + 1
	uassert.AbortsWithMessage(t, cur, "dailygrid: answer and salt do not match your commitment", func() {
		Reveal(cross(cur), 0, tAnswer, "wrong")
	})
	out := Reveal(cross(cur), 0, tAnswer, "right")
	uassert.True(t, strings.HasPrefix(out, "correct"), out)
}

func TestRevealWrongGridIsFinal(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), Digest(0, alice.String(), tWrong, "s"))
	testNow = roundEnd(0) + 1
	out := Reveal(cross(cur), 0, tWrong, "s")
	uassert.True(t, strings.HasPrefix(out, "revealed: wrong"), out)
	s, w, _, _ := Stats(alice.String())
	uassert.Equal(t, 0, s)
	uassert.Equal(t, 1, w)
	uassert.Equal(t, 1, getRound(0).wrong)
	uassert.AbortsWithMessage(t, cur, "dailygrid: already revealed", func() {
		Reveal(cross(cur), 0, tAnswer, "s")
	})
}

func TestCopiedCommitDoesNotReveal(cur realm, t *testing.T) {
	setup()
	h := Digest(0, alice.String(), tAnswer, "s1")
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), h)
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), h) // bob copies alice's public hash
	testNow = roundEnd(0) + 1
	uassert.AbortsWithMessage(t, cur, "dailygrid: answer and salt do not match your commitment", func() {
		Reveal(cross(cur), 0, tAnswer, "s1") // even with alice's revealed answer and salt
	})
}

func TestCommitRules(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(author))
	uassert.AbortsWithMessage(t, cur, "dailygrid: the puzzle author cannot play", func() {
		Commit(cross(cur), Digest(0, author.String(), tAnswer, "s"))
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "dailygrid: hash must be 64 lowercase hex characters (see Digest)", func() {
		Commit(cross(cur), strings.ToUpper(Digest(0, alice.String(), tAnswer, "s")))
	})
	uassert.AbortsWithMessage(t, cur, "dailygrid: hash must be 64 lowercase hex characters (see Digest)", func() {
		Commit(cross(cur), Digest(0, alice.String(), tAnswer, "s")[:63])
	})
	testNow = epoch - 1
	uassert.AbortsWithMessage(t, cur, "dailygrid: no puzzle is open right now", func() {
		Commit(cross(cur), Digest(0, alice.String(), tAnswer, "s"))
	})
	testNow = roundStart(len(book))
	uassert.AbortsWithMessage(t, cur, "dailygrid: no puzzle is open right now", func() {
		Commit(cross(cur), Digest(0, alice.String(), tAnswer, "s"))
	})
	// a commit always lands in the round open now
	testNow = roundStart(1) + 5
	Commit(cross(cur), Digest(1, alice.String(), tAnswer, "s"))
	uassert.Equal(t, 0, commitCount(0))
	uassert.Equal(t, 1, commitCount(1))
}

func TestRevealWindowAndMissingCommit(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), Digest(0, alice.String(), tAnswer, "s"))
	testNow = roundEnd(0) + revealWindow
	uassert.AbortsWithMessage(t, cur, "dailygrid: reveal window closed", func() {
		Reveal(cross(cur), 0, tAnswer, "s")
	})
	testNow = roundEnd(0) + revealWindow - 1
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "dailygrid: no commitment from you for this round", func() {
		Reveal(cross(cur), 0, tAnswer, "s")
	})
	uassert.AbortsWithMessage(t, cur, "dailygrid: no commitment from you for this round", func() {
		Reveal(cross(cur), 1, tAnswer, "s") // round 1 has no record at all
	})
	uassert.AbortsWithMessage(t, cur, "dailygrid: no such round", func() {
		Reveal(cross(cur), 99, tAnswer, "s")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	out := Reveal(cross(cur), 0, tAnswer, "s")
	uassert.True(t, strings.HasPrefix(out, "correct"), out)
}

func TestRankByCommitTime(cur realm, t *testing.T) {
	setup()
	testNow = roundStart(0) + 7200
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), Digest(0, alice.String(), tAnswer, "a"))
	testNow = roundStart(0) + 1800
	testing.SetRealm(testing.NewUserRealm(carol))
	Commit(cross(cur), Digest(0, carol.String(), tAnswer, "c"))
	testNow = roundStart(0) + 3600
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), Digest(0, bob.String(), tAnswer, "b"))
	testNow = roundStart(0) + 9000
	testing.SetRealm(testing.NewUserRealm(carol))
	Commit(cross(cur), Digest(0, carol.String(), tAnswer, "c2")) // re-commit moves carol to the back
	testNow = roundEnd(0) + 60
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), 0, tAnswer, "a")
	testing.SetRealm(testing.NewUserRealm(carol))
	Reveal(cross(cur), 0, tAnswer, "c2")
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), 0, tAnswer, "b")
	order := sortedSolves(getRound(0).solves)
	uassert.Equal(t, 3, len(order))
	uassert.Equal(t, bob.String(), order[0].Player.String())
	uassert.Equal(t, alice.String(), order[1].Player.String())
	uassert.Equal(t, carol.String(), order[2].Player.String())
	page := Render("round/0")
	ib, ia, ic := strings.Index(page, short(bob)), strings.Index(page, short(alice)), strings.Index(page, short(carol))
	uassert.True(t, ib > 0 && ib < ia && ia < ic, page)
}

func solveRound(cur realm, a address, k int, salt string) {
	testNow = roundStart(k) + 600
	testing.SetRealm(testing.NewUserRealm(a))
	Commit(cross(cur), Digest(k, a.String(), tAnswer, salt))
	testNow = roundEnd(k) + 1
	Reveal(cross(cur), k, tAnswer, salt)
}

func TestStreaks(cur realm, t *testing.T) {
	setup()
	solveRound(cur, alice, 0, "x")
	solveRound(cur, alice, 1, "x")
	solveRound(cur, alice, 3, "x")
	testNow = roundStart(4) + 1
	s, _, c, b := Stats(alice.String())
	uassert.Equal(t, 3, s)
	uassert.Equal(t, 1, c)
	uassert.Equal(t, 2, b)
	testNow = roundStart(5) + 1 // round 3 is still the day before yesterday: alive
	_, _, c, _ = Stats(alice.String())
	uassert.Equal(t, 1, c)
	testNow = roundStart(6) + 1
	_, _, c, b = Stats(alice.String())
	uassert.Equal(t, 0, c)
	uassert.Equal(t, 2, b)
	// a late reveal of an older round joins the runs
	solveRound(cur, alice, 2, "y")
	_, _, _, b = Stats(alice.String())
	uassert.Equal(t, 4, b)
}

func TestLeaderboard(cur realm, t *testing.T) {
	setup()
	solveRound(cur, alice, 0, "x")
	solveRound(cur, bob, 0, "x")
	solveRound(cur, bob, 1, "x")
	top := topPlayers(10)
	uassert.Equal(t, 2, len(top))
	uassert.Equal(t, bob.String(), top[0].addr)
	uassert.Equal(t, 2, top[0].solved)
	uassert.Equal(t, alice.String(), top[1].addr)
	uassert.Equal(t, 1, len(topPlayers(1)))
	uassert.Equal(t, bob.String(), topPlayers(1)[0].addr)
}

func TestAddPuzzle(cur realm, t *testing.T) {
	setup()
	n := len(book)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "dailygrid: author only", func() { AddPuzzle(cross(cur), 6, tPuzzle) })
	testing.SetRealm(testing.NewUserRealm(author))
	uassert.AbortsWithMessage(t, cur, "gridcheck: a digit repeats in a row, column or box", func() {
		AddPuzzle(cross(cur), 6, "44..6./.....5/.34.../..53.2/1.26.4/4.....")
	})
	uassert.AbortsWithMessage(t, cur, "dailygrid: too few givens", func() {
		AddPuzzle(cross(cur), 6, "......../......"[:0]+"1...../....../....../....../....../......")
	})
	uassert.AbortsWithMessage(t, cur, "gridcheck: wrong number of cells", func() { AddPuzzle(cross(cur), 6, "123") })
	uassert.Equal(t, n, AddPuzzle(cross(cur), 6, tPuzzle))
	uassert.Equal(t, n+1, len(book))
}

func TestVerify(t *testing.T) {
	setup()
	uassert.Equal(t, "correct", Verify(0, tAnswer))
	uassert.Equal(t, "gridcheck: a digit repeats in a row, column or box", Verify(0, tWrong))
	uassert.Equal(t, "gridcheck: answer has blank cells", Verify(0, tPuzzle))
	uassert.Equal(t, "no such round", Verify(-1, tAnswer))
}

func TestRender(cur realm, t *testing.T) {
	setup()
	solveRound(cur, alice, 0, "x")
	testNow = roundStart(1) + 3600
	h := Render("")
	for _, want := range []string{"# Daily Grid", "## Round 1 · 6x6 · 13 givens", "+-------+-------+", "| . 4 . | . 6 . |", "Commits close 2026-12-10 00:00 UTC (in 23h 00m)", "Commit", "Reveal", "round 0", "## Leaderboard", short(alice)} {
		uassert.True(t, strings.Contains(h, want), "home lacks "+want)
	}
	uassert.True(t, strings.Contains(Render("round/0"), "Commits: 1 · correct reveals: 1 · wrong reveals: 0"))
	uassert.True(t, strings.Contains(Render("player/"+alice.String()), "Solved: 1 · wrong: 0"))
	uassert.True(t, strings.Contains(Render("player/"+bob.String()), "No reveals yet."))
	uassert.True(t, strings.HasPrefix(Render("nope"), "# Not found"))
	uassert.True(t, strings.HasPrefix(Render("round/x"), "# Not found"))
	uassert.True(t, strings.HasPrefix(Render("round/99"), "# Not found"))
	testNow = epoch - 10
	uassert.True(t, strings.Contains(Render(""), "No puzzle is open right now"))
}

func TestSeedBook(t *testing.T) {
	uassert.Equal(t, 24, len(seedBook))
	for i, e := range seedBook {
		book = []entry{e}
		p, ok := puzzleFor(0)
		uassert.True(t, ok, "seed puzzle does not parse")
		uassert.Equal(t, e.Givens, p.String())
		uassert.True(t, p.Givens() >= minGivens(e.Size))
		uassert.Equal(t, "gridcheck: answer has blank cells", Verify(0, e.Givens))
		_ = i
	}
}
