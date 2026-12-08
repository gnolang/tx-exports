// Package tavern is Tavern Deeds: a Harberger-tax land grab on Gno.land.
//
// Each world has 144 plots and seats up to 50 holders; more worlds open as
// players arrive. Every owner names their own sale price, pays a
// small tax on that price into a shared pool, and must sell to anyone who
// pays it. The pool is paid out to everyone holding a plot.
//
// This file holds the public entry points. Each one reads the caller, the
// coins sent and the block height, runs the rule in engine.gno, then pays out.
package tavern

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nt/ufmt/v0"
)

// Buy claims an empty plot or buys an owned one, and sets your price for it.
// Send the cost plus a tax deposit; anything above the cost is your deposit.
// maxCost is the most you will pay for the plot (pass the price you saw):
// if its owner raises the price first, the buy fails and nothing is spent.
func Buy(cur realm, world, x, y int, newPrice, maxCost int64) {
	caller := userCaller(cur)
	requireOpen()
	must(enter(world - 1))
	out, err := buy(caller, x, y, newPrice, maxCost, sentUgnot(), runtime.ChainHeight())
	must(err)
	pay(cur, out)
	chain.Emit("Buy", "world", ufmt.Sprintf("%d", world), "x", ufmt.Sprintf("%d", x), "y", ufmt.Sprintf("%d", y),
		"buyer", caller.String(), "price", ufmt.Sprintf("%d", newPrice))
	wd.txCount++
}

// SetPrice changes the price of a plot you own. A higher price is safer from
// buyers but costs more tax.
func SetPrice(cur realm, world, x, y int, newPrice int64) {
	caller := userCaller(cur)
	requireOpen()
	mustView(world)
	requireNoSend()
	must(setPrice(caller, x, y, newPrice, runtime.ChainHeight()))
	chain.Emit("SetPrice", "x", ufmt.Sprintf("%d", x), "y", ufmt.Sprintf("%d", y),
		"price", ufmt.Sprintf("%d", newPrice))
	wd.txCount++
}

// TopUp adds the sent ugnot to a plot's tax deposit.
func TopUp(cur realm, world, x, y int) {
	caller := userCaller(cur)
	requireOpen()
	mustView(world)
	must(topUp(caller, x, y, sentUgnot(), runtime.ChainHeight()))
	wd.txCount++
}

// Withdraw takes part of a plot's deposit back.
func Withdraw(cur realm, world, x, y int, amount int64) {
	caller := userCaller(cur)
	requireOpen()
	mustView(world)
	requireNoSend()
	out, err := withdraw(caller, x, y, amount, runtime.ChainHeight())
	must(err)
	pay(cur, out)
	wd.txCount++
}

// Abandon gives up a plot and refunds its remaining deposit.
func Abandon(cur realm, world, x, y int) {
	caller := userCaller(cur)
	requireOpen()
	mustView(world)
	requireNoSend()
	out, err := abandon(caller, x, y, runtime.ChainHeight())
	must(err)
	pay(cur, out)
	wd.txCount++
}

// Decorate sets the emoji and short label shown on a plot you own.
func Decorate(cur realm, world, x, y int, emoji, label string) {
	caller := userCaller(cur)
	requireOpen()
	mustView(world)
	requireNoSend()
	must(decorate(caller, x, y, emoji, label, runtime.ChainHeight()))
	wd.txCount++
}

// Tend works a plot you own: it grows and the tend is counted. Gas only,
// no coins. This is the fast, tap-friendly action.
func Tend(cur realm, world, x, y int) {
	caller := userCaller(cur)
	requireOpen()
	mustView(world)
	requireNoSend()
	must(tend(caller, x, y, runtime.ChainHeight()))
	wd.txCount++
}

// Claim pays out all the dividends you have earned, in every world.
func Claim(cur realm) {
	caller := userCaller(cur)
	requireOpen()
	requireNoSend()
	seated := seatOf(caller) >= 0
	out, err := claim(caller, runtime.ChainHeight())
	must(err)
	pay(cur, out)
	chain.Emit("Claim", "owner", caller.String(), "amount", ufmt.Sprintf("%d", out[0].amount))
	if seated { // claim selected the caller's world; otherwise no world was touched
		wd.txCount++
	}
}

// Poke collects tax from every plot and forecloses any that ran out of deposit.
// Anyone may call it; it moves no coins.
func Poke(cur realm, world int) {
	userCaller(cur)
	requireOpen()
	requireNoSend()
	mustView(world)
	settleAll(runtime.ChainHeight())
	wd.txCount++
}

// Import copies lots from the old v4 village into world 1 (deployer only,
// before Seal). Send exactly the sum of the deposits. See migrate.gno.
func Import(cur realm, lots string) {
	caller := userCaller(cur)
	must(enter(0))
	n, err := importLots(caller, lots, sentUgnot(), runtime.ChainHeight())
	must(err)
	chain.Emit("Import", "lots", ufmt.Sprintf("%d", n))
}

// ImportHistory carries the old villages' lifetime counters and each
// player's lifetime earnings and tends into world 1 (deployer only, once,
// before Seal). It moves no coins. See migrate.gno.
func ImportHistory(cur realm, data string) {
	caller := userCaller(cur)
	requireNoSend()
	must(enter(0))
	n, err := importHistory(caller, data)
	must(err)
	chain.Emit("ImportHistory", "players", ufmt.Sprintf("%d", n))
}

// Seal ends the migration and opens the village to players. It cannot be undone.
func Seal(cur realm) {
	caller := userCaller(cur)
	requireNoSend()
	must(seal(caller))
	chain.Emit("Seal")
}

// Open reports whether the migration is sealed and the village is playable.
func Open() bool {
	return sealed
}

// ---- read-only getters for other realms and clients ----

// Pending is an estimate of what addr could claim now.
func Pending(addr address) int64 {
	return pendingFor(addr)
}

// HomeWorld is the world addr plays in (1-based): where it holds lots, or
// where a newcomer is seated.
func HomeWorld(addr address) int {
	return homeWorld(addr) + 1
}

// Worlds is how many worlds are open.
func Worlds() int {
	return len(worlds)
}

// PlotOwner returns the owner and price of a plot (empty owner if unowned).
func PlotOwner(world, x, y int) (address, int64) {
	i, err := index(x, y)
	if err != nil || !view(world-1) || wd.plots[i] == nil {
		return "", 0
	}
	return wd.plots[i].Owner, wd.plots[i].Price
}

// ---- plumbing ----

func userCaller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("Tavern Deeds only accepts direct calls from a user wallet")
	}
	return prev.Address()
}

func sentUgnot() int64 {
	var total int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom != Denom {
			panic("only " + Denom + " is accepted")
		}
		total += c.Amount
	}
	return total
}

func requireNoSend() {
	if sentUgnot() != 0 {
		panic("this action takes no coins; do not send any")
	}
}

func pay(cur realm, out []transfer) {
	if len(out) == 0 {
		return
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	self := cur.Address()
	for _, t := range out {
		if t.amount > 0 {
			bk.SendCoins(self, t.to, chain.NewCoins(chain.NewCoin(Denom, t.amount)))
		}
	}
}

// mustView selects an existing world (1-based) or panics.
func mustView(world int) {
	if !view(world - 1) {
		panic(ufmt.Sprintf("there is no world %d", world))
	}
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}
