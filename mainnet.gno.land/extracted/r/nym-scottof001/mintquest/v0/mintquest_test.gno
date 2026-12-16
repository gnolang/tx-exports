package mintquest

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-scottof001/slidepuzzle/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

// reset clears realm state between tests; t.Run does not do it for us.
func reset() {
	launches = avl.Tree{}
	order = nil
	nextTokenID = seqid.ID(0)
}

// launchDefault launches symbol with easy, BFS-solvable puzzles.
func launchDefault(cur realm, symbol string, maxSupply, reward, maxPerAddr, cooldown int64) {
	Launch(cross(cur), "Test "+symbol, symbol, maxSupply, reward, 500, 3, 5, cooldown, maxPerAddr, 0)
}

// solution fetches addr's current challenge and solves it by BFS.
func solution(t *testing.T, symbol string, addr address) (int64, string) {
	t.Helper()
	c := Challenge(symbol, addr)
	l := mustGet(symbol)
	var solves int64
	if m := l.getMiner(addr); m != nil {
		solves = m.solves
	}
	b := l.board(addr, solves, c.Epoch)
	if b.Encode() != c.Tiles {
		t.Fatalf("Challenge tiles %s differ from board %s", c.Tiles, b.Encode())
	}
	moves, ok := solveBFS(b, 12)
	if !ok {
		t.Fatalf("could not solve %s", b.Encode())
	}
	return c.Epoch, moves
}

func TestLaunchValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	cases := []struct {
		name string
		fn   func()
		want string
	}{
		{"zero supply", func() { Launch(cross(cur), "A", "A", 0, 1, 0, 3, 10, 0, 0, 0) }, "maxSupply"},
		{"reward > supply", func() { Launch(cross(cur), "A", "A", 10, 11, 0, 3, 10, 0, 0, 0) }, "rewardPerSolve"},
		{"share > 10%", func() { Launch(cross(cur), "A", "A", 10, 1, 1001, 3, 10, 0, 0, 0) }, "creatorShareBps"},
		{"size 2", func() { Launch(cross(cur), "A", "A", 10, 1, 0, 2, 10, 0, 0, 0) }, "puzzleSize"},
		{"size 5", func() { Launch(cross(cur), "A", "A", 10, 1, 0, 5, 10, 0, 0, 0) }, "puzzleSize"},
		{"depth 4", func() { Launch(cross(cur), "A", "A", 10, 1, 0, 3, 4, 0, 0, 0) }, "puzzleDepth"},
		{"depth 61", func() { Launch(cross(cur), "A", "A", 10, 1, 0, 3, 61, 0, 0, 0) }, "puzzleDepth"},
		{"negative cooldown", func() { Launch(cross(cur), "A", "A", 10, 1, 0, 3, 10, -1, 0, 0) }, "cooldownBlocks"},
		{"cap below reward", func() { Launch(cross(cur), "A", "A", 10, 5, 0, 3, 10, 0, 4, 0) }, "maxPerAddress"},
		{"long delay", func() { Launch(cross(cur), "A", "A", 10, 1, 0, 3, 10, 0, 0, MaxStartDelay+1) }, "startDelayBlocks"},
		{"bad symbol", func() { Launch(cross(cur), "A", "A B", 10, 1, 0, 3, 10, 0, 0, 0) }, "symbol"},
	}
	for _, c := range cases {
		uassert.AbortsContains(t, cur, c.want, c.fn, c.name)
	}
	uassert.Equal(t, 0, LaunchCount())
}

func TestLaunch(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Launch(cross(cur), "Tavern Coin", "TAVERN", 1_000_000, 100, 1000, 3, 20, 10, 5000, 0)

	v := GetLaunch("TAVERN")
	uassert.Equal(t, "Tavern Coin", v.Name)
	uassert.Equal(t, alice.String(), v.Creator)
	uassert.Equal(t, int64(1_000_000*unit), v.MaxSupply)
	uassert.Equal(t, int64(100_000*unit), v.CreatorShare, "10% creator share")
	uassert.Equal(t, int64(100_000*unit), BalanceOf("TAVERN", alice))
	uassert.Equal(t, int64(100*unit), v.Reward)
	uassert.Equal(t, 1, LaunchCount())

	uassert.AbortsContains(t, cur, "already launched", func() {
		Launch(cross(cur), "Again", "TAVERN", 10, 1, 0, 3, 10, 0, 0, 0)
	})
}

func TestSolveMints(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	launchDefault(cur, "PLAY", 1000, 10, 0, 0)

	testing.SetRealm(testing.NewUserRealm(bob))
	before := Challenge("PLAY", bob)
	uassert.True(t, before.CanSolve, before.Reason)
	epoch, moves := solution(t, "PLAY", bob)
	Solve(cross(cur), "PLAY", epoch, moves)

	uassert.Equal(t, int64(10*unit), BalanceOf("PLAY", bob))
	m := GetMiner("PLAY", bob)
	uassert.Equal(t, int64(1), m.Solves)
	uassert.Equal(t, len(moves), m.BestMoves)
	uassert.Equal(t, 1, GetLaunch("PLAY").Miners)
	uassert.Equal(t, 1, len(Leaderboard("PLAY")))
	uassert.Equal(t, 1, len(RecentSolves("PLAY")))

	// The next puzzle is a new one: the solve count is part of the seed.
	after := Challenge("PLAY", bob)
	uassert.NotEqual(t, before.Tiles, after.Tiles)
	// The same moves cannot be replayed for a second mint.
	uassert.AbortsContains(t, cur, "mintquest: slidepuzzle:", func() { Solve(cross(cur), "PLAY", epoch, moves) })
}

func TestSolveRejectsWrongMoves(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	launchDefault(cur, "WRONG", 1000, 10, 0, 0)
	c := Challenge("WRONG", alice)
	before := BalanceOf("WRONG", alice) // creator share only
	uassert.AbortsContains(t, cur, "not solved", func() { Solve(cross(cur), "WRONG", c.Epoch, "") })
	uassert.AbortsContains(t, cur, "unknown move", func() { Solve(cross(cur), "WRONG", c.Epoch, "XYZ") })
	uassert.AbortsContains(t, cur, "too many moves", func() {
		Solve(cross(cur), "WRONG", c.Epoch, strings.Repeat("UD", MaxMoves))
	})
	uassert.Equal(t, before, BalanceOf("WRONG", alice))
	uassert.Equal(t, int64(0), GetMiner("WRONG", alice).Solves)
}

func TestPuzzlesDifferPerAddress(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Launch(cross(cur), "Hard", "HARD", 1000, 10, 0, 4, 40, 0, 0, 0)
	uassert.NotEqual(t, Challenge("HARD", alice).Tiles, Challenge("HARD", bob).Tiles)
	// A puzzle answer computed for one address is useless to another.
	uassert.Equal(t, 16, len(strings.Split(Challenge("HARD", alice).Tiles, ",")))
}

func TestSolveExpiredEpoch(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	launchDefault(cur, "EPOCH", 1000, 10, 0, 0)
	epoch, moves := solution(t, "EPOCH", alice)
	testing.SkipHeights(EpochBlocks * 2)
	uassert.AbortsContains(t, cur, "expired", func() { Solve(cross(cur), "EPOCH", epoch, moves) })
	uassert.AbortsContains(t, cur, "expired", func() { Solve(cross(cur), "EPOCH", epoch+5, moves) })
}

func TestSolveCooldown(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	launchDefault(cur, "COOL", 1000, 10, 0, 20)
	epoch, moves := solution(t, "COOL", alice)
	Solve(cross(cur), "COOL", epoch, moves)

	epoch, moves = solution(t, "COOL", alice)
	uassert.AbortsContains(t, cur, "cooldown", func() { Solve(cross(cur), "COOL", epoch, moves) })
	uassert.False(t, Challenge("COOL", alice).CanSolve)

	testing.SkipHeights(20)
	epoch, moves = solution(t, "COOL", alice)
	Solve(cross(cur), "COOL", epoch, moves)
	uassert.Equal(t, int64(2), GetMiner("COOL", alice).Solves)
}

func TestSolvePerAddressCap(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	launchDefault(cur, "CAP", 1000, 10, 15, 0)
	for i := 0; i < 2; i++ {
		epoch, moves := solution(t, "CAP", alice)
		Solve(cross(cur), "CAP", epoch, moves)
	}
	// Second solve is clamped to the 15 token cap.
	uassert.Equal(t, int64(15*unit), GetMiner("CAP", alice).Minted)
	epoch, moves := solution(t, "CAP", alice)
	uassert.AbortsContains(t, cur, "cap reached", func() { Solve(cross(cur), "CAP", epoch, moves) })
}

func TestSolveClampsToMaxSupply(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	// 25 supply, 5% creator share = 1.25, reward 10: solves give 10, 10, 3.75.
	Launch(cross(cur), "Small", "SMALL", 25, 10, 500, 3, 5, 0, 0, 0)
	for i := 0; i < 3; i++ {
		epoch, moves := solution(t, "SMALL", alice)
		Solve(cross(cur), "SMALL", epoch, moves)
	}
	v := GetLaunch("SMALL")
	uassert.Equal(t, v.MaxSupply, v.Minted)
	uassert.Equal(t, int64(0), v.Remaining)
	uassert.Equal(t, "fully minted", Challenge("SMALL", alice).Reason)
	epoch, moves := solution(t, "SMALL", alice)
	uassert.AbortsContains(t, cur, "fully minted", func() { Solve(cross(cur), "SMALL", epoch, moves) })
}

func TestSolveStartDelay(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Launch(cross(cur), "Later", "LATER", 1000, 10, 0, 3, 5, 0, 0, 50)
	epoch, moves := solution(t, "LATER", alice)
	uassert.AbortsContains(t, cur, "minting opens at block", func() { Solve(cross(cur), "LATER", epoch, moves) })
	testing.SkipHeights(50)
	epoch, moves = solution(t, "LATER", alice)
	Solve(cross(cur), "LATER", epoch, moves)
	uassert.Equal(t, int64(10*unit), BalanceOf("LATER", alice))
}

func TestSolveRejectsRealmCaller(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	launchDefault(cur, "BOT", 1000, 10, 0, 0)
	epoch, moves := solution(t, "BOT", alice)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/farm"))
	uassert.AbortsContains(t, cur, "directly from a wallet", func() { Solve(cross(cur), "BOT", epoch, moves) })
}

func TestTransfer(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Launch(cross(cur), "Gift", "GIFT", 1000, 10, 1000, 3, 5, 0, 0, 0) // alice gets 100
	Transfer(cross(cur), "GIFT", bob, 40*unit)
	uassert.Equal(t, int64(60*unit), BalanceOf("GIFT", alice))
	uassert.Equal(t, int64(40*unit), BalanceOf("GIFT", bob))
}

func TestRender(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No tokens yet"))
	testing.SetRealm(testing.NewUserRealm(alice))
	Launch(cross(cur), "Tavern <b>Coin</b>", "TAVR", 1000, 10, 0, 3, 5, 0, 0, 0)
	epoch, moves := solution(t, "TAVR", alice)
	Solve(cross(cur), "TAVR", epoch, moves)

	home := Render("")
	uassert.True(t, strings.Contains(home, "$TAVR"), home)
	uassert.False(t, strings.Contains(home, "<b>"), "name must be sanitized")
	page := Render("TAVR")
	uassert.True(t, strings.Contains(page, "Leaderboard"), page)
	uassert.True(t, strings.Contains(page, alice.String()), page)
	play := Render("TAVR/play/" + bob.String())
	uassert.True(t, strings.Contains(play, `exec="Solve"`), play)
	uassert.True(t, strings.Contains(play, "value=\""+strconv.FormatInt(Challenge("TAVR", bob).Epoch, 10)+"\""), play)
	uassert.True(t, strings.Contains(Render("NOPE"), "Not found"))
	uassert.True(t, strings.Contains(Render("TAVR/play/notanaddress"), "Invalid address"))
}

func TestAmountFormat(t *testing.T) {
	uassert.Equal(t, "0", amount(0))
	uassert.Equal(t, "1,234.5", amount(1_234_500_000))
	uassert.Equal(t, "0.000001", amount(1))
	uassert.Equal(t, "1,000,000", amount(1_000_000*unit))
	uassert.Equal(t, "12.50%", percent(125, 1000))
	uassert.Equal(t, "0.00%", percent(0, 0))
}

// Max supply is 1e18 base units: ratios must not overflow int64.
func TestRatiosAtMaxSupply(cur realm, t *testing.T) {
	max := MaxWholeSupply * unit
	uassert.Equal(t, "10.00%", percent(max/10, max))
	uassert.Equal(t, "100.00%", percent(max, max))
	uassert.Equal(t, "`"+strings.Repeat("█", 5)+strings.Repeat("░", 5)+"`", progressBar(max/2, max, 10))

	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Launch(cross(cur), "Whale", "WHALE", MaxWholeSupply, 1, 1000, 3, 5, 0, 0, 0)
	uassert.True(t, strings.Contains(Render(""), "10.00%"), Render(""))
	uassert.True(t, strings.Contains(Render("WHALE"), "10.00%"), Render("WHALE"))
}

func solveBFS(start slidepuzzle.Board, maxDepth int) (string, bool) {
	type node struct {
		b     slidepuzzle.Board
		moves string
	}
	seen := map[string]bool{start.Encode(): true}
	queue := []node{{start, ""}}
	for len(queue) > 0 {
		n := queue[0]
		queue = queue[1:]
		if n.b.IsSolved() {
			return n.moves, true
		}
		if len(n.moves) >= maxDepth {
			continue
		}
		for _, m := range []byte{'U', 'D', 'L', 'R'} {
			next, err := n.b.Move(m)
			if err != nil {
				continue
			}
			key := next.Encode()
			if seen[key] {
				continue
			}
			seen[key] = true
			queue = append(queue, node{next, n.moves + string(m)})
		}
	}
	return "", false
}
