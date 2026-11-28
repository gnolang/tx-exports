package circlepot

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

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

func TestFullLifecycleHappyPath(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	// Alice creates circle: 500 ugnot contribution, 1000 ugnot bond, 2 members, 10 blocks
	testing.SetRealm(testing.NewUserRealm(alice))
	sendToRealm(realmAddr, 1000)
	id := CreateCircle(cross(cur), "Builders ROSCA", 500, 1000, 2, 10)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, StatusOpen, GetCircle(id).Status)

	// Bob joins -> circle activates, Round 1 starts
	testing.SetRealm(testing.NewUserRealm(bob))
	sendToRealm(realmAddr, 1000)
	JoinCircle(cross(cur), id)

	c := GetCircle(id)
	uassert.Equal(t, StatusActive, c.Status)
	uassert.Equal(t, 1, c.CurrentRound)

	// Round 1: Alice & Bob contribute 500 each -> Alice (slot 0) receives 1000
	ro := banker.NewReadonlyBanker()
	aliceBefore := ro.GetCoins(alice).AmountOf("ugnot")

	testing.SetRealm(testing.NewUserRealm(alice))
	sendToRealm(realmAddr, 500)
	Contribute(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(bob))
	sendToRealm(realmAddr, 500)
	Contribute(cross(cur), id)

	uassert.Equal(t, aliceBefore+1000, ro.GetCoins(alice).AmountOf("ugnot"))
	uassert.Equal(t, 2, GetCircle(id).CurrentRound)

	// Round 2: Alice & Bob contribute 500 each -> Bob (slot 1) receives 1000, circle completes
	bobBefore := ro.GetCoins(bob).AmountOf("ugnot")

	testing.SetRealm(testing.NewUserRealm(alice))
	sendToRealm(realmAddr, 500)
	Contribute(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(bob))
	sendToRealm(realmAddr, 500)
	Contribute(cross(cur), id)

	uassert.Equal(t, bobBefore+1000, ro.GetCoins(bob).AmountOf("ugnot"))
	c = GetCircle(id)
	uassert.Equal(t, StatusCompleted, c.Status)
	uassert.Equal(t, 2, len(c.Payouts))

	// Withdraw bonds
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	WithdrawBond(cross(cur), id)
	uassert.Equal(t, aliceBefore+2000, ro.GetCoins(alice).AmountOf("ugnot"))

	testing.SetRealm(testing.NewUserRealm(bob))
	WithdrawBond(cross(cur), id)
	uassert.Equal(t, bobBefore+2000, ro.GetCoins(bob).AmountOf("ugnot"))

	// Verify credit scores updated
	scoreA, tierA := GetCreditScore(alice)
	uassert.Equal(t, int64(420), scoreA) // 300 + 2*25 + 2*10 + 50 = 420
	uassert.Equal(t, creditscore.TierReliable, tierA)

	// Render check
	home := Render("")
	uassert.True(t, strings.Contains(home, "Builders ROSCA"))
	detail := Render("circle/1")
	uassert.True(t, strings.Contains(detail, "COMPLETED"))
}

func TestSlashAndSettleLatePayer(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	keeper := testutils.TestAddress("keeper")
	testing.IssueCoins(alice, chain.Coins{{Denom: "ugnot", Amount: 5000}})
	testing.IssueCoins(bob, chain.Coins{{Denom: "ugnot", Amount: 5000}})

	testing.SetRealm(testing.NewUserRealm(alice))
	sendToRealm(realmAddr, 1000)
	id := CreateCircle(cross(cur), "Slash Test", 500, 1000, 2, 5)

	testing.SetRealm(testing.NewUserRealm(bob))
	sendToRealm(realmAddr, 1000)
	JoinCircle(cross(cur), id)

	// Alice pays on time, Bob does not
	testing.SetRealm(testing.NewUserRealm(alice))
	sendToRealm(realmAddr, 500)
	Contribute(cross(cur), id)

	// Before deadline, SlashAndSettle must panic
	testing.SetRealm(testing.NewUserRealm(keeper))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "round deadline has not passed", func() {
		SlashAndSettle(cross(cur), id)
	})

	// Advance past deadline (5 blocks + 1)
	testing.SkipHeights(6)

	ro := banker.NewReadonlyBanker()
	aliceBefore := ro.GetCoins(alice).AmountOf("ugnot")

	SlashAndSettle(cross(cur), id)

	// Alice receives full 1000 pot (500 from Alice + 500 slashed from Bob's bond)
	uassert.Equal(t, aliceBefore+1000, ro.GetCoins(alice).AmountOf("ugnot"))
	c := GetCircle(id)
	uassert.Equal(t, int64(500), c.Members[1].BondLocked)
	uassert.Equal(t, 2, c.CurrentRound)
	uassert.Equal(t, int64(1), GetCreditProfile(bob).Slashes)
	scoreB, _ := GetCreditScore(bob)
	uassert.Equal(t, int64(180), scoreB) // 300 - 120 = 180
}

func TestPaymentGuardRejectsMsgRun(cur realm, t *testing.T) {
	resetState()
	// Simulate intermediate code realm calling CreateCircle
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/run"))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	uassert.AbortsWithMessage(t, cur, "EOA MsgCall required", func() {
		CreateCircle(cross(cur), "Attack", 500, 1000, 2, 5)
	})
}
