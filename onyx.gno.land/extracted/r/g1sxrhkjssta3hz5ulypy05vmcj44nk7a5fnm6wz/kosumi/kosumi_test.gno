package kosumi

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	carol   = testutils.TestAddress("carol")
	pkgAddr = chain.PackageAddress("gno.land/r/g1sxrhkjssta3hz5ulypy05vmcj44nk7a5fnm6wz/kosumi")
)

func fund(amount int64) {
	coins := chain.Coins{{"ugnot", amount}}
	testing.SetOriginSend(coins)
	testing.IssueCoins(pkgAddr, coins) // what the VM does when coins are attached
}

func balance(a address) int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoins(a).AmountOf("ugnot")
}

// newGame starts a 9x9 friendly game with alice as black and bob as white.
func newGame(cur realm, t *testing.T) int {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	id := Challenge(cross(cur), 9, "7.5", "black", "", 60)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	Accept(cross(cur), id)
	m := mustMatch(id)
	uassert.Equal(t, alice, m.Black)
	uassert.Equal(t, bob, m.White)
	return id
}

func TestChallengeValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "kosumi: board size must be 9, 13 or 19", func() {
		Challenge(cross(cur), 10, "7.5", "black", "", 60)
	})
	uassert.AbortsWithMessage(t, cur, "kosumi: color must be black, white or random", func() {
		Challenge(cross(cur), 9, "7.5", "purple", "", 60)
	})
	uassert.AbortsWithMessage(t, cur, "kosumi: timeoutMinutes must be between 5 and 10080", func() {
		Challenge(cross(cur), 9, "7.5", "black", "", 1)
	})
	uassert.AbortsWithMessage(t, cur, "kosumi: you cannot challenge yourself", func() {
		Challenge(cross(cur), 9, "7.5", "black", alice, 60)
	})
	uassert.AbortsWithMessage(t, cur, "goban: komi must be a half-point value between -20.5 and 20.5", func() {
		Challenge(cross(cur), 9, "7", "black", "", 60)
	})
}

func TestStakedGameByResignation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(5_000_000)
	id := Challenge(cross(cur), 13, "6.5", "white", "", 30)
	uassert.Equal(t, int64(5_000_000), mustMatch(id).Stake)

	// Wrong stake is refused.
	testing.SetRealm(testing.NewUserRealm(bob))
	fund(4_000_000)
	uassert.AbortsWithMessage(t, cur, "kosumi: send exactly 5000000ugnot to match the stake", func() {
		Accept(cross(cur), id)
	})
	// Creator cannot accept own challenge.
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(5_000_000)
	uassert.AbortsWithMessage(t, cur, "kosumi: you cannot accept your own challenge", func() {
		Accept(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	fund(5_000_000)
	Accept(cross(cur), id)
	m := mustMatch(id)
	uassert.Equal(t, bob, m.Black)
	uassert.Equal(t, alice, m.White)

	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "kosumi: you are not playing in this match", func() {
		Play(cross(cur), id, "D4")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "goban: not your turn", func() {
		Play(cross(cur), id, "D4")
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	Play(cross(cur), id, "D4")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	Play(cross(cur), id, "K10")

	before := balance(bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	Resign(cross(cur), id)
	uassert.Equal(t, "B+R", m.Game.Result())
	uassert.Equal(t, Done.String(), m.Status.String())
	uassert.Equal(t, bob, m.Winner)
	uassert.Equal(t, int64(10_000_000), balance(bob)-before)
	uassert.True(t, GetRating(bob) > 1500)
	uassert.True(t, GetRating(alice) < 1500)

	uassert.AbortsWithMessage(t, cur, "kosumi: match is not active", func() {
		Play(cross(cur), id, "E5")
	})
}

func TestCancelRefund(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(2_000_000)
	id := Challenge(cross(cur), 9, "", "random", bob, 60)
	before := balance(alice)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "kosumi: only the creator can cancel", func() {
		Cancel(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(carol))
	fund(2_000_000)
	uassert.AbortsWithMessage(t, cur, "kosumi: this challenge is reserved for another player", func() {
		Accept(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	Cancel(cross(cur), id)
	uassert.Equal(t, int64(2_000_000), balance(alice)-before)
	uassert.Equal(t, Cancelled.String(), mustMatch(id).Status.String())
}

func TestIllegalMovesOnChain(cur realm, t *testing.T) {
	id := newGame(cur, t)
	moves := []string{"C5", "F5", "D6", "E6", "D4", "E4", "E5", "D5"}
	for i, p := range moves {
		if i%2 == 0 {
			testing.SetRealm(testing.NewUserRealm(alice))
			testing.SetOriginSend(nil)
		} else {
			testing.SetRealm(testing.NewUserRealm(bob))
			testing.SetOriginSend(nil)
		}
		Play(cross(cur), id, p)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "goban: ko: move repeats an earlier position", func() {
		Play(cross(cur), id, "E5")
	})
	uassert.AbortsWithMessage(t, cur, "goban: point is occupied", func() {
		Play(cross(cur), id, "C5")
	})
	uassert.AbortsWithMessage(t, cur, "goban: invalid coordinate", func() {
		Play(cross(cur), id, "Z99")
	})
	// state unchanged, still alice to move
	uassert.Equal(t, 8, len(mustMatch(id).Game.Moves))
}

func TestScoringAgreement(cur realm, t *testing.T) {
	id := newGame(cur, t)
	rows := []string{"9", "8", "7", "6", "5", "4", "3", "2", "1"}
	for _, r := range rows {
		testing.SetRealm(testing.NewUserRealm(alice))
		testing.SetOriginSend(nil)
		Play(cross(cur), id, "D"+r)
		testing.SetRealm(testing.NewUserRealm(bob))
		testing.SetOriginSend(nil)
		Play(cross(cur), id, "F"+r)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	Play(cross(cur), id, "H5") // hopeless invader
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	Pass(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	Play(cross(cur), id, "pass")
	m := mustMatch(id)
	uassert.Equal(t, "scoring", m.Game.Phase.String())

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	MarkDead(cross(cur), id, "H5")
	AcceptScore(cross(cur), id)
	uassert.Equal(t, Active.String(), m.Status.String())
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	AcceptScore(cross(cur), id)
	uassert.Equal(t, Done.String(), m.Status.String())
	uassert.Equal(t, "W+7.5", m.Game.Result())
	uassert.Equal(t, bob, m.Winner)

	page := Render("game/" + itoa(id))
	uassert.True(t, strings.Contains(page, "Result: W+7.5"), page)
	uassert.True(t, strings.Contains(Render("game/"+itoa(id)+"/sgf"), "RE[W+7.5]"))
	uassert.True(t, strings.Contains(Render("api/game/"+itoa(id)), `"result":"W+7.5"`))
}

func TestTimeoutClaim(cur realm, t *testing.T) {
	id := newGame(cur, t)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	Play(cross(cur), id, "E5")
	// bob is on move; alice cannot claim yet.
	uassert.AbortsWithMessage(t, cur, "kosumi: the opponent still has time", func() {
		ClaimTimeout(cross(cur), id)
	})
	testing.SkipHeights(1000) // ~5s/block in tests => well past 60 minutes
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "kosumi: it is your move — you cannot claim on your own clock", func() {
		ClaimTimeout(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	ClaimTimeout(cross(cur), id)
	m := mustMatch(id)
	uassert.Equal(t, "B+T", m.Game.Result())
	uassert.Equal(t, alice, m.Winner)
}

func TestRenderPages(cur realm, t *testing.T) {
	id := newGame(cur, t)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	Play(cross(cur), id, "E5")
	home := Render("")
	uassert.True(t, strings.Contains(home, "# Kosumi"))
	uassert.True(t, strings.Contains(home, "Live games"))
	g := Render("game/" + itoa(id))
	uassert.True(t, strings.Contains(g, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(g, "white to play"))
	uassert.True(t, strings.Contains(Render("api/lobby"), `"matches":[`))
	uassert.True(t, strings.Contains(Render("rules"), "How Kosumi works"))
	uassert.True(t, strings.Contains(Render("player/"+alice.String()), "Player"))
}

func TestElo(t *testing.T) {
	uassert.Equal(t, 16, eloDelta(1500, 1500))
	uassert.True(t, eloDelta(1300, 1700) > 25) // upset gains a lot
	uassert.True(t, eloDelta(1700, 1300) < 7)  // expected win gains little
	uassert.Equal(t, 1, eloDelta(3000, 1000))
}

func itoa(n int) string {
	s := ""
	if n == 0 {
		return "0"
	}
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}
