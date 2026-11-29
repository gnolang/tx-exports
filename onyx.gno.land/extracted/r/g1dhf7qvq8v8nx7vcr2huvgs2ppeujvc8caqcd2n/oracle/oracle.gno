// Package oracle is the price feed for the stocks desk.
//
// There is no external oracle (Chainlink/Pyth) on gno.land, so the desk runs
// its own: an off-chain bot reads stock prices from a market-data API, then
// pushes them here from the desk's own key. The realm trusts the caller's
// address, not a cryptographic signature — only the authorized updater can
// write a price, enforced by cur.Previous().Address().
package oracle

import "strconv"

// Price is quoted in micro-USD (6 decimals): $190.42 -> 190420000.
type Price struct {
	Value      int64 // micro-USD
	ObservedAt int64 // unix seconds, as seen by the desk bot off-chain
}

var (
	admin   address
	updater address
	prices  = map[string]Price{}
)

func init(cur realm) {
	admin = cur.Previous().Address()
	updater = admin
}

// SetPrice is called by the desk bot to push a fresh quote.
func SetPrice(cur realm, ticker string, value int64, observedAt int64) {
	if cur.Previous().Address() != updater {
		panic("oracle: caller is not the updater")
	}
	if value <= 0 {
		panic("oracle: price must be positive")
	}
	prices[ticker] = Price{Value: value, ObservedAt: observedAt}
}

// GetPrice returns the last quote for a ticker. Panics if unknown.
func GetPrice(ticker string) (int64, int64) {
	p, ok := prices[ticker]
	if !ok {
		panic("oracle: unknown ticker " + ticker)
	}
	return p.Value, p.ObservedAt
}

// HasPrice reports whether a ticker has ever been quoted.
func HasPrice(ticker string) bool {
	_, ok := prices[ticker]
	return ok
}

// SetUpdater lets the admin rotate the bot key.
func SetUpdater(cur realm, newUpdater address) {
	if cur.Previous().Address() != admin {
		panic("oracle: only admin")
	}
	updater = newUpdater
}

// Render shows the live board on gnoweb.
func Render(path string) string {
	out := "# Stocks desk — price oracle\n\n"
	if len(prices) == 0 {
		return out + "_No prices yet._\n"
	}
	out += "| Ticker | Price (USD) | Observed (unix) |\n|---|---|---|\n"
	for ticker, p := range prices {
		out += "| " + ticker + " | " + usd(p.Value) + " | " + strconv.Itoa(int(p.ObservedAt)) + " |\n"
	}
	return out
}

// usd formats micro-USD as a dollar string with two decimals.
func usd(micro int64) string {
	dollars := micro / 1000000
	cents := (micro % 1000000) / 10000
	c := strconv.Itoa(int(cents))
	if len(c) == 1 {
		c = "0" + c
	}
	return "$" + strconv.Itoa(int(dollars)) + "." + c
}
