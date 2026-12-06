package dice

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func reset() {
	players = avl.Tree{}
	ledger = nil
	counter = 0
	bankroll = 100000000
	wagered, paid, wins = 0, 0, 0
}

func TestPayoutMath(cur realm, t *testing.T) {
	uassert.Equal(t, int64(1980), payoutFor("under", 50, 1000))
	uassert.Equal(t, int64(49500), payoutFor("under", 2, 1000))
	uassert.Equal(t, int64(5940), payoutFor("die", 3, 1000))
	uassert.PanicsWithMessage(t, cur, "roll-under target must be 2-98", func() { payoutFor("under", 1, 10) })
	uassert.PanicsWithMessage(t, cur, "roll-under target must be 2-98", func() { payoutFor("under", 99, 10) })
	uassert.PanicsWithMessage(t, cur, "die target must be 1-6", func() { payoutFor("die", 7, 10) })
	uassert.PanicsWithMessage(t, cur, "game must be under or die", func() { payoutFor("coin", 1, 10) })
	// Exact RTP over all 100 outcomes is 99% for every target.
	for target := int64(2); target <= 98; target++ {
		exp := payoutFor("under", target, 1000000) * target / 100
		if exp < 989900 || exp > 990000 {
			t.Fatalf("target %d expected return %d", target, exp)
		}
	}
	uassert.Equal(t, "-12.05", credits(-1205))
	uassert.Equal(t, "0.50", credits(50))
}

func TestRollAndLedger(cur realm, t *testing.T) {
	reset()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, int64(startCredits), Balance(alice))
	winsSeen, lossesSeen := 0, 0
	for i := 0; i < 60; i++ {
		testing.SkipHeights(1)
		out := Roll(cross(cur), "under", 50, 100)
		if strings.HasPrefix(out, "win") {
			winsSeen++
		} else {
			lossesSeen++
		}
	}
	if winsSeen == 0 || lossesSeen == 0 {
		t.Fatalf("wins %d losses %d", winsSeen, lossesSeen)
	}
	out := Roll(cross(cur), "die", 4, 100)
	uassert.True(t, strings.Contains(out, "balance="))
	uassert.Equal(t, ledgerSize, len(ledger))
	uassert.Equal(t, 61, totalBets())
	uassert.Equal(t, ledger[len(ledger)-1].balance, Balance(alice))
	uassert.Equal(t, int64(6100), wagered)
	uassert.Equal(t, int64(100000000)+wagered-paid, bankroll)
	r := Render("")
	uassert.True(t, strings.Contains(r, "Not provably fair"))
	uassert.True(t, strings.Contains(r, "observed RTP"))
	uassert.True(t, strings.Contains(Render("player/"+alice.String()), credits(Balance(alice))))
}

func TestChecks(cur realm, t *testing.T) {
	reset()
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "stake must be 0.10-100.00 credits (10-10000)", func() { Roll(cross(cur), "die", 1, 5) })
	uassert.AbortsWithMessage(t, cur, "stake must be 0.10-100.00 credits (10-10000)", func() { Roll(cross(cur), "die", 1, 10001) })
	uassert.AbortsWithMessage(t, cur, "payout above the 2,000.00 max payout", func() { Roll(cross(cur), "under", 2, 10000) })
	bankroll = 1
	uassert.AbortsWithMessage(t, cur, "bankroll cannot cover this payout", func() { Roll(cross(cur), "under", 50, 100) })
	bankroll = 100000000
	getPlayer(bob).balance = 50
	uassert.AbortsWithMessage(t, cur, "not enough play credits", func() { Roll(cross(cur), "under", 50, 100) })
	getPlayer(bob).balance = 100000
	getPlayer(bob).windowLoss = lossLimit
	uassert.AbortsWithMessage(t, cur, "24h loss limit of 300.00 credits reached", func() { Roll(cross(cur), "under", 50, 100) })
	// The window ends after 24h.
	getPlayer(bob).windowStart = -window
	Roll(cross(cur), "under", 50, 100)
}

func TestSelfExclude(cur realm, t *testing.T) {
	reset()
	carol := testutils.TestAddress("carol")
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "days must be 1-365", func() { SelfExclude(cross(cur), 0) })
	uassert.AbortsWithMessage(t, cur, "days must be 1-365", func() { SelfExclude(cross(cur), 366) })
	SelfExclude(cross(cur), 7)
	until := getPlayer(carol).excludedUntil
	SelfExclude(cross(cur), 1) // cannot shorten
	uassert.Equal(t, until, getPlayer(carol).excludedUntil)
	uassert.AbortsContains(t, cur, "self-excluded until", func() { Roll(cross(cur), "die", 1, 100) })
}

func TestRenderEmpty(t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "shown of 0"))
}
