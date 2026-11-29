package hui

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const gnot1 = int64(1_000_000)

var (
	org   = testutils.TestAddress("organizer")
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
)

func reset() {
	circles = avl.Tree{}
	nextID = 1
}

func fundRealm() {
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1z3lpyjsgquuzr8h4zanh2wxy7v7v2gsz74unwc/hui"), chain.Coins{{"ugnot", 1_000_000_000_000}})
}

// coins builds the -send envelope for a test call. testing.SetRealm must be
// called in the test function itself: it applies to the calling frame.
func coins(n int64) chain.Coins {
	if n <= 0 {
		return chain.Coins{}
	}
	return chain.Coins{{"ugnot", n}}
}

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

// secondsPass moves block time forward (5 seconds per block).
func secondsPass(s int64) { testing.SkipHeights(s / 5) }

// A three-member bid circle that runs to the end: a normal round, a round
// where the deposit covers a missed payment, and a round where the missing
// member has nothing left to cover with.
func TestBidCircleFullRun(cur realm, t *testing.T) {
	reset()
	fundRealm()

	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(0))
	id := CreateCircle(cross(cur), "Night market stall fund", gnot1, 3, 60, 1, ModeBid, 30, "")
	uassert.Equal(t, 1, id)

	for _, m := range []address{alice, bob, carol} {
		testing.SetRealm(testing.NewUserRealm(m))
		testing.SetOriginSend(coins(gnot1))
		Join(cross(cur), id)
	}
	c := mustGet(id)
	uassert.Equal(t, StatusRunning, c.status)

	// round 1: everyone pays, two bids
	for _, m := range []address{alice, bob, carol} {
		testing.SetRealm(testing.NewUserRealm(m))
		testing.SetOriginSend(coins(gnot1))
		Pay(cross(cur), id)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(0))
	Bid(cross(cur), id, 200_000)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	Bid(cross(cur), id, 250_000)

	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "is due in", func() { Settle(cross(cur), id) })

	secondsPass(60)
	Settle(cross(cur), id)
	r1 := c.rounds[0]
	uassert.Equal(t, 0, r1.winner)
	uassert.Equal(t, int64(2_750_000), r1.payout)
	uassert.Equal(t, int64(2_750_000), balance(alice))
	uassert.Equal(t, int64(125_000), balance(bob))
	uassert.Equal(t, int64(125_000), balance(carol))

	// alice already took a pot and cannot bid again
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(gnot1))
	Pay(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "already took the pot", func() { Bid(cross(cur), id, 10) })

	// round 2: carol misses, her deposit covers it
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(gnot1))
	Pay(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(0))
	Bid(cross(cur), id, 100_000)
	secondsPass(60)
	testing.SetRealm(testing.NewUserRealm(dave))
	testing.SetOriginSend(coins(0)) // anyone can settle
	Settle(cross(cur), id)
	r2 := c.rounds[1]
	uassert.Equal(t, 1, r2.winner)
	uassert.Equal(t, gnot1, r2.covered[2])
	uassert.Equal(t, int64(3*gnot1), r2.pot)
	uassert.Equal(t, int64(2_900_000), r2.payout)
	uassert.Equal(t, int64(50_000), r2.dividends[0])
	uassert.Equal(t, int64(50_000), r2.dividends[2])
	uassert.Equal(t, int64(0), c.members[2].deposit)

	// round 3: carol misses again with no deposit left; she is the only one
	// who has not taken a pot, but a member in default cannot win, so the
	// pot goes back to the two members who paid
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(gnot1))
	Pay(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(gnot1))
	Pay(cross(cur), id)
	secondsPass(60)
	Settle(cross(cur), id)
	r3 := c.rounds[2]
	uassert.Equal(t, -1, r3.winner)
	uassert.Equal(t, gnot1, r3.missing[2])
	uassert.Equal(t, gnot1, c.members[2].shortfall)
	uassert.Equal(t, StatusFinished, c.status)

	// deposits back to alice and bob; carol's was used up
	uassert.Equal(t, int64(2_750_000+50_000+gnot1+gnot1), balance(alice))
	uassert.Equal(t, int64(125_000+2_900_000+gnot1+gnot1), balance(bob))
	uassert.Equal(t, int64(125_000+50_000), balance(carol))

	page := Render("1")
	uassert.True(t, strings.Contains(page, "MISSED"), page)
	uassert.True(t, strings.Contains(page, "nobody (pot returned)"), page)
	uassert.True(t, strings.Contains(page, "**took 2.75 GNOT**"), page)

	j := CircleJSON(1)
	uassert.True(t, strings.Contains(j, `"status":"finished"`), j)
	uassert.True(t, strings.Contains(j, `"shortfall":1000000`), j)
}

// Order circles pay out by join order and settle as soon as everyone paid.
func TestOrderCircleSettlesEarly(cur realm, t *testing.T) {
	reset()
	fundRealm()

	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(0))
	id := CreateCircle(cross(cur), "Rent buffer", 500_000, 2, 3600, 0, ModeOrder, 0, "")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(0))
	Join(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	Join(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(500_000))
	Pay(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "is due in", func() { Settle(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(500_000))
	Pay(cross(cur), id)
	testing.SetOriginSend(coins(0))
	Settle(cross(cur), id)

	c := mustGet(id)
	uassert.Equal(t, 0, c.rounds[0].winner) // bob joined first
	uassert.Equal(t, int64(1_000_000), balance(bob))

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "no bidding", func() { Bid(cross(cur), id, 1) })
}

func TestCreateValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "size must be", func() { CreateCircle(cross(cur), "x", gnot1, 1, 60, 0, ModeBid, 0, "") })
	uassert.AbortsContains(t, cur, "size must be", func() { CreateCircle(cross(cur), "x", gnot1, 13, 60, 0, ModeBid, 0, "") })
	uassert.AbortsContains(t, cur, "at least 1000ugnot", func() { CreateCircle(cross(cur), "x", 10, 3, 60, 0, ModeBid, 0, "") })
	uassert.AbortsContains(t, cur, "periodSeconds", func() { CreateCircle(cross(cur), "x", gnot1, 3, 5, 0, ModeBid, 0, "") })
	uassert.AbortsContains(t, cur, "depositRounds", func() { CreateCircle(cross(cur), "x", gnot1, 3, 60, 3, ModeBid, 0, "") })
	uassert.AbortsContains(t, cur, "mode must be", func() { CreateCircle(cross(cur), "x", gnot1, 3, 60, 0, "lottery", 0, "") })
	uassert.AbortsContains(t, cur, "maxBidPercent", func() { CreateCircle(cross(cur), "x", gnot1, 3, 60, 0, ModeBid, 80, "") })
	uassert.AbortsContains(t, cur, "name must be", func() { CreateCircle(cross(cur), "  ", gnot1, 3, 60, 0, ModeBid, 0, "") })
	uassert.AbortsContains(t, cur, "cannot contain", func() { CreateCircle(cross(cur), "a|b", gnot1, 3, 60, 0, ModeBid, 0, "") })
	uassert.AbortsContains(t, cur, "invalid address", func() { CreateCircle(cross(cur), "x", gnot1, 2, 60, 0, ModeBid, 0, "nope,g1xyz") })
	uassert.AbortsContains(t, cur, "fewer addresses", func() {
		CreateCircle(cross(cur), "x", gnot1, 3, 60, 0, ModeBid, 0, alice.String())
	})
	uassert.Equal(t, 0, circles.Size())
}

func TestJoinRules(cur realm, t *testing.T) {
	reset()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(0))
	id := CreateCircle(cross(cur), "Invite only", gnot1, 2, 60, 1, ModeBid, 0, alice.String()+", "+bob.String())

	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(coins(gnot1))
	uassert.AbortsContains(t, cur, "invite-only", func() { Join(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(999_999))
	uassert.AbortsContains(t, cur, "send exactly 1000000ugnot", func() { Join(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(gnot1))
	Join(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(gnot1))
	uassert.AbortsContains(t, cur, "already have a seat", func() { Join(cross(cur), id) })

	// payments must come straight from a wallet, not from another realm
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/wrapper"))
	testing.SetOriginSend(chain.Coins{{"ugnot", gnot1}})
	uassert.AbortsContains(t, cur, "straight from a wallet", func() { Join(cross(cur), id) })

	// paying before the circle starts
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(gnot1))
	uassert.AbortsContains(t, cur, "has not started: 1 of 2", func() { Pay(cross(cur), id) })

	// leave gets the deposit back
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	Leave(cross(cur), id)
	uassert.Equal(t, gnot1, balance(alice))
	uassert.Equal(t, 0, len(mustGet(id).members))
}

func TestCancelRefunds(cur realm, t *testing.T) {
	reset()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(0))
	id := CreateCircle(cross(cur), "Cancelled", gnot1, 3, 60, 2, ModeOrder, 0, "")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(2 * gnot1))
	Join(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "only the organizer", func() { Cancel(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(0))
	Cancel(cross(cur), id)
	uassert.Equal(t, 2*gnot1, balance(bob))
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(coins(2 * gnot1))
	uassert.AbortsContains(t, cur, "no longer taking members", func() { Join(cross(cur), id) })
}

func TestPayAndBidRules(cur realm, t *testing.T) {
	reset()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(0))
	id := CreateCircle(cross(cur), "Rules", gnot1, 3, 60, 0, ModeBid, 10, "")
	for _, m := range []address{alice, bob, carol} {
		testing.SetRealm(testing.NewUserRealm(m))
		testing.SetOriginSend(coins(0))
		Join(cross(cur), id)
	}

	testing.SetRealm(testing.NewUserRealm(dave))
	testing.SetOriginSend(coins(gnot1))
	uassert.AbortsContains(t, cur, "not a member", func() { Pay(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(10))
	uassert.AbortsContains(t, cur, "send exactly", func() { Pay(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "pay this round first", func() { Bid(cross(cur), id, 5) })

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(gnot1))
	Pay(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(gnot1))
	uassert.AbortsContains(t, cur, "already paid round 1", func() { Pay(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "the most you can bid is 300000ugnot", func() { Bid(cross(cur), id, 300_001) })
	uassert.AbortsContains(t, cur, "at least 1ugnot", func() { Bid(cross(cur), id, 0) })
	Bid(cross(cur), id, 300_000)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(gnot1))
	Pay(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "bid more than", func() { Bid(cross(cur), id, 300_000) })

	// once the round is past due, payments stop until someone settles
	secondsPass(60)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(coins(gnot1))
	uassert.AbortsContains(t, cur, "past due", func() { Pay(cross(cur), id) })
}

func TestRenderAndViews(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No circles yet"))

	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(0))
	CreateCircle(cross(cur), "Lunch club", 2_500_000, 4, 86400, 1, ModeBid, 0, "")
	home := Render("")
	uassert.True(t, strings.Contains(home, "Lunch club"), home)
	uassert.True(t, strings.Contains(home, "2.5 GNOT"), home)
	uassert.True(t, strings.Contains(home, "forming, 4 seat(s) open"), home)

	uassert.True(t, strings.Contains(Render("1"), "4 seat(s) open"))
	uassert.True(t, strings.Contains(Render("9"), "does not exist"))
	uassert.True(t, strings.Contains(Render("abc"), "Not found"))

	list := CirclesJSON(0, 10)
	uassert.True(t, strings.Contains(list, `"total":1`), list)
	uassert.True(t, strings.Contains(list, `"name":"Lunch club"`), list)
	uassert.Equal(t, "[1]", MyCirclesJSON(org.String()))
	uassert.Equal(t, "[]", MyCirclesJSON(alice.String()))

	uassert.Equal(t, "1.5 GNOT", gnot(1_500_000))
	uassert.Equal(t, "0.000001 GNOT", gnot(1))
	uassert.Equal(t, "3 GNOT", gnot(3_000_000))
}

// Nobody settles round 1 until long after rounds 2 and 3 were scheduled to
// close. Round 2 must still open for payments for a full period, instead of
// being settled straight away against the deposits.
func TestLateSettleMovesNextRound(cur realm, t *testing.T) {
	reset()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(0))
	id := CreateCircle(cross(cur), "Late", gnot1, 3, 60, 2, ModeOrder, 0, "")
	for _, m := range []address{alice, bob, carol} {
		testing.SetRealm(testing.NewUserRealm(m))
		testing.SetOriginSend(coins(2 * gnot1))
		Join(cross(cur), id)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(gnot1))
	Pay(cross(cur), id)

	secondsPass(300) // past the scheduled close of rounds 1, 2 and 3
	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(0))
	Settle(cross(cur), id) // round 1: bob and carol covered once each
	c := mustGet(id)
	uassert.Equal(t, gnot1, c.members[1].deposit)
	uassert.Equal(t, gnot1, c.members[2].deposit)

	// round 2 is open again and cannot be settled before everyone had time to pay
	uassert.AbortsContains(t, cur, "is due in", func() { Settle(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(gnot1))
	Pay(cross(cur), id)

	secondsPass(65)
	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(0))
	Settle(cross(cur), id) // round 2: only alice and carol missed it
	uassert.Equal(t, gnot1, c.members[0].deposit)
	uassert.Equal(t, gnot1, c.members[1].deposit)
	uassert.Equal(t, int64(0), c.members[2].deposit)
	uassert.Equal(t, 2, c.settled)
}

// Only members who put in the whole contribution share the winning bid.
func TestDividendOnlyForFullContribution(cur realm, t *testing.T) {
	r := &round{
		paid:    []bool{true, false, false, false},
		covered: []int64{0, gnot1, 400_000, 0},
		missing: []int64{0, 0, 600_000, gnot1},
	}
	uassert.True(t, r.earnsDividend(0))  // paid
	uassert.True(t, r.earnsDividend(1))  // deposit covered all of it
	uassert.False(t, r.earnsDividend(2)) // deposit covered part of it
	uassert.False(t, r.earnsDividend(3)) // nothing
}

// Calls that do not take coins refuse them instead of keeping them.
func TestCoinsRejected(cur realm, t *testing.T) {
	reset()
	fundRealm()
	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(5))
	uassert.AbortsContains(t, cur, "does not take coins", func() { CreateCircle(cross(cur), "x", gnot1, 2, 60, 0, ModeBid, 0, "") })
	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(0))
	forming := CreateCircle(cross(cur), "Forming", gnot1, 3, 60, 0, ModeBid, 0, "")
	id := CreateCircle(cross(cur), "Running", gnot1, 2, 60, 0, ModeBid, 0, "")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(0))
	Join(cross(cur), forming)
	for _, m := range []address{alice, bob} {
		testing.SetRealm(testing.NewUserRealm(m))
		testing.SetOriginSend(coins(0))
		Join(cross(cur), id)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(gnot1))
	Pay(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(5))
	uassert.AbortsContains(t, cur, "does not take coins", func() { Bid(cross(cur), id, 10) })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(5))
	uassert.AbortsContains(t, cur, "does not take coins", func() { Settle(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(org))
	testing.SetOriginSend(coins(5))
	uassert.AbortsContains(t, cur, "does not take coins", func() { Cancel(cross(cur), forming) })
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(5))
	uassert.AbortsContains(t, cur, "does not take coins", func() { Leave(cross(cur), forming) })
}
