package clarity

import (
	"chain"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const oneGNOT uint64 = 1_000_000

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

// as makes `who` the caller of the next crossing call, with no coins attached.
func as(who address) {
	testing.SetOriginCaller(who)
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
}

// asPaying is `as` plus an attached payment. The test harness does not move
// coins, so we also credit the realm, mirroring what the chain does on-tx.
func asPaying(cur realm, who address, amt uint64) {
	testing.SetOriginCaller(who)
	testing.SetRealm(testing.NewUserRealm(who))
	c := chain.Coins{{Denom: "ugnot", Amount: int64(amt)}}
	testing.IssueCoins(cur.Address(), c)
	testing.SetOriginSend(c)
}

func newMarket(cur realm, creator address, resolver string) uint64 {
	as(creator)
	return CreateMarket(cross(cur), "Will it rain tomorrow?", "Resolves on the official forecast.",
		"Weather", "", now().Add(time.Hour).Unix(), resolver)
}

func TestCreateRejectsBadInput(cur realm, t *testing.T) {
	as(alice)
	ok := now().Add(time.Hour).Unix()
	uassert.AbortsContains(t, cur, "title must be", func() {
		CreateMarket(cross(cur), "   ", "", "", "", ok, "")
	})
	uassert.AbortsContains(t, cur, "end time must be at least", func() {
		CreateMarket(cross(cur), "x", "", "", "", now().Add(time.Minute).Unix(), "")
	})
	uassert.AbortsContains(t, cur, "within one year", func() {
		CreateMarket(cross(cur), "x", "", "", "", now().Add(2*MaxDuration).Unix(), "")
	})
	uassert.AbortsContains(t, cur, "invalid resolver", func() {
		CreateMarket(cross(cur), "x", "", "", "", ok, "not-an-address")
	})
}

func TestBuyUpdatesPoolsAndOdds(cur realm, t *testing.T) {
	id := newMarket(cur, alice, "")
	asPaying(cur, alice, 3*oneGNOT)
	BuyYes(cross(cur), id)
	asPaying(cur, bob, oneGNOT)
	BuyNo(cross(cur), id)

	m := mustMarket(id)
	uassert.Equal(t, 3*oneGNOT, m.YesPool)
	uassert.Equal(t, oneGNOT, m.NoPool)
	uassert.Equal(t, uint64(7500), m.YesBps())
	uassert.Equal(t, uint64(2), m.Traders)
	uassert.Equal(t, 2, len(m.trades))
	uassert.True(t, strings.Contains(MarketJSON(id), `"state":"open"`))
	uassert.True(t, strings.Contains(PositionJSON(id, string(alice)), `"yes":"3000000"`))
}

func TestBuyRules(cur realm, t *testing.T) {
	id := newMarket(cur, alice, "")

	asPaying(cur, alice, oneGNOT/2)
	uassert.AbortsContains(t, cur, "minimum stake", func() { BuyYes(cross(cur), id) })

	as(alice) // nothing attached
	uassert.AbortsContains(t, cur, "minimum stake", func() { BuyNo(cross(cur), id) })

	uassert.AbortsContains(t, cur, "market not found", func() { BuyYes(cross(cur), 9999) })

	clockOffset += 2 * time.Hour
	asPaying(cur, alice, oneGNOT)
	uassert.AbortsContains(t, cur, "not open", func() { BuyYes(cross(cur), id) })
}

func TestResolveAccessControl(cur realm, t *testing.T) {
	id := newMarket(cur, alice, "")

	as(alice)
	uassert.AbortsContains(t, cur, "not awaiting", func() { Resolve(cross(cur), id, true) })

	clockOffset += 2 * time.Hour
	as(bob)
	uassert.AbortsContains(t, cur, "only the resolver", func() { Resolve(cross(cur), id, true) })

	as(alice)
	Resolve(cross(cur), id, true)
	uassert.Equal(t, SideYes, mustMarket(id).Outcome)
	uassert.AbortsContains(t, cur, "not awaiting", func() { Resolve(cross(cur), id, false) })
}

func TestDesignatedResolver(cur realm, t *testing.T) {
	id := newMarket(cur, alice, string(bob))
	clockOffset += 2 * time.Hour

	as(alice) // the creator is NOT the resolver here
	uassert.AbortsContains(t, cur, "only the resolver", func() { Resolve(cross(cur), id, true) })

	as(bob)
	Resolve(cross(cur), id, false)
	uassert.Equal(t, SideNo, mustMarket(id).Outcome)
}

func TestClaimPaysWinnersProRata(cur realm, t *testing.T) {
	id := newMarket(cur, alice, "")
	asPaying(cur, alice, 3*oneGNOT)
	BuyYes(cross(cur), id)
	asPaying(cur, carol, oneGNOT)
	BuyYes(cross(cur), id)
	asPaying(cur, bob, 4*oneGNOT)
	BuyNo(cross(cur), id)

	as(alice)
	uassert.AbortsContains(t, cur, "not settled", func() { Claim(cross(cur), id) })

	clockOffset += 2 * time.Hour
	as(alice)
	Resolve(cross(cur), id, true)

	// Total pool 8 GNOT, Yes pool 4 GNOT: winners receive 2x their stake.
	uassert.Equal(t, 6*oneGNOT, Claim(cross(cur), id))
	as(carol)
	uassert.Equal(t, 2*oneGNOT, Claim(cross(cur), id))

	as(alice)
	uassert.AbortsContains(t, cur, "nothing to claim", func() { Claim(cross(cur), id) })
	as(bob) // loser
	uassert.AbortsContains(t, cur, "nothing to claim", func() { Claim(cross(cur), id) })
}

func TestVoidRefundsEveryone(cur realm, t *testing.T) {
	id := newMarket(cur, alice, "")
	asPaying(cur, alice, 2*oneGNOT)
	BuyYes(cross(cur), id)
	asPaying(cur, bob, 3*oneGNOT)
	BuyNo(cross(cur), id)

	clockOffset += 2*time.Hour + ResolveGrace
	as(alice)
	uassert.AbortsContains(t, cur, "not awaiting", func() { Resolve(cross(cur), id, true) })
	uassert.Equal(t, StateVoid, mustMarket(id).State(now()))

	uassert.Equal(t, 2*oneGNOT, Claim(cross(cur), id))
	as(bob)
	uassert.Equal(t, 3*oneGNOT, Claim(cross(cur), id))
}

func TestNobodyBackedWinnerRefunds(cur realm, t *testing.T) {
	id := newMarket(cur, alice, "")
	asPaying(cur, alice, 2*oneGNOT)
	BuyYes(cross(cur), id)

	clockOffset += 2 * time.Hour
	as(alice)
	Resolve(cross(cur), id, false) // No wins, but the No pool is empty
	uassert.Equal(t, 2*oneGNOT, Claim(cross(cur), id))
}

func TestViewsAreValidShapes(cur realm, t *testing.T) {
	id := newMarket(cur, alice, "")
	uassert.Equal(t, "null", MarketJSON(0))
	uassert.Equal(t, "[]", ActivityJSON(id))
	uassert.True(t, strings.HasPrefix(ListJSON(0, 5), `{"total":`))
	uassert.Equal(t, `"a\"b\n"`, jstr("a\"b\n"))
	uassert.True(t, strings.Contains(Render(""), "Clarity"))
	uassert.True(t, strings.Contains(Render("market/"+u(id)), "Rules"))
}
