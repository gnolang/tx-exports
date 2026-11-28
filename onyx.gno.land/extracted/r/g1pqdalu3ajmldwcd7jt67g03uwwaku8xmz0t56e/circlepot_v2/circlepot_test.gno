package circlepot_v2

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/g1pqdalu3ajmldwcd7jt67g03uwwaku8xmz0t56e/creditscore"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetState() {
	circles = avl.NewTree()
	nextCircleID = 1
	tracker = creditscore.NewTracker()
}

func sendToRealm(realmAddr address, amount int64) {
	coins := chain.Coins{{Denom: "ugnot", Amount: amount}}
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)
}

func advanceSeconds(sec int64) {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(time.Duration(sec) * time.Second)
	testing.SetContext(ctx)
}

func TestFrequencyCreationAndValidation(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	alice := testutils.TestAddress("alice")

	testing.SetRealm(testing.NewUserRealm(alice))

	sendToRealm(realmAddr, 1000)
	idDaily := CreateCircle(cross(cur), "Daily Ajo", 500, 1000, 2, "daily")
	cDaily := GetCircle(idDaily)
	uassert.Equal(t, FreqDaily, cDaily.Frequency)
	uassert.Equal(t, SecondsDaily, cDaily.CycleSeconds)

	sendToRealm(realmAddr, 1000)
	idWeekly := CreateCircle(cross(cur), "Weekly Ajo", 500, 1000, 5, "weekly")
	cWeekly := GetCircle(idWeekly)
	uassert.Equal(t, FreqWeekly, cWeekly.Frequency)
	uassert.Equal(t, SecondsWeekly, cWeekly.CycleSeconds)

	sendToRealm(realmAddr, 1000)
	idMonthly := CreateCircle(cross(cur), "Monthly Ajo", 500, 1000, 30, "monthly")
	cMonthly := GetCircle(idMonthly)
	uassert.Equal(t, FreqMonthly, cMonthly.Frequency)
	uassert.Equal(t, SecondsMonthly, cMonthly.CycleSeconds)

	// Invalid frequency panics
	sendToRealm(realmAddr, 1000)
	uassert.AbortsWithMessage(t, cur, "frequency must be daily, weekly, or monthly", func() {
		CreateCircle(cross(cur), "Bad Freq", 500, 1000, 3, "yearly")
	})

	// MaxMembers > 30 panics
	uassert.AbortsWithMessage(t, cur, "maxMembers must be between 2 and 30", func() {
		CreateCircle(cross(cur), "Too Big", 500, 1000, 31, "weekly")
	})
}

func TestFullRotatingPayoutsToCompletion(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetRealm(testing.NewUserRealm(alice))
	sendToRealm(realmAddr, 1000)
	id := CreateCircle(cross(cur), "Three-Member Weekly", 500, 1000, 3, "weekly")
	uassert.Equal(t, StatusOpen, GetCircle(id).Status)

	testing.SetRealm(testing.NewUserRealm(bob))
	sendToRealm(realmAddr, 1000)
	JoinCircle(cross(cur), id)
	uassert.Equal(t, StatusOpen, GetCircle(id).Status)

	testing.SetRealm(testing.NewUserRealm(carol))
	sendToRealm(realmAddr, 1000)
	JoinCircle(cross(cur), id)

	c := GetCircle(id)
	uassert.Equal(t, StatusActive, c.Status)
	uassert.Equal(t, 1, c.CurrentRound)
	uassert.Equal(t, SecondsWeekly, c.RoundDeadlineUnix-c.RoundStartUnix)

	ro := banker.NewReadonlyBanker()
	aliceBefore := ro.GetCoins(alice).AmountOf("ugnot")
	bobBefore := ro.GetCoins(bob).AmountOf("ugnot")
	carolBefore := ro.GetCoins(carol).AmountOf("ugnot")

	// Round 1 -> Alice collects 1500
	for _, member := range []address{alice, bob, carol} {
		testing.SetRealm(testing.NewUserRealm(member))
		sendToRealm(realmAddr, 500)
		Contribute(cross(cur), id)
	}
	uassert.Equal(t, aliceBefore+1500, ro.GetCoins(alice).AmountOf("ugnot"))
	uassert.Equal(t, 2, GetCircle(id).CurrentRound)

	// Round 2 -> Bob collects 1500
	for _, member := range []address{alice, bob, carol} {
		testing.SetRealm(testing.NewUserRealm(member))
		sendToRealm(realmAddr, 500)
		Contribute(cross(cur), id)
	}
	uassert.Equal(t, bobBefore+1500, ro.GetCoins(bob).AmountOf("ugnot"))
	uassert.Equal(t, 3, GetCircle(id).CurrentRound)

	// Round 3 -> Carol collects 1500 and circle completes
	for _, member := range []address{alice, bob, carol} {
		testing.SetRealm(testing.NewUserRealm(member))
		sendToRealm(realmAddr, 500)
		Contribute(cross(cur), id)
	}
	uassert.Equal(t, carolBefore+1500, ro.GetCoins(carol).AmountOf("ugnot"))
	c = GetCircle(id)
	uassert.Equal(t, StatusCompleted, c.Status)
	uassert.Equal(t, 3, len(c.Payouts))

	// Withdraw bonds
	for _, member := range []address{alice, bob, carol} {
		testing.SetRealm(testing.NewUserRealm(member))
		testing.SetOriginSend(nil)
		WithdrawBond(cross(cur), id)
	}
	uassert.Equal(t, aliceBefore+2500, ro.GetCoins(alice).AmountOf("ugnot"))
	uassert.Equal(t, bobBefore+2500, ro.GetCoins(bob).AmountOf("ugnot"))
	uassert.Equal(t, carolBefore+2500, ro.GetCoins(carol).AmountOf("ugnot"))

	// Render checks
	home := Render("")
	uassert.True(t, strings.Contains(home, "Three\\-Member Weekly"), "home missing escaped circle name")
	uassert.True(t, strings.Contains(home, "Weekly"), "home missing Weekly")
	detail := Render("circle/1")
	uassert.True(t, strings.Contains(detail, "Paid Out"), "detail missing Paid Out")
	uassert.True(t, strings.Contains(detail, "COMPLETED"), "detail missing COMPLETED")
}

func TestSlashAndSettleAfterDailyDeadline(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	keeper := testutils.TestAddress("keeper")

	testing.SetRealm(testing.NewUserRealm(alice))
	sendToRealm(realmAddr, 1000)
	id := CreateCircle(cross(cur), "Daily Slash", 500, 1000, 2, "daily")

	testing.SetRealm(testing.NewUserRealm(bob))
	sendToRealm(realmAddr, 1000)
	JoinCircle(cross(cur), id)

	// Alice contributes on time, Bob misses
	testing.SetRealm(testing.NewUserRealm(alice))
	sendToRealm(realmAddr, 500)
	Contribute(cross(cur), id)

	// Before daily deadline (86400s), SlashAndSettle must panic
	testing.SetRealm(testing.NewUserRealm(keeper))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "round deadline has not passed", func() {
		SlashAndSettle(cross(cur), id)
	})

	// Advance past 86400s deadline using SkipHeights + SetContext timestamp progression
	testing.SkipHeights(1)
	advanceSeconds(SecondsDaily + 1)

	ro := banker.NewReadonlyBanker()
	aliceBefore := ro.GetCoins(alice).AmountOf("ugnot")

	SlashAndSettle(cross(cur), id)

	uassert.Equal(t, aliceBefore+1000, ro.GetCoins(alice).AmountOf("ugnot"))
	c := GetCircle(id)
	uassert.Equal(t, int64(500), c.Members[1].BondLocked)
	uassert.Equal(t, 2, c.CurrentRound)
	uassert.Equal(t, int64(1), GetCreditProfile(bob).Slashes)
	scoreB, _ := GetCreditScore(bob)
	uassert.Equal(t, int64(180), scoreB)
}

func TestPaymentGuardRejectsNonEOA(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/run"))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	uassert.AbortsWithMessage(t, cur, "EOA MsgCall required", func() {
		CreateCircle(cross(cur), "Attack", 500, 1000, 2, "daily")
	})
}
