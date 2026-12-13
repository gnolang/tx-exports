package lastcall

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var pkgAddr = chain.PackageAddress("gno.land/r/g1w0s6vs8mkurhphufhqt59u9rwwzg9qz94zm6tj/lastcall/v1")

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	mal   = testutils.TestAddress("mallory")
)

// Caller switching is inlined in each test body: testing.SetOriginCaller
// applies to the calling frame, so it cannot live in a helper function.
// To simulate `gnokey maketx call -send`, a test issues the coins to the
// realm (the bank moves them before the call runs) and sets OriginSend.

func isOpen(id uint64) bool {
	_, _, _, _, ok := OrderInfo(id)
	return ok
}

func openQty(id uint64) int64 {
	_, _, _, q, _ := OrderInfo(id)
	return q
}

func assertSolvent(t *testing.T) {
	lg, la := Liabilities()
	hg, ha := Holdings()
	uassert.True(t, hg >= lg, "ugnot shortfall")
	uassert.True(t, ha >= la, "ALE shortfall")
	// Nothing is ever lost or created inside the exchange.
	uassert.Equal(t, lg, hg, "ugnot held vs owed")
	uassert.Equal(t, la, ha, "ALE held vs owed")
}

func TestFullBatchLifecycle(cur realm, t *testing.T) {
	// Alice sells 300 ALE at >= 100.
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(alice)
	Faucet(cross(cur))
	uassert.Equal(t, int64(1000), FreeAle(alice))
	sellID := PlaceSell(cross(cur), 100, 300)
	uassert.Equal(t, int64(700), FreeAle(alice))

	// Bob deposits by attaching coins to the order itself and bids 200 @ <= 120.
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 100_000}})
	testing.SetOriginCaller(bob)
	bobID := PlaceBuy(cross(cur), 120, 200)
	uassert.Equal(t, int64(100_000-24_000), FreeGnot(bob))

	// Carol deposits first, then bids 200 @ <= 100.
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 50_000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 50_000}})
	testing.SetOriginCaller(carol)
	DepositGnot(cross(cur))
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(carol)
	carolID := PlaceBuy(cross(cur), 100, 200)
	uassert.Equal(t, int64(30_000), FreeGnot(carol))

	// Indicative: max volume is at 100 (300 traded), not 120 (200 traded).
	p, v := Indicative()
	uassert.Equal(t, int64(100), p)
	uassert.Equal(t, int64(300), v)

	// The batch cannot be settled before last call.
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(mal)
	uassert.AbortsContains(t, cur, "is open until block", func() { Settle(cross(cur)) })

	testing.SkipHeights(BatchBlocks)
	Settle(cross(cur))

	// One price for everyone: 100.
	uassert.Equal(t, int64(100), LastPrice())
	// Alice sold everything: 300 * 100.
	uassert.Equal(t, int64(30_000), FreeGnot(alice))
	uassert.Equal(t, int64(700), FreeAle(alice))
	uassert.False(t, isOpen(sellID))
	// Bob bid 120 but paid 100: the 20/unit difference is refunded.
	uassert.Equal(t, int64(200), FreeAle(bob))
	uassert.Equal(t, int64(76_000+200*20), FreeGnot(bob))
	uassert.False(t, isOpen(bobID))
	// Carol is at the marginal price and gets the remaining 100; 100 rest.
	uassert.Equal(t, int64(100), FreeAle(carol))
	uassert.Equal(t, int64(100), openQty(carolID))

	// Conservation: every deposited ugnot is either free or locked.
	lg, _ := Liabilities()
	uassert.Equal(t, int64(150_000), lg)
	assertSolvent(t)

	// History and pages.
	batch, _, cp, cv, ok := LastClearing()
	uassert.True(t, ok)
	uassert.Equal(t, int64(300), cv)
	uassert.Equal(t, int64(100), cp)
	home := Render("")
	uassert.True(t, strings.Contains(home, "Last clearing price: **100 ugnot / ALE**"), home)
	uassert.True(t, strings.Contains(home, "| 100 |  |"), "carol's resting bid shows in the ladder")
	batchPage := Render("batch/" + strconv.FormatInt(batch, 10))
	uassert.True(t, strings.Contains(batchPage, "**300 ALE traded at 100 ugnot each.**"), batchPage)
	acct := Render("account/" + carol.String())
	uassert.True(t, strings.Contains(acct, "| ugnot | 30000 | 10000 |"), acct)

	// Only the owner can cancel; cancelling unlocks funds.
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(mal)
	uassert.AbortsContains(t, cur, "not your order", func() { Cancel(cross(cur), carolID) })
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(carol)
	Cancel(cross(cur), carolID)
	uassert.Equal(t, int64(40_000), FreeGnot(carol))
	uassert.AbortsContains(t, cur, "is not open", func() { Cancel(cross(cur), carolID) })
	uassert.Equal(t, 0, OpenOrderCount())

	// Withdrawals.
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(bob)
	WithdrawGnot(cross(cur), 80_000)
	uassert.Equal(t, int64(0), FreeGnot(bob))
	WithdrawAle(cross(cur), 200)
	uassert.Equal(t, int64(0), FreeAle(bob))
	uassert.Equal(t, int64(200), Token.BalanceOf(bob))
	// And back in.
	DepositAle(cross(cur), 50)
	uassert.Equal(t, int64(50), FreeAle(bob))
	uassert.Equal(t, int64(150), Token.BalanceOf(bob))
	uassert.AbortsContains(t, cur, "insufficient balance", func() { WithdrawGnot(cross(cur), 1) })
	assertSolvent(t)
}

func TestCancelAfterLastCallIsTooLate(cur realm, t *testing.T) {
	// An order that was in a closed batch is settled before a cancel can run.
	dan := testutils.TestAddress("dan")
	erin := testutils.TestAddress("erin")
	testing.SkipHeights(BatchBlocks) // start from a fresh batch
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(dan)
	Faucet(cross(cur))
	sell := PlaceSell(cross(cur), 50, 10)
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 1_000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1_000}})
	testing.SetOriginCaller(erin)
	PlaceBuy(cross(cur), 60, 10)

	testing.SkipHeights(BatchBlocks)
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(dan)
	uassert.AbortsContains(t, cur, "is not open", func() { Cancel(cross(cur), sell) })
	uassert.Equal(t, int64(10), FreeAle(erin))
	uassert.Equal(t, int64(990), FreeAle(dan))
}

func TestOrderValidationAndLimits(cur realm, t *testing.T) {
	fay := testutils.TestAddress("fay")
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(fay)
	uassert.AbortsContains(t, cur, "price must be in", func() { PlaceSell(cross(cur), 0, 1) })
	uassert.AbortsContains(t, cur, "price must be in", func() { PlaceSell(cross(cur), MaxPrice+1, 1) })
	uassert.AbortsContains(t, cur, "qty must be in", func() { PlaceSell(cross(cur), 1, 0) })
	uassert.AbortsContains(t, cur, "insufficient balance", func() { PlaceSell(cross(cur), 1, 1) })
	uassert.AbortsContains(t, cur, "insufficient balance", func() { PlaceBuy(cross(cur), 1, 1) })
	uassert.AbortsContains(t, cur, "send ugnot", func() { DepositGnot(cross(cur)) })
	uassert.AbortsContains(t, cur, "amount must be positive", func() { WithdrawAle(cross(cur), 0) })

	Faucet(cross(cur))
	uassert.AbortsContains(t, cur, "faucet cooldown", func() { Faucet(cross(cur)) })

	for i := 0; i < MaxOrdersPerUser; i++ {
		PlaceSell(cross(cur), 1000, 1)
	}
	uassert.AbortsContains(t, cur, "open orders per account", func() { PlaceSell(cross(cur), 1000, 1) })

	testing.SetOriginSend(chain.Coins{{"uatom", 5}})
	testing.SetOriginCaller(fay)
	uassert.AbortsContains(t, cur, "only ugnot", func() { DepositGnot(cross(cur)) })
}

func TestIdleBookIsNotReCleared(cur realm, t *testing.T) {
	gil := testutils.TestAddress("gil")
	// Heights restart per test function but the realm's batch clock does
	// not: jump well past any batch an earlier test left open.
	testing.SkipHeights(10_000)
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(gil)
	Faucet(cross(cur))
	PlaceSell(cross(cur), 999_999, 5) // far from any bid: cannot cross

	// First close: the book changed, so it is cleared (and records no cross).
	testing.SkipHeights(BatchBlocks)
	Settle(cross(cur))
	n := len(history)
	uassert.Equal(t, int64(0), history[n-1].Volume)

	// Nothing added since: later closes roll the batch without re-clearing.
	b0, _ := CurrentBatch()
	testing.SkipHeights(BatchBlocks)
	Settle(cross(cur))
	testing.SkipHeights(BatchBlocks)
	Settle(cross(cur))
	b1, _ := CurrentBatch()
	uassert.Equal(t, b0+2, b1)
	uassert.Equal(t, n, len(history), "an unchanged book must not be cleared again")

	// A cancel cannot create a cross: still no clearing.
	id := PlaceSell(cross(cur), 999_998, 1)
	testing.SkipHeights(BatchBlocks)
	Settle(cross(cur)) // the new order makes this one clear
	uassert.Equal(t, n+1, len(history))
	Cancel(cross(cur), id)
	testing.SkipHeights(BatchBlocks)
	Settle(cross(cur))
	uassert.Equal(t, n+1, len(history))
}

func TestFullBookEvictsFurthestJunk(cur realm, t *testing.T) {
	testing.SkipHeights(1_000_000) // fresh batch, past anything left open
	type placed struct {
		who address
		id  uint64
	}
	var junk []placed
	for u := 0; OpenOrderCount() < MaxOpenOrders; u++ {
		who := testutils.TestAddress("junk" + strconv.Itoa(u))
		testing.SetOriginSend(nil)
		testing.SetOriginCaller(who)
		Faucet(cross(cur))
		for i := 0; i < MaxOrdersPerUser && OpenOrderCount() < MaxOpenOrders; i++ {
			junk = append(junk, placed{who, PlaceSell(cross(cur), MaxPrice, 1)})
		}
	}
	uassert.Equal(t, MaxOpenOrders, OpenOrderCount())
	newest := junk[len(junk)-1]
	before := FreeAle(newest.who)

	// More junk at the same absurd price is refused: it is not closer.
	spam := testutils.TestAddress("spammer")
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(spam)
	Faucet(cross(cur))
	uassert.AbortsContains(t, cur, "order book is full", func() { PlaceSell(cross(cur), MaxPrice, 1) })

	// A bid at the market gets in by evicting the newest junk order.
	hal := testutils.TestAddress("hal")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 10_000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 10_000}})
	testing.SetOriginCaller(hal)
	bid := PlaceBuy(cross(cur), LastPrice(), 10)
	uassert.True(t, isOpen(bid))
	uassert.False(t, isOpen(newest.id), "the newest of the furthest orders is evicted")
	uassert.Equal(t, before+1, FreeAle(newest.who), "the evicted seller gets the ALE back")
	uassert.Equal(t, MaxOpenOrders, OpenOrderCount())

	// Clean up so later tests start from a usable book.
	for _, j := range junk {
		if isOpen(j.id) {
			testing.SetOriginSend(nil)
			testing.SetOriginCaller(j.who)
			Cancel(cross(cur), j.id)
		}
	}
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(hal)
	Cancel(cross(cur), bid)
}

func TestRenderEmptyAndUnknown(cur realm, t *testing.T) {
	uassert.True(t, strings.Contains(Render("nope/x/y"), "404"))
	uassert.True(t, strings.Contains(Render("batch/abc"), "bad batch number"))
	uassert.True(t, strings.Contains(Render("batch/999999"), "not in the recent history"))
	uassert.True(t, strings.Contains(Render(""), "Why a batch auction?"))
}
