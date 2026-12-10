package lastcall

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nt/ufmt/v0"
)

// Buy buys qty contracts of a series at the house ask. Attach at least the
// cost in ugnot; any excess is refunded. maxCost protects against a price
// change between reading the page and signing.
func Buy(cur realm, seriesID string, qty int64, maxCost int64) {
	sent := requireUserPayment(cur)
	trader := cur.Previous().Address()
	if trader == adminAddr || trader == keeperAddr {
		panic("the house does not drink at its own bar")
	}
	if retired {
		panic("the bar is closing for good: buying is closed, selling and claiming still work")
	}
	if paused {
		panic("the bar is paused: buying is closed, selling and claiming still work")
	}
	requireBarOpen()
	s := requireTradable(seriesID)
	requireQty(qty)

	ask, _ := quote(s)
	cost := ask * qty
	if cost > maxCost {
		panic(ufmt.Sprintf("price moved: cost is %d ugnot, above your max of %d", cost, maxCost))
	}
	if cost > sent {
		panic(ufmt.Sprintf("not enough ugnot attached: cost is %d, you sent %d", cost, sent))
	}

	// Effects.
	pos := getPosition(trader, seriesID)
	if pos == nil {
		pos = &Position{Owner: trader, SeriesID: seriesID}
		positions.Set(positionKey(trader, seriesID), pos)
		indexPosition(trader, seriesID)
	}
	pos.Qty += qty
	pos.CostBasis += cost
	s.OpenQty += qty
	totalReserved += qty * s.MaxPayout()
	premiumsIn += cost
	getStats(trader).Trades++

	// Interactions.
	pay(banker.NewBanker(banker.BankerTypeRealmSend, cur), trader, sent-cost)
	assertSolvent()
	chain.Emit("Buy", "trader", trader.String(), "series", seriesID,
		"qty", itoa(qty), "cost", itoa(cost))
}

// Sell sells qty contracts back to the house at its bid. minProceeds
// protects against a price change between reading the page and signing.
func Sell(cur realm, seriesID string, qty int64, minProceeds int64) {
	requireNoCoins()
	trader := cur.Previous().Address()
	requireBarOpen()
	s := requireTradable(seriesID)
	requireQty(qty)
	pos := getPosition(trader, seriesID)
	if pos == nil || pos.Qty < qty {
		panic("you do not hold that many contracts")
	}

	_, bid := quote(s)
	proceeds := bid * qty
	if proceeds < minProceeds {
		panic(ufmt.Sprintf("price moved: proceeds are %d ugnot, below your min of %d", proceeds, minProceeds))
	}

	// Effects. Cost basis is released pro rata (average cost).
	basis := pos.CostBasis * qty / pos.Qty
	pos.Qty -= qty
	pos.CostBasis -= basis
	if pos.Qty == 0 {
		removePosition(trader, seriesID)
	}
	s.OpenQty -= qty
	totalReserved -= qty * s.MaxPayout()
	paidOut += proceeds
	st := getStats(trader)
	st.Paid += basis
	st.Received += proceeds
	st.Trades++

	// Interactions.
	pay(banker.NewBanker(banker.BankerTypeRealmSend, cur), trader, proceeds)
	assertSolvent()
	chain.Emit("Sell", "trader", trader.String(), "series", seriesID,
		"qty", itoa(qty), "proceeds", itoa(proceeds))
}

// Fund adds the attached ugnot to the vault. Anyone can deepen the house.
func Fund(cur realm) {
	sent := requireUserPayment(cur)
	if sent <= 0 {
		panic("attach some ugnot to fund the house")
	}
	chain.Emit("Fund", "from", cur.Previous().Address().String(), "amount", itoa(sent))
}

// SetPaused lets the admin stop new buys. It never blocks Sell, Claim or
// Abandon, so nobody's money can be locked by the admin.
func SetPaused(cur realm, p bool) {
	if cur.Previous().Address() != adminAddr {
		panic("only the admin can pause the bar")
	}
	paused = p
	chain.Emit("Paused", "paused", ufmt.Sprintf("%t", p))
}

// requireUserPayment returns the attached ugnot. Only a direct user call
// (maketx call) may attach coins: from a code realm or a `maketx run`
// script, OriginSend can describe coins that never reached this realm.
func requireUserPayment(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("call this function directly (maketx call), not through another realm or a script")
	}
	sent := unsafe.OriginSend()
	if len(sent) > 1 || (len(sent) == 1 && sent[0].Denom != denom) {
		panic("only ugnot is accepted")
	}
	return sent.AmountOf(denom)
}

// requireNoCoins rejects attached coins on functions that do not take any,
// so nobody loses funds by mistake.
func requireNoCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic("this function does not take coins")
	}
}

// requireBarOpen enforces "last call": no trade once the bell height is
// reached, so no trade can see the next price before it is revealed.
func requireBarOpen() {
	if abandoned || isHalted() {
		panic("the market is halted")
	}
	if runtime.ChainHeight() >= nextTickHeight() {
		panic("last call has passed, wait for the bell")
	}
}

func requireTradable(id string) *Series {
	s := getSeries(id)
	if s == nil {
		panic("unknown series: " + id)
	}
	if !isTradable(s) {
		panic("this series has expired")
	}
	return s
}

func requireQty(qty int64) {
	if qty < 1 || qty > maxQtyPerTx {
		panic(ufmt.Sprintf("quantity must be between 1 and %d", maxQtyPerTx))
	}
}

func itoa(n int64) string {
	return ufmt.Sprintf("%d", n)
}
