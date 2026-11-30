// package vitadesk3 is a fully-collateralized stocks desk on gno.land.
//
// It is self-contained: it runs its own price feed (an off-chain bot pushes
// quotes from the desk key, trusted by caller address), issues a test-USD
// collateral token and synthetic stock tokens, and lets users trade them spot
// against the desk. There is no external oracle and no external liquidity —
// the desk is always the counterparty at its own quoted price.
//
// All amounts are integers. USD values are micro-USD (6 decimals):
// $190.42 -> 190420000. Token amounts use 6 decimals too, so one whole share
// is 1_000000 units and lines up 1:1 with the price scale.
package vitadesk3

import (
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	admin     address  // deployer; may rotate admin and updater, seed the reserve
	updater   address  // the off-chain price bot
	deskAddr  address  // this realm's own address — the escrow / reserve account
	nextTokID seqid.ID // unique id source for every grc20 token this realm mints
)

func init(cur realm) {
	admin = cur.Previous().Address()
	updater = admin
	deskAddr = cur.Address()
	initUSD(cur)    // create the tUSD collateral token
	initStocks(cur) // create the default synthetic stock markets
}

// --- admin ---

func SetAdmin(cur realm, a address) {
	assertAdmin(cur)
	if !a.IsValid() {
		panic("desk: invalid admin address")
	}
	admin = a
}

func SetUpdater(cur realm, u address) {
	assertAdmin(cur)
	if !u.IsValid() {
		panic("desk: invalid updater address")
	}
	updater = u
}

func Admin() address       { return admin }
func Updater() address     { return updater }
func DeskAddress() address { return deskAddr }

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("desk: admin only")
	}
}

func assertUpdater(cur realm) {
	if cur.Previous().Address() != updater {
		panic("desk: updater only")
	}
}

// --- price feed (own oracle, caller-auth) ---

// Price is quoted in micro-USD per whole share.
type Price struct {
	Value      int64 // micro-USD per share
	ObservedAt int64 // unix seconds observed off-chain by the bot
}

var prices = map[string]Price{}

// SetPrice is pushed by the off-chain bot (updater key) for one ticker.
func SetPrice(cur realm, ticker string, value int64, observedAt int64) {
	assertUpdater(cur)
	if value <= 0 {
		panic("desk: price must be positive")
	}
	prices[ticker] = Price{Value: value, ObservedAt: observedAt}
}

// GetPrice returns the last quote for a ticker. Panics if unknown.
func GetPrice(ticker string) (int64, int64) {
	p, ok := prices[ticker]
	if !ok {
		panic("desk: no price for " + ticker)
	}
	return p.Value, p.ObservedAt
}

// HasPrice reports whether a ticker has ever been quoted.
func HasPrice(ticker string) bool {
	_, ok := prices[ticker]
	return ok
}

// --- render ---

func Render(path string) string {
	out := "# Stocks desk\n\n"
	out += "## Markets\n\n"
	out += "| Ticker | Price (USD) | Supply |\n|---|---|---|\n"
	for _, t := range tickers {
		ps := "—"
		if p, ok := prices[t]; ok {
			ps = usdFmt(p.Value)
		}
		out += ufmt.Sprintf("| s%s | %s | %s |\n", t, ps, sharesFmt(stocks[t].token.TotalSupply()))
	}
	out += "\n## Desk\n\n"
	out += ufmt.Sprintf("* tUSD total supply: %s\n", usdFmt(usd.TotalSupply()))
	out += ufmt.Sprintf("* desk tUSD reserve: %s\n", usdFmt(usd.BalanceOf(deskAddr)))
	return out
}

// usdFmt formats micro-USD as a dollar string with two decimals.
func usdFmt(micro int64) string {
	neg := micro < 0
	if neg {
		micro = -micro
	}
	d := micro / 1000000
	c := (micro % 1000000) / 10000
	cs := ufmt.Sprintf("%d", c)
	if len(cs) == 1 {
		cs = "0" + cs
	}
	s := ufmt.Sprintf("$%d.%s", d, cs)
	if neg {
		s = "-" + s
	}
	return s
}

// sharesFmt formats a 6-decimal token amount as a share count.
func sharesFmt(units int64) string {
	neg := units < 0
	if neg {
		units = -units
	}
	d := units / 1000000
	f := units % 1000000
	fs := ufmt.Sprintf("%d", f)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	s := ufmt.Sprintf("%d.%s", d, fs)
	if neg {
		s = "-" + s
	}
	return s
}
