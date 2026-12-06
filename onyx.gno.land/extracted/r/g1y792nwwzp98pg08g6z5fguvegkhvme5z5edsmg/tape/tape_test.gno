package tape

import (
	"strconv"
	"strings"
	"testing"

	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetTestState() {
	commits = avl.Tree{}
	nextCommit = 0
}

// commitAs commits a hash as addr. SetRealm is called in the
// same function as the cross(cur) call, as required.
func commitAs(cur realm, addr address, hash string) int64 {
	testing.SetRealm(testing.NewUserRealm(addr))
	return Commit(cross(cur), hash)
}

// revealAs reveals a trade as addr.
func revealAs(cur realm, addr address, id int64, pair, direction string, entry, sl, tp int64, salt string, exit int64) int64 {
	testing.SetRealm(testing.NewUserRealm(addr))
	return Reveal(cross(cur), id, pair, direction, entry, sl, tp, salt, exit)
}

// setCommitHeight rewinds a stored commit's height, so tests can
// reveal without waiting for 10 blocks to pass on the chain.
func setCommitHeight(id, height int64) {
	t := getTrade(id)
	t.CommitHeight = height
	saveTrade(t)
}

// tradeAs commits and reveals one full trade as addr, returning
// its ID. Prices are raw integers here (the realm does not care
// about the 1e6 scale); the demo uses realistic scaled prices.
func tradeAs(cur realm, addr address, pair, direction string, entry, sl, tp int64, salt string, exit int64) int64 {
	id := commitAs(cur, addr, commitHash(pair, direction, entry, sl, tp, salt))
	setCommitHeight(id, runtime.ChainHeight()-20)
	revealAs(cur, addr, id, pair, direction, entry, sl, tp, salt, exit)
	return id
}

func isASCII(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] >= 128 {
			return false
		}
	}
	return true
}

func TestCommitGuards(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsContains(t, cur, "64-character hex sha256", func() {
		Commit(cross(cur), "")
	})
	uassert.AbortsContains(t, cur, "64-character hex sha256", func() {
		Commit(cross(cur), "abc123")
	})
	uassert.AbortsContains(t, cur, "64-character hex sha256", func() {
		Commit(cross(cur), "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz")
	})
}

func TestCommitStores(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	hash := commitHash("BTCUSDT", "long", 100, 90, 110, "salt-1")
	id := commitAs(cur, alice, hash)
	uassert.Equal(t, int64(1), id)
	uassert.Equal(t, int64(1), CommitCount())

	tr := getTrade(id)
	uassert.Equal(t, alice, tr.Trader)
	uassert.Equal(t, hash, tr.CommitHash)
	uassert.Equal(t, runtime.ChainHeight(), tr.CommitHeight)
	uassert.False(t, tr.Revealed)
	uassert.Equal(t, "", tr.Pair)
	uassert.Equal(t, "", tr.Direction)
	uassert.False(t, VerifyTrade(id))

	// An unrevealed trade's receipt shows no setup.
	gt := GetTrade(id)
	uassert.True(t, strings.Contains(gt, "commitHash|"+hash))
	uassert.True(t, strings.Contains(gt, "revealed|false"))
	uassert.False(t, strings.Contains(gt, "pair|"))
}

func TestRevealLongWin(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	// Long, entry 100, SL 90, TP 110, exit at TP: risk 10, reward 10 -> 1.00R.
	id := commitAs(cur, alice, commitHash("BTCUSDT", "long", 100, 90, 110, "salt-1"))
	setCommitHeight(id, runtime.ChainHeight()-20)
	rbp := revealAs(cur, alice, id, "BTCUSDT", "long", 100, 90, 110, "salt-1", 110)
	uassert.Equal(t, int64(10000), rbp)

	tr := getTrade(id)
	uassert.True(t, tr.Revealed)
	uassert.Equal(t, "win", tr.Result)
	uassert.Equal(t, int64(10000), tr.Rbp)
	uassert.Equal(t, int64(110), tr.ExitPrice)
	uassert.True(t, VerifyTrade(id))
	uassert.True(t, strings.Contains(GetTrade(id), "result|win"))
	uassert.True(t, strings.Contains(GetTrade(id), "rbp|10000"))
}

func TestRevealLongLoss(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	// Long, exit 95: reward -5, risk 10 -> -0.50R.
	id := tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "salt-1", 95)
	tr := getTrade(id)
	uassert.Equal(t, int64(-5000), tr.Rbp)
	uassert.Equal(t, "loss", tr.Result)
}

func TestRevealShortWin(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	// Short, entry 100, SL 110, TP 90, exit at TP: risk 10, reward 10 -> 1.00R.
	id := tradeAs(cur, alice, "ETHUSDT", "short", 100, 110, 90, "salt-1", 90)
	tr := getTrade(id)
	uassert.Equal(t, int64(10000), tr.Rbp)
	uassert.Equal(t, "win", tr.Result)
}

func TestRevealShortLoss(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	// Short, exit 105: reward -5, risk 10 -> -0.50R.
	id := tradeAs(cur, alice, "ETHUSDT", "short", 100, 110, 90, "salt-1", 105)
	tr := getTrade(id)
	uassert.Equal(t, int64(-5000), tr.Rbp)
	uassert.Equal(t, "loss", tr.Result)
}

func TestRevealBreakeven(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	// Exit exactly at entry: 0R, breakeven.
	id := tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "salt-1", 100)
	tr := getTrade(id)
	uassert.Equal(t, int64(0), tr.Rbp)
	uassert.Equal(t, "breakeven", tr.Result)
}

func TestRMath(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	// Partial win: risk 20, reward 10 -> 0.50R.
	id := tradeAs(cur, alice, "BTCUSDT", "long", 100, 80, 120, "salt-1", 110)
	uassert.Equal(t, int64(5000), getTrade(id).Rbp)
	// Loss beyond -1R: reward -30, risk 20 -> -1.50R.
	id2 := tradeAs(cur, alice, "BTCUSDT", "long", 100, 80, 120, "salt-2", 70)
	uassert.Equal(t, int64(-15000), getTrade(id2).Rbp)
	// Short partial: risk 20, reward 5 -> 0.25R.
	id3 := tradeAs(cur, alice, "ETHUSDT", "short", 100, 120, 80, "salt-3", 95)
	uassert.Equal(t, int64(2500), getTrade(id3).Rbp)

	uassert.Equal(t, "1.50R", formatR(15000))
	uassert.Equal(t, "-0.50R", formatR(-5000))
	uassert.Equal(t, "0.00R", formatR(0))
	uassert.Equal(t, "1.05R", formatR(10500))
	uassert.Equal(t, "97450.500000", formatPrice(97450500000))
	uassert.Equal(t, "0.000000", formatPrice(0))
	uassert.Equal(t, "0.000005", formatPrice(5))
}

func TestWrongSaltReveal(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	id := commitAs(cur, alice, commitHash("BTCUSDT", "long", 100, 90, 110, "salt-1"))
	setCommitHeight(id, runtime.ChainHeight()-20)

	// Right setup, wrong salt.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "reveal does not match the commit", func() {
		Reveal(cross(cur), id, "BTCUSDT", "long", 100, 90, 110, "wrong-salt", 110)
	})
	// Wrong entry, right salt.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "reveal does not match the commit", func() {
		Reveal(cross(cur), id, "BTCUSDT", "long", 101, 90, 110, "salt-1", 110)
	})
	// The commit is still unrevealed after both failures.
	uassert.False(t, getTrade(id).Revealed)
}

func TestDoubleReveal(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	id := tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "salt-1", 110)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "already been revealed", func() {
		Reveal(cross(cur), id, "BTCUSDT", "long", 100, 90, 110, "salt-1", 110)
	})
}

func TestRevealByNonCommitter(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	id := commitAs(cur, alice, commitHash("BTCUSDT", "long", 100, 90, 110, "salt-1"))
	setCommitHeight(id, runtime.ChainHeight()-20)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only the trader who committed", func() {
		Reveal(cross(cur), id, "BTCUSDT", "long", 100, 90, 110, "salt-1", 110)
	})
}

func TestRevealTooEarly(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	id := commitAs(cur, alice, commitHash("BTCUSDT", "long", 100, 90, 110, "salt-1"))

	// No blocks have passed: the reveal must wait 10 blocks.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "reveal is too early", func() {
		Reveal(cross(cur), id, "BTCUSDT", "long", 100, 90, 110, "salt-1", 110)
	})

	// 9 blocks later is still too early (needs height > commit + 10).
	setCommitHeight(id, runtime.ChainHeight()-9)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "reveal is too early", func() {
		Reveal(cross(cur), id, "BTCUSDT", "long", 100, 90, 110, "salt-1", 110)
	})

	// 11 blocks later it goes through.
	setCommitHeight(id, runtime.ChainHeight()-11)
	rbp := revealAs(cur, alice, id, "BTCUSDT", "long", 100, 90, 110, "salt-1", 110)
	uassert.Equal(t, int64(10000), rbp)
}

func TestRevealGuards(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	id := commitAs(cur, alice, commitHash("BTCUSDT", "long", 100, 90, 110, "salt-1"))
	setCommitHeight(id, runtime.ChainHeight()-20)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "direction must be", func() {
		Reveal(cross(cur), id, "BTCUSDT", "sideways", 100, 90, 110, "salt-1", 110)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "stop loss must be below entry", func() {
		Reveal(cross(cur), id, "BTCUSDT", "long", 100, 100, 110, "salt-1", 110)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "take profit must be above entry", func() {
		Reveal(cross(cur), id, "BTCUSDT", "long", 100, 90, 100, "salt-1", 110)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "pair must not be empty", func() {
		Reveal(cross(cur), id, "", "long", 100, 90, 110, "salt-1", 110)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "exit price must be positive", func() {
		Reveal(cross(cur), id, "BTCUSDT", "long", 100, 90, 110, "salt-1", 0)
	})
	// Unknown trade id.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "no trade with that id", func() {
		Reveal(cross(cur), 99, "BTCUSDT", "long", 100, 90, 110, "salt-1", 110)
	})
}

func TestTraderStats(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	// 2 wins (1.00R each), 1 loss (-0.50R), 1 unrevealed commit.
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "s1", 110)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "s2", 110)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "s3", 95)
	commitAs(cur, alice, commitHash("BTCUSDT", "long", 100, 90, 110, "s4"))

	s := computeTraderStats(alice)
	uassert.Equal(t, int64(4), s.Commits)
	uassert.Equal(t, int64(3), s.Reveals)
	uassert.Equal(t, int64(75), s.RevealRatioPct())
	uassert.Equal(t, int64(2), s.Wins)
	uassert.Equal(t, int64(1), s.Losses)
	uassert.Equal(t, int64(0), s.Breakeven)
	uassert.Equal(t, int64(66), s.WinRatePct())
	uassert.Equal(t, int64(15000), s.TotalRbp)
	uassert.Equal(t, int64(5000), s.AvgRbp())
	uassert.Equal(t, int64(10000), s.BestRbp)
	uassert.Equal(t, int64(-5000), s.WorstRbp)
	// Newest revealed trade is the loss: streak -1.
	uassert.Equal(t, int64(-1), s.Streak)

	gt := GetTrader(alice)
	uassert.Equal(t, string(alice)+"|4|3|75|2|1|0|66|15000|5000|10000|-5000|-1", gt)
}

func TestGhostedCommits(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	// Alice: one revealed trade, two ghosts.
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a1", 110)
	g1 := commitAs(cur, alice, commitHash("BTCUSDT", "long", 100, 90, 110, "a2"))
	g2 := commitAs(cur, alice, commitHash("ETHUSDT", "short", 100, 110, 90, "a3"))
	// Bob: one ghost of his own.
	gb := commitAs(cur, bob, commitHash("SOLUSDT", "long", 50, 45, 60, "b1"))

	ghosts := GhostedCommits(alice)
	lines := strings.Split(ghosts, "\n")
	uassert.Equal(t, 2, len(lines))
	// Newest first: g2 before g1.
	uassert.True(t, strings.HasPrefix(lines[0], strconv.FormatInt(g2, 10)+"|"))
	uassert.True(t, strings.HasPrefix(lines[1], strconv.FormatInt(g1, 10)+"|"))
	// No setup anywhere in the ghosted output: no pair, no
	// direction, no salt.
	uassert.False(t, strings.Contains(ghosts, "BTCUSDT"))
	uassert.False(t, strings.Contains(ghosts, "ETHUSDT"))
	uassert.False(t, strings.Contains(ghosts, "a2"))
	uassert.False(t, strings.Contains(ghosts, "a3"))
	uassert.False(t, strings.Contains(ghosts, "long"))
	uassert.False(t, strings.Contains(ghosts, "short"))

	// Bob sees only his own ghost, not Alice's.
	bghosts := GhostedCommits(bob)
	uassert.Equal(t, 1, len(strings.Split(bghosts, "\n")))
	uassert.True(t, strings.HasPrefix(bghosts, strconv.FormatInt(gb, 10)+"|"))
	uassert.False(t, strings.Contains(bghosts, strconv.FormatInt(g1, 10)+"|"))

	// Nobody: empty.
	uassert.Equal(t, "", GhostedCommits(testutils.TestAddress("nobody")))

	// Reveal one of Alice's ghosts: it leaves the list.
	setCommitHeight(g1, runtime.ChainHeight()-20)
	revealAs(cur, alice, g1, "BTCUSDT", "long", 100, 90, 110, "a2", 110)
	ghosts = GhostedCommits(alice)
	uassert.Equal(t, 1, len(strings.Split(ghosts, "\n")))
	uassert.True(t, strings.HasPrefix(ghosts, strconv.FormatInt(g2, 10)+"|"))

	// Reveal the last ghost: empty.
	setCommitHeight(g2, runtime.ChainHeight()-20)
	revealAs(cur, alice, g2, "ETHUSDT", "short", 100, 110, 90, "a3", 90)
	uassert.Equal(t, "", GhostedCommits(alice))
}

func TestTypedGetters(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	// 2 wins (1.00R each), 1 loss (-0.50R), 1 unrevealed commit.
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "s1", 110)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "s2", 110)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "s3", 95)
	commitAs(cur, alice, commitHash("BTCUSDT", "long", 100, 90, 110, "s4"))

	s := GetTraderStats(alice)
	uassert.Equal(t, alice, s.Trader)
	uassert.Equal(t, int64(4), s.Commits)
	uassert.Equal(t, int64(3), s.Reveals)
	uassert.Equal(t, int64(2), s.Wins)
	uassert.Equal(t, int64(1), s.Losses)
	uassert.Equal(t, int64(0), s.Breakeven)
	uassert.Equal(t, int64(15000), s.TotalRbp)
	uassert.Equal(t, int64(5000), s.AvgRbp())
	uassert.Equal(t, int64(10000), s.BestRbp)
	uassert.Equal(t, int64(-5000), s.WorstRbp)
	uassert.Equal(t, int64(66), s.WinRatePct())
	uassert.Equal(t, int64(75), s.RevealRatioPct())
	uassert.Equal(t, int64(-1), s.Streak)

	// The typed numbers must match the string getter exactly.
	uassert.Equal(t, string(alice)+"|4|3|75|2|1|0|66|15000|5000|10000|-5000|-1", GetTrader(alice))

	// Unknown trader: zero stats, no panic.
	z := GetTraderStats(testutils.TestAddress("nobody"))
	uassert.Equal(t, int64(0), z.Commits)
	uassert.Equal(t, int64(0), z.Reveals)
	uassert.Equal(t, int64(0), z.TotalRbp)
	uassert.Equal(t, int64(0), z.WinRatePct())
	uassert.Equal(t, int64(0), z.RevealRatioPct())
}

func TestStreak(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	// Alice, oldest to newest: win, win, loss, loss -> streak -2.
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a1", 110)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a2", 110)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a3", 95)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a4", 95)
	uassert.Equal(t, int64(-2), computeTraderStats(alice).Streak)

	// Bob, oldest to newest: loss, win, win -> streak +2.
	tradeAs(cur, bob, "BTCUSDT", "long", 100, 90, 110, "b1", 95)
	tradeAs(cur, bob, "BTCUSDT", "long", 100, 90, 110, "b2", 110)
	tradeAs(cur, bob, "BTCUSDT", "long", 100, 90, 110, "b3", 110)
	uassert.Equal(t, int64(2), computeTraderStats(bob).Streak)

	// A breakeven newest trade resets the streak to 0.
	tradeAs(cur, bob, "BTCUSDT", "long", 100, 90, 110, "b4", 100)
	uassert.Equal(t, int64(0), computeTraderStats(bob).Streak)
	uassert.Equal(t, "+2", formatStreak(2))
	uassert.Equal(t, "-2", formatStreak(-2))
	uassert.Equal(t, "0", formatStreak(0))
}

func TestStreakRevealOrder(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	// Alice: commit 1 then 2; reveal 2 FIRST as win, then 1 as loss.
	// Newest result is the loss -> streak must be -1 (commit-ID order gave +1).
	a1 := commitAs(cur, alice, commitHash("BTCUSDT", "long", 100, 90, 110, "a1"))
	a2 := commitAs(cur, alice, commitHash("BTCUSDT", "long", 100, 90, 110, "a2"))
	testing.SkipHeights(11)
	revealAs(cur, alice, a2, "BTCUSDT", "long", 100, 90, 110, "a2", 110) // win
	testing.SkipHeights(1)
	revealAs(cur, alice, a1, "BTCUSDT", "long", 100, 90, 110, "a1", 95) // loss
	uassert.Equal(t, int64(-1), computeTraderStats(alice).Streak)

	// Bob (reverse): commit 1 then 2; reveal 2 FIRST as loss, then 1 as win.
	// Newest result is the win -> streak must be +1 (commit-ID order gave -1).
	b1 := commitAs(cur, bob, commitHash("BTCUSDT", "long", 100, 90, 110, "b1"))
	b2 := commitAs(cur, bob, commitHash("BTCUSDT", "long", 100, 90, 110, "b2"))
	testing.SkipHeights(11)
	revealAs(cur, bob, b2, "BTCUSDT", "long", 100, 90, 110, "b2", 95) // loss
	testing.SkipHeights(1)
	revealAs(cur, bob, b1, "BTCUSDT", "long", 100, 90, 110, "b1", 110) // win
	uassert.Equal(t, int64(1), computeTraderStats(bob).Streak)

	// Carol: commit 1, 2, 3; reveal 3 as loss, then 2 as win, then 1 as win -> streak +2.
	c1 := commitAs(cur, carol, commitHash("BTCUSDT", "long", 100, 90, 110, "c1"))
	c2 := commitAs(cur, carol, commitHash("BTCUSDT", "long", 100, 90, 110, "c2"))
	c3 := commitAs(cur, carol, commitHash("BTCUSDT", "long", 100, 90, 110, "c3"))
	testing.SkipHeights(11)
	revealAs(cur, carol, c3, "BTCUSDT", "long", 100, 90, 110, "c3", 95) // loss
	testing.SkipHeights(1)
	revealAs(cur, carol, c2, "BTCUSDT", "long", 100, 90, 110, "c2", 110) // win
	testing.SkipHeights(1)
	revealAs(cur, carol, c1, "BTCUSDT", "long", 100, 90, 110, "c1", 110) // win
	uassert.Equal(t, int64(2), computeTraderStats(carol).Streak)
}

func TestLeaderboard(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	// Alice: 5 reveals, 3 wins (+1.00R each), 2 losses (-0.50R each) -> +2.00R.
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a1", 110)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a2", 110)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a3", 110)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a4", 95)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a5", 95)
	// Bob: only 4 reveals -> does not qualify (min 5).
	tradeAs(cur, bob, "BTCUSDT", "long", 100, 90, 110, "b1", 110)
	tradeAs(cur, bob, "BTCUSDT", "long", 100, 90, 110, "b2", 110)
	tradeAs(cur, bob, "BTCUSDT", "long", 100, 90, 110, "b3", 110)
	tradeAs(cur, bob, "BTCUSDT", "long", 100, 90, 110, "b4", 110)
	// Carol: 5 reveals, all wins -> +5.00R, tops the board.
	tradeAs(cur, carol, "BTCUSDT", "long", 100, 90, 110, "c1", 110)
	tradeAs(cur, carol, "BTCUSDT", "long", 100, 90, 110, "c2", 110)
	tradeAs(cur, carol, "BTCUSDT", "long", 100, 90, 110, "c3", 110)
	tradeAs(cur, carol, "BTCUSDT", "long", 100, 90, 110, "c4", 110)
	tradeAs(cur, carol, "BTCUSDT", "long", 100, 90, 110, "c5", 110)

	lb := Leaderboard()
	lines := strings.Split(lb, "\n")
	uassert.Equal(t, 2, len(lines))
	uassert.True(t, strings.Contains(lines[0], "1|"+string(carol)+"|50000|5|0|100|5"))
	uassert.True(t, strings.Contains(lines[1], "2|"+string(alice)+"|20000|3|2|60|5"))
	uassert.False(t, strings.Contains(lb, string(bob)))
}

func TestVerifyTrade(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	id := commitAs(cur, alice, commitHash("BTCUSDT", "long", 100, 90, 110, "salt-1"))
	uassert.False(t, VerifyTrade(id))
	uassert.False(t, VerifyTrade(99))
	setCommitHeight(id, runtime.ChainHeight()-20)
	revealAs(cur, alice, id, "BTCUSDT", "long", 100, 90, 110, "salt-1", 110)
	uassert.True(t, VerifyTrade(id))
}

func TestRecentTrades(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a1", 110)
	tradeAs(cur, bob, "ETHUSDT", "short", 100, 110, 90, "b1", 90)
	commitAs(cur, alice, commitHash("BTCUSDT", "long", 100, 90, 110, "a2"))

	// Newest first, unrevealed commits excluded.
	recent := RecentTrades(10)
	lines := strings.Split(recent, "\n")
	uassert.Equal(t, 2, len(lines))
	uassert.True(t, strings.Contains(lines[0], "2|"+string(bob)+"|ETHUSDT|short|100|90|10000|win|"))
	uassert.True(t, strings.Contains(lines[1], "1|"+string(alice)+"|BTCUSDT|long|100|110|10000|win|"))

	// Trader history is per-trader, newest first.
	hist := TraderHistory(alice)
	uassert.Equal(t, 1, len(strings.Split(hist, "\n")))
	uassert.True(t, strings.Contains(hist, "1|"+string(alice)+"|BTCUSDT|long|"))
	uassert.Equal(t, "", TraderHistory(testutils.TestAddress("nobody")))
}

func TestRenderASCII(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	// Alice: 5 reveals so she qualifies for the leaderboard.
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a1", 110)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a2", 110)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a3", 110)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a4", 95)
	tradeAs(cur, alice, "BTCUSDT", "long", 100, 90, 110, "a5", 95)
	// Bob: one revealed loss and one sealed commit.
	tradeAs(cur, bob, "ETHUSDT", "short", 100, 110, 90, "b1", 105)
	sealed := commitAs(cur, bob, commitHash("SOLUSDT", "long", 50, 45, 60, "b2"))

	pages := []string{
		Render(""),
		Render("trader/" + string(alice)),
		Render("trader/" + string(bob)),
		Render("trade/1"),
		Render("trade/" + strconv.FormatInt(sealed, 10)),
		Render("unknown/page"),
	}
	for _, p := range pages {
		uassert.True(t, isASCII(p))
	}
	uassert.True(t, strings.Contains(pages[0], "Tape"))
	uassert.True(t, strings.Contains(pages[0], "Leaderboard"))
	uassert.True(t, strings.Contains(pages[1], "Win rate: 60%"))
	uassert.True(t, strings.Contains(pages[1], "Total R: 2.00R"))
	uassert.True(t, strings.Contains(pages[1], "Commit-to-reveal ratio: 5/5 (100%)"))
	uassert.True(t, strings.Contains(pages[1], "None - every commit was revealed."))
	uassert.True(t, strings.Contains(pages[2], "Commit-to-reveal ratio: 1/2 (50%)"))
	// Bob's page lists the ghosted commit (ID, height, hash) but
	// never the sealed setup: no pair anywhere on the page.
	uassert.True(t, strings.Contains(pages[2], "Ghosted calls"))
	uassert.True(t, strings.Contains(pages[2], commitHash("SOLUSDT", "long", 50, 45, 60, "b2")))
	uassert.False(t, strings.Contains(pages[2], "SOLUSDT"))
	uassert.True(t, strings.Contains(pages[3], "[REVEALED]"))
	uassert.True(t, strings.Contains(pages[3], "[VERIFIED]"))
	uassert.True(t, strings.Contains(pages[4], "[COMMITTED, NOT REVEALED]"))
	uassert.True(t, strings.Contains(pages[4], "the setup is still sealed"))
}
