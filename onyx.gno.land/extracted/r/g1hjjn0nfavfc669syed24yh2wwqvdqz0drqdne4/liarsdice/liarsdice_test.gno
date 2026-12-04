package liarsdice

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
)

// coins sets the ugnot attached to the next calls (0 = none).
// Note: testing.SetRealm applies to the calling frame, so tests call it
// directly before each action rather than through a helper.
func coins(n int64) {
	if n > 0 {
		testing.SetOriginSend(chain.Coins{{"ugnot", n}})
	} else {
		testing.SetOriginSend(nil)
	}
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func secretFor(addr address, round int) string {
	return "secret-" + addr.String() + "-" + string(rune('a'+round))
}

// commitAll has every alive player commit; secrets are derived from the
// address and the round so tests can recompute them.
func commitAll(cur realm, id int) {
	g := mustGame(id)
	for _, p := range g.Players {
		if !p.alive() {
			continue
		}
		testing.SetRealm(testing.NewUserRealm(p.Addr))
		coins(0)
		Commit(cross(cur), id, CommitmentOf(secretFor(p.Addr, g.Round)))
	}
}

func revealAll(cur realm, id int) {
	g := mustGame(id)
	round := g.Round
	var addrs []address
	for _, p := range g.Players {
		if p.alive() {
			addrs = append(addrs, p.Addr)
		}
	}
	for _, a := range addrs {
		testing.SetRealm(testing.NewUserRealm(a))
		coins(0)
		Reveal(cross(cur), id, secretFor(a, round))
	}
}

// diceOf recomputes a player's hidden dice like the web app does.
func diceOf(g *Game, seat int) []int {
	p := g.Players[seat]
	return RollDice(g.Seed, secretFor(p.Addr, g.Round), p.Dice)
}

func countFace(g *Game, face int) int {
	c := 0
	for i, p := range g.Players {
		if !p.alive() {
			continue
		}
		for _, f := range diceOf(g, i) {
			if f == face || (f == 1 && face != 1) {
				c++
			}
		}
	}
	return c
}

func TestRollDice(cur realm, t *testing.T) {
	a := RollDice("seed", "secret", 5)
	b := RollDice("seed", "secret", 5)
	uassert.Equal(t, 5, len(a))
	for i := range a {
		uassert.True(t, a[i] >= 1 && a[i] <= 6, "face out of range")
		uassert.Equal(t, a[i], b[i], "dice must be deterministic")
	}
	// Known vector, shared with the JavaScript implementation of the web app.
	uassert.Equal(t, "[5 4 3 1 3]", ufmtInts(RollDice("abc", "xyz", 5)))
	uassert.Equal(t, "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824", CommitmentOf("hello"))
}

func ufmtInts(xs []int) string {
	parts := make([]string, len(xs))
	for i, x := range xs {
		parts[i] = string(rune('0' + x))
	}
	return "[" + strings.Join(parts, " ") + "]"
}

func TestFullGameWithStake(cur realm, t *testing.T) {
	testing.IssueCoins(cur.Address(), chain.Coins{{"ugnot", 100_000_000}})
	aliceBefore := balance(alice)

	testing.SetRealm(testing.NewUserRealm(alice))
	coins(1_000_000)
	id := NewGame(cross(cur), "Duel at dawn", 2, 1, 60)
	g := mustGame(id)
	uassert.Equal(t, int64(1_000_000), g.Stake)

	// Wrong stake is refused.
	testing.SetRealm(testing.NewUserRealm(bob))
	coins(5)
	uassert.AbortsContains(t, cur, "exactly the table stake", func() { Join(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bob))
	coins(1_000_000)
	Join(cross(cur), id)
	uassert.Equal(t, int64(2_000_000), g.Pot)

	// Only the creator starts.
	testing.SetRealm(testing.NewUserRealm(bob))
	coins(0)
	uassert.AbortsContains(t, cur, "only the creator", func() { Start(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	coins(0)
	Start(cross(cur), id)
	uassert.Equal(t, "commit", g.Phase.String())

	// Bidding before everyone committed is refused.
	uassert.AbortsContains(t, cur, "not in the bidding phase", func() { Bid(cross(cur), id, 1, 3) })

	commitAll(cur, id)
	uassert.Equal(t, "bidding", g.Phase.String())
	uassert.Equal(t, 64, len(g.Seed))

	// Bob cannot play out of turn.
	testing.SetRealm(testing.NewUserRealm(bob))
	coins(0)
	uassert.AbortsContains(t, cur, "not your turn", func() { Bid(cross(cur), id, 1, 2) })
	uassert.AbortsContains(t, cur, "not your turn", func() { Challenge(cross(cur), id) })

	// Alice bids exactly what she holds: the bid is true.
	aliceFace := diceOf(g, 0)[0]
	testing.SetRealm(testing.NewUserRealm(alice))
	coins(0)
	uassert.AbortsContains(t, cur, "no bid to challenge", func() { Challenge(cross(cur), id) })
	uassert.AbortsContains(t, cur, "quantity must be", func() { Bid(cross(cur), id, 3, aliceFace) })
	Bid(cross(cur), id, 1, aliceFace)

	testing.SetRealm(testing.NewUserRealm(bob))
	coins(0)
	Challenge(cross(cur), id)
	uassert.Equal(t, "reveal", g.Phase.String())

	// A wrong secret is refused.
	uassert.AbortsContains(t, cur, "does not match", func() { Reveal(cross(cur), id, "not-my-secret") })
	revealAll(cur, id)

	uassert.Equal(t, "finished", g.Phase.String())
	uassert.Equal(t, 0, g.Winner)
	uassert.Equal(t, int64(0), g.Pot)
	uassert.Equal(t, aliceBefore+2_000_000, balance(alice))
	o := g.History[0]
	uassert.Equal(t, 1, o.Loser)
	uassert.True(t, o.Count >= 1)

	st := stats.Get(alice.String()).(*Stats)
	uassert.Equal(t, 1, st.Wins)
	uassert.Equal(t, int64(2_000_000), st.Earned)

	out := Render("game/" + itoa(id))
	uassert.True(t, strings.Contains(out, "wins the pot"), out)
	uassert.True(t, strings.Contains(Render(""), "Leaderboard"))
	js := GameJSON(id)
	uassert.True(t, strings.Contains(js, `"phase":"finished"`), js)
	uassert.True(t, strings.Contains(js, `"winner":0`), js)
}

func TestLieIsCaught(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	coins(0)
	id := NewGame(cross(cur), "Three gnomes", 3, 2, 60)
	testing.SetRealm(testing.NewUserRealm(bob))
	coins(0)
	Join(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	coins(0)
	Join(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	coins(0)
	Start(cross(cur), id)
	commitAll(cur, id)
	g := mustGame(id)

	// Alice bids more 6s than exist: a lie.
	n := countFace(g, 6)
	testing.SetRealm(testing.NewUserRealm(alice))
	coins(0)
	Bid(cross(cur), id, n+1, 6)

	// Lower bids are refused.
	testing.SetRealm(testing.NewUserRealm(bob))
	coins(0)
	uassert.AbortsContains(t, cur, "must beat", func() { Bid(cross(cur), id, n+1, 5) })
	Challenge(cross(cur), id)
	revealAll(cur, id)

	o := g.History[0]
	uassert.Equal(t, "challenge", o.Kind)
	uassert.Equal(t, n, o.Count)
	uassert.Equal(t, 0, o.Loser, "the liar loses a die")
	uassert.Equal(t, 1, g.Players[0].Dice)
	uassert.Equal(t, 2, g.Players[1].Dice)

	// The loser opens the next round, which starts fresh.
	uassert.Equal(t, "commit", g.Phase.String())
	uassert.Equal(t, 2, g.Round)
	uassert.Equal(t, 0, g.Starter)
	uassert.Equal(t, 1, stats.Get(bob.String()).(*Stats).CaughtLiars)
	uassert.Equal(t, 1, stats.Get(alice.String()).(*Stats).Caught)
}

func TestPlayToTheEnd(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	coins(0)
	id := NewGame(cross(cur), "Marathon", 3, 2, 60)
	testing.SetRealm(testing.NewUserRealm(bob))
	coins(0)
	Join(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	coins(0)
	Join(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	coins(0)
	Start(cross(cur), id)
	g := mustGame(id)

	// Every round the opener bids one more 6 than exists and the next player
	// calls it: the opener always loses a die.
	for rounds := 0; g.Phase != PhaseFinished; rounds++ {
		if rounds > 20 {
			t.Fatalf("game did not end")
		}
		commitAll(cur, id)
		opener := g.Turn
		testing.SetRealm(testing.NewUserRealm(g.Players[opener].Addr))
		coins(0)
		Bid(cross(cur), id, countFace(g, 6)+1, 6)
		testing.SetRealm(testing.NewUserRealm(g.Players[g.Turn].Addr))
		coins(0)
		Challenge(cross(cur), id)
		revealAll(cur, id)
	}
	uassert.Equal(t, 3, len(g.Ranking))
	uassert.True(t, g.Winner >= 0)
	uassert.Equal(t, g.Winner, g.Ranking[2])
	for i, p := range g.Players {
		if i == g.Winner {
			uassert.True(t, p.Dice > 0)
		} else {
			uassert.Equal(t, 0, p.Dice)
		}
	}
}

func TestTimeoutAndForfeit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	coins(0)
	id := NewGame(cross(cur), "Slow gnomes", 3, 3, 30)
	testing.SetRealm(testing.NewUserRealm(bob))
	coins(0)
	Join(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	coins(0)
	Join(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	coins(0)
	Start(cross(cur), id)
	g := mustGame(id)

	// Alice and Bob commit, Carol stalls.
	testing.SetRealm(testing.NewUserRealm(alice))
	coins(0)
	Commit(cross(cur), id, CommitmentOf("a1"))
	testing.SetRealm(testing.NewUserRealm(bob))
	coins(0)
	uassert.AbortsContains(t, cur, "already used", func() { Commit(cross(cur), id, CommitmentOf("a1")) })
	Commit(cross(cur), id, CommitmentOf("b1"))

	testing.SetRealm(testing.NewUserRealm(dave))
	coins(0)
	uassert.AbortsContains(t, cur, "not passed", func() { Timeout(cross(cur), id) })
	testing.SkipHeights(10) // 50 seconds
	testing.SetRealm(testing.NewUserRealm(dave))
	coins(0)
	Timeout(cross(cur), id)

	uassert.True(t, g.Players[2].Eliminated)
	uassert.True(t, g.Players[2].Forfeited)
	uassert.Equal(t, "commit", g.Phase.String())
	uassert.Equal(t, 2, g.Round)

	// Bob gives up: Alice wins.
	testing.SetRealm(testing.NewUserRealm(bob))
	coins(0)
	Forfeit(cross(cur), id)
	uassert.Equal(t, "finished", g.Phase.String())
	uassert.Equal(t, 0, g.Winner)
}

func TestLobbyLeaveAndCancel(cur realm, t *testing.T) {
	testing.IssueCoins(cur.Address(), chain.Coins{{"ugnot", 100_000_000}})
	bobBefore := balance(bob)
	carolBefore := balance(carol)

	testing.SetRealm(testing.NewUserRealm(alice))
	coins(500)
	id := NewGame(cross(cur), "Short lived", 4, 5, 300)
	testing.SetRealm(testing.NewUserRealm(bob))
	coins(500)
	Join(cross(cur), id)
	uassert.AbortsContains(t, cur, "already seated", func() { Join(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(carol))
	coins(500)
	Join(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(carol))
	coins(0)
	Leave(cross(cur), id)
	uassert.Equal(t, carolBefore+500, balance(carol))
	uassert.Equal(t, 2, len(mustGame(id).Players))

	testing.SetRealm(testing.NewUserRealm(alice))
	coins(0)
	uassert.AbortsContains(t, cur, "cannot leave", func() { Leave(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bob))
	coins(0)
	uassert.AbortsContains(t, cur, "only the creator", func() { Cancel(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	coins(0)
	Cancel(cross(cur), id)
	uassert.Equal(t, "cancelled", mustGame(id).Phase.String())
	uassert.Equal(t, bobBefore+500, balance(bob))
	uassert.Equal(t, int64(0), mustGame(id).Pot)
}

func TestValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	coins(0)
	uassert.AbortsContains(t, cur, "maxPlayers", func() { NewGame(cross(cur), "x", 7, 5, 60) })
	uassert.AbortsContains(t, cur, "startDice", func() { NewGame(cross(cur), "x", 2, 0, 60) })
	uassert.AbortsContains(t, cur, "timeoutSec", func() { NewGame(cross(cur), "x", 2, 5, 5) })
	uassert.AbortsContains(t, cur, "name can only", func() { NewGame(cross(cur), "<script>", 2, 5, 60) })
	uassert.AbortsContains(t, cur, "game not found", func() { Join(cross(cur), 9999) })

	// A code realm cannot open a paid table (payment guard).
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/wrapper"))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	uassert.AbortsContains(t, cur, "direct user calls", func() { NewGame(cross(cur), "x", 2, 5, 60) })
}

func itoa(i int) string {
	s := ""
	if i == 0 {
		return "0"
	}
	for i > 0 {
		s = string(rune('0'+i%10)) + s
		i /= 10
	}
	return s
}
