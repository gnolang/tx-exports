package circlepot_v3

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

	// Bond < contribution panics
	uassert.AbortsWithMessage(t, cur, "bond must be at least contribution", func() {
		CreateCircle(cross(cur), "Low Bond", 1000, 500, 2, "daily")
	})

	// Wrong ugnot amount panics
	sendToRealm(realmAddr, 999)
	uassert.AbortsWithMessage(t, cur, "must send exact ugnot amount", func() {
		CreateCircle(cross(cur), "Short Send", 500, 1000, 2, "daily")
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

	// OPEN render assertions before circle fills
	openDetail := Render("circle/1")
	uassert.True(t, strings.Contains(openDetail, "OPEN"), "detail missing OPEN status")
	uassert.True(t, strings.Contains(openDetail, "$help&func=JoinCircle&circleID=1"), "detail missing JoinCircle txlink")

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

	// ACTIVE render assertions before settlement
	activeDetail := Render("circle/1")
	uassert.True(t, strings.Contains(activeDetail, "$help&func=Contribute&circleID=1"), "detail missing Contribute txlink")
	uassert.True(t, strings.Contains(activeDetail, "$help&func=SlashAndSettle&circleID=1"), "detail missing SlashAndSettle txlink")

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

	// Protocol stats mid-circle
	stats := GetProtocolStats()
	uassert.Equal(t, 1, stats.TotalCircles)
	uassert.Equal(t, 1, stats.ActiveCircles)
	uassert.Equal(t, int64(3000), stats.ActiveEscrowUgnot)
	uassert.Equal(t, 1, stats.CompletedRounds)
	uassert.Equal(t, 3, stats.TrackedProfiles)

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

	// Credit score updates: 3 on-time (3*25=75) + streak 3 (3*10=30) + 1 completed (50) = 300+155 = 455 (Reliable)
	aliceScore, aliceTier := GetCreditScore(alice)
	uassert.Equal(t, int64(455), aliceScore)
	uassert.Equal(t, creditscore.TierReliable, aliceTier)
	uassert.Equal(t, int64(1), GetCreditProfile(alice).CompletedCircles)

	// Withdraw bonds
	for _, member := range []address{alice, bob, carol} {
		testing.SetRealm(testing.NewUserRealm(member))
		testing.SetOriginSend(nil)
		WithdrawBond(cross(cur), id)
	}
	uassert.Equal(t, aliceBefore+2500, ro.GetCoins(alice).AmountOf("ugnot"))
	uassert.Equal(t, bobBefore+2500, ro.GetCoins(bob).AmountOf("ugnot"))
	uassert.Equal(t, carolBefore+2500, ro.GetCoins(carol).AmountOf("ugnot"))

	// Render("") assertions
	home := Render("")
	uassert.True(t, strings.Contains(home, "Protocol Stats"), "home missing Protocol Stats")
	uassert.True(t, strings.Contains(home, "Total Circles"), "home missing Total Circles")
	uassert.True(t, strings.Contains(home, "Active Escrow"), "home missing Active Escrow")
	uassert.True(t, strings.Contains(home, "Completed Rounds"), "home missing Completed Rounds")
	uassert.True(t, strings.Contains(home, "circlepot_v3:circle/1"), "home missing circle/1 link")
	uassert.True(t, strings.Contains(home, "Three\\-Member Weekly"), "home missing escaped circle name")
	uassert.True(t, strings.Contains(home, "Weekly"), "home missing Weekly")
	uassert.True(t, strings.Contains(home, "Credit Score Leaderboard"), "home missing Credit Score Leaderboard")
	uassert.True(t, strings.Contains(home, "455"), "home missing updated credit score 455")
	uassert.True(t, strings.Contains(home, creditscore.TierReliable), "home missing Reliable tier")
	uassert.True(t, strings.Contains(home, "$help&func=CreateCircle"), "home missing CreateCircle txlink")

	// Render("circle/1") assertions
	detail := Render("circle/1")
	uassert.True(t, strings.Contains(detail, "Paid Out"), "detail missing Paid Out")
	uassert.True(t, strings.Contains(detail, "COMPLETED"), "detail missing COMPLETED")
	uassert.True(t, strings.Contains(detail, "Withdrawn"), "detail missing Withdrawn bond status")
	uassert.True(t, strings.Contains(detail, "Member Seats & Bond Status"), "detail missing Member Seats & Bond Status")
	uassert.True(t, strings.Contains(detail, "Payout Schedule"), "detail missing Payout Schedule")
	uassert.True(t, strings.Contains(detail, "Payout History"), "detail missing Payout History")
	uassert.True(t, strings.Contains(detail, "$help&func=WithdrawBond&circleID=1"), "detail missing WithdrawBond txlink")

	// Render("credit/<addr>") lookup assertion
	lookup := Render("credit/" + alice.String())
	uassert.True(t, strings.Contains(lookup, "455"), "lookup missing score 455")
	uassert.True(t, strings.Contains(lookup, creditscore.TierReliable), "lookup missing Reliable tier")
}

func TestSlashAndSettleAfterDailyDeadlineAndWithdraw(cur realm, t *testing.T) {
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

	// Advance past 86400s deadline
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

	// Render("circle/1") shows Slashed bond status before completion
	midDetail := Render("circle/1")
	uassert.True(t, strings.Contains(midDetail, "Slashed (500/1000 ugnot)"), "detail missing slashed bond status")

	// Round 2: both contribute on time -> Bob collects 1000 and circle completes
	testing.SetRealm(testing.NewUserRealm(alice))
	sendToRealm(realmAddr, 500)
	Contribute(cross(cur), id)

	bobBefore := ro.GetCoins(bob).AmountOf("ugnot")
	testing.SetRealm(testing.NewUserRealm(bob))
	sendToRealm(realmAddr, 500)
	Contribute(cross(cur), id)

	uassert.Equal(t, bobBefore+1000, ro.GetCoins(bob).AmountOf("ugnot"))
	uassert.Equal(t, StatusCompleted, GetCircle(id).Status)

	// Withdraw bonds: Alice gets full 1000, Bob gets remaining 500
	aliceBeforeWithdraw := ro.GetCoins(alice).AmountOf("ugnot")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	WithdrawBond(cross(cur), id)
	uassert.Equal(t, aliceBeforeWithdraw+1000, ro.GetCoins(alice).AmountOf("ugnot"))

	bobBeforeWithdraw := ro.GetCoins(bob).AmountOf("ugnot")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	WithdrawBond(cross(cur), id)
	uassert.Equal(t, bobBeforeWithdraw+500, ro.GetCoins(bob).AmountOf("ugnot"))
}

func TestGuardsAndEdgeCases(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	stranger := testutils.TestAddress("stranger")

	// Non-EOA rejected
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/run"))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	uassert.AbortsWithMessage(t, cur, "EOA MsgCall required", func() {
		CreateCircle(cross(cur), "Attack", 500, 1000, 2, "daily")
	})

	// Create valid 2-member circle
	testing.SetRealm(testing.NewUserRealm(alice))
	sendToRealm(realmAddr, 1000)
	id := CreateCircle(cross(cur), "Guard Test", 500, 1000, 2, "daily")

	// Double join rejected
	sendToRealm(realmAddr, 1000)
	uassert.AbortsWithMessage(t, cur, "already a member", func() {
		JoinCircle(cross(cur), id)
	})

	// Bob joins -> circle active
	testing.SetRealm(testing.NewUserRealm(bob))
	sendToRealm(realmAddr, 1000)
	JoinCircle(cross(cur), id)

	// Non-member contribute rejected
	testing.SetRealm(testing.NewUserRealm(stranger))
	sendToRealm(realmAddr, 500)
	uassert.AbortsWithMessage(t, cur, "caller is not a member", func() {
		Contribute(cross(cur), id)
	})

	// Double contribute rejected
	testing.SetRealm(testing.NewUserRealm(alice))
	sendToRealm(realmAddr, 500)
	Contribute(cross(cur), id)
	sendToRealm(realmAddr, 500)
	uassert.AbortsWithMessage(t, cur, "already contributed this round", func() {
		Contribute(cross(cur), id)
	})

	// Withdraw before completion rejected
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "circle is not completed", func() {
		WithdrawBond(cross(cur), id)
	})
}

func TestRenderEdgeCasesAndSanitization(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	alice := testutils.TestAddress("alice")

	// Empty state render
	emptyHome := Render("")
	uassert.True(t, strings.Contains(emptyHome, "No circles created yet"), "empty home missing empty notice")
	uassert.True(t, strings.Contains(emptyHome, "No credit profiles recorded yet"), "empty home missing empty credit notice")

	// Invalid routes
	uassert.True(t, strings.Contains(Render("circle/abc"), "Invalid circle ID"), "missing invalid ID warning")
	uassert.True(t, strings.Contains(Render("circle/999"), "not found"), "missing not found warning")
	uassert.True(t, strings.Contains(Render("credit/not-an-address"), "Invalid gno.land address"), "missing invalid address warning")
	uassert.True(t, strings.Contains(Render("unknown/route"), "Path not found"), "missing path not found warning")

	// Special chars sanitized (pipe & dollar sign)
	testing.SetRealm(testing.NewUserRealm(alice))
	sendToRealm(realmAddr, 1000)
	CreateCircle(cross(cur), "A | B $GNOT", 500, 1000, 2, "daily")

	home := Render("")
	uassert.True(t, strings.Contains(home, `\|`), "table cell pipe was not escaped")
	uassert.True(t, strings.Contains(home, `\$GNOT`), "dollar sign was not escaped")

	detail := Render("circle/1")
	uassert.True(t, strings.Contains(detail, `\$GNOT`), "detail dollar sign was not escaped")
}
