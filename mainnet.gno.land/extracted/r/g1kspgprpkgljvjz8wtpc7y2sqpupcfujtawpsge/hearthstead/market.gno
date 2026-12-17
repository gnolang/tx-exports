package hearthstead

import (
	"chain"
	"time"
)

// Once a Market stands, villagers within BoostRadius can swap resources through
// a constant-product town exchange (x * y = k with a 5% fee). The fee stays in
// the pool so liquidity deepens over time and round-trip arbitrage is impossible.

var defaultMarketPool = Bundle{Wood: 400, Stone: 260, Food: 400, Gold: 60}

const (
	marketFeeNum int64 = 95
	marketFeeDen int64 = 100
	maxSwapIn    int64 = 100000
)

var (
	marketPool  = defaultMarketPool
	marketSwaps int64
)

func swapQuoteRaw(give, want int, amount int64) int64 {
	if give == want || amount <= 0 || amount > maxSwapIn {
		return 0
	}
	inFee := amount * marketFeeNum
	den := marketPool[give]*marketFeeDen + inFee
	if den <= 0 {
		return 0
	}
	return (inFee * marketPool[want]) / den
}

// SwapQuote returns how much of wantRes you would receive for amount of giveRes.
func SwapQuote(giveRes, wantRes string, amount int64) int64 {
	g, ok1 := resByName(giveRes)
	w, ok2 := resByName(wantRes)
	if !ok1 || !ok2 {
		return 0
	}
	return swapQuoteRaw(g, w, amount)
}

// Swap exchanges resources at the Market's dynamic constant-product pool.
func Swap(cur realm, giveRes, wantRes string, amount int64) int64 {
	v := mustVillager(caller())
	mustBeInValley(v)
	now := time.Now()
	rollDay(now)
	if !hasBuilt(Market) {
		panic("Hearthstead has no market yet")
	}
	mustNotOweLate(v, now)
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	if countNear(Market, v.X, v.Y, BoostRadius) == 0 {
		panic("stand within " + itoa(BoostRadius) + " tiles of a market to swap")
	}
	g, ok := resByName(giveRes)
	if !ok {
		panic("give resource must be wood, stone, food or gold")
	}
	w, ok := resByName(wantRes)
	if !ok {
		panic("want resource must be wood, stone, food or gold")
	}
	if g == w {
		panic("choose two different resources")
	}
	if amount <= 0 || amount > maxSwapIn {
		panic("amount must be between 1 and " + i64(maxSwapIn))
	}
	if v.Res[g] < amount {
		panic("you only have " + i64(v.Res[g]) + " " + resNames[g])
	}
	out := swapQuoteRaw(g, w, amount)
	if out <= 0 {
		panic("trade is too small to receive any " + resNames[w])
	}
	v.Res[g] -= amount
	v.Res[w] += out
	marketPool[g] += amount
	marketPool[w] -= out
	marketSwaps++
	chain.Emit("Swap", "villager", v.Addr.String(), "give", resNames[g], "in", i64(amount), "want", resNames[w], "out", i64(out))
	return out
}

// Give sends resources directly from your inventory to another villager by name.
func Give(cur realm, toName, resource string, amount int64) {
	v := mustVillager(ownerOnly())
	now := time.Now()
	rollDay(now)
	noOpenLoan(v)
	if !validName(toName) {
		panic("unknown recipient")
	}
	dstAddr, ok := byName[lowerStr(toName)]
	if !ok {
		panic("nobody named " + toName)
	}
	if dstAddr == v.Addr {
		panic("you cannot give resources to yourself")
	}
	r, ok := resByName(resource)
	if !ok {
		panic("resource must be wood, stone, food or gold")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	if v.Res[r] < amount {
		panic("you only have " + i64(v.Res[r]) + " " + resNames[r])
	}
	dst := villagers[dstAddr]
	v.Res[r] -= amount
	dst.Res[r] += amount
	chain.Emit("Give", "from", v.Addr.String(), "to", dst.Addr.String(), "resource", resNames[r], "amount", i64(amount))
}
