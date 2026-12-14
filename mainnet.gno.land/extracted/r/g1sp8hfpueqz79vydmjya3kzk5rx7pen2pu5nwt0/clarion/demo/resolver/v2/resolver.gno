// Package resolver is a small yes/no market that settles itself through
// Clarion Settle v2 instead of trusting anyone to call the outcome.
//
// A market asks "will symbol be at or above strike at block closeHeight?".
// Once that block has passed, anyone can call Resolve: Settle answers from
// the staked oracle's price at that block and keeps a proof page. Because
// this realm is the one asking, Settle credits it in r/clarion/registry.
package resolver

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
	settle "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/settle/v2"
	"chain/runtime"
)

type market struct {
	Symbol      string
	Strike      int64 // 8 decimals, like the oracle's prices
	CloseHeight int64
	Creator     address
	Resolved    bool
	Yes         bool
	Price       int64
	SettleID    uint64
}

var (
	markets    avl.Tree // padded id -> *market
	nextMarket uint64
)

const (
	maxSymbolLen = 32
	maxStrike    = int64(1) << 60
)

// CreateMarket opens a market on "symbol >= strike at closeHeight".
// closeHeight must be in the future, so nobody opens a market whose answer
// is already known.
func CreateMarket(cur realm, symbol string, strike int64, closeHeight int64) (marketID uint64) {
	if !cur.IsCurrent() {
		panic("resolver: spoofed realm")
	}
	if len(symbol) == 0 || len(symbol) > maxSymbolLen {
		panic("resolver: bad symbol")
	}
	if strike <= 0 || strike > maxStrike {
		panic("resolver: strike out of range")
	}
	if closeHeight <= runtime.ChainHeight() {
		panic("resolver: closeHeight must be in the future")
	}
	marketID = nextMarket
	nextMarket++
	markets.Set(key(marketID), &market{
		Symbol: symbol, Strike: strike, CloseHeight: closeHeight, Creator: cur.Previous().Address(),
	})
	return marketID
}

// Resolve settles a market through Clarion Settle. It panics until the
// close block has passed, or if the oracle had no fresh quorum price at
// that block. The first answer is final.
func Resolve(cur realm, marketID uint64) (yes bool, price int64, settleID uint64) {
	if !cur.IsCurrent() {
		panic("resolver: spoofed realm")
	}
	m := mustMarket(marketID)
	if m.Resolved {
		return m.Yes, m.Price, m.SettleID
	}
	yes, price, settleID = settle.Resolve(cross(cur), m.Symbol, m.Strike, m.CloseHeight)
	m.Resolved, m.Yes, m.Price, m.SettleID = true, yes, price, settleID
	return yes, price, settleID
}

// GetMarket returns a market as symbol|strike|closeHeight|resolved|yes|price|settleID.
func GetMarket(marketID uint64) (string, bool) {
	v := markets.Get(key(marketID))
	if v == nil {
		return "", false
	}
	m := v.(*market)
	return m.Symbol + "|" + i64(m.Strike) + "|" + i64(m.CloseHeight) + "|" + strconv.FormatBool(m.Resolved) + "|" +
		strconv.FormatBool(m.Yes) + "|" + i64(m.Price) + "|" + strconv.FormatUint(m.SettleID, 10), true
}

// MarketCount is how many markets have been opened.
func MarketCount() uint64 { return nextMarket }

func mustMarket(id uint64) *market {
	v := markets.Get(key(id))
	if v == nil {
		panic("resolver: unknown market")
	}
	return v.(*market)
}

func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func i64(v int64) string { return strconv.FormatInt(v, 10) }

// fixed prints an 8-decimal price, e.g. 3872019 -> 0.03872019.
func fixed(v int64) string {
	s := i64(v)
	for len(s) < 9 {
		s = "0" + s
	}
	return s[:len(s)-8] + "." + s[len(s)-8:]
}

// Render lists every market with its answer and a link to Settle's proof.
func Render(path string) string {
	out := "# Resolver, a Clarion demo market\n\n"
	out += "Yes/no markets settled by [Clarion Settle v2](/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/settle/v2) from the staked oracle's price at the close block. No one calls the outcome by hand.\n\n"
	out += "| market | question | answer | proof |\n|---|---|---|---|\n"
	empty := true
	markets.Iterate("", "", func(k string, val interface{}) bool {
		empty = false
		m := val.(*market)
		q := m.Symbol + " >= " + fixed(m.Strike) + " at block " + i64(m.CloseHeight)
		ans, proof := "open", ""
		if m.Resolved {
			ans = "NO (" + fixed(m.Price) + ")"
			if m.Yes {
				ans = "YES (" + fixed(m.Price) + ")"
			}
			sid := strconv.FormatUint(m.SettleID, 10)
			proof = "[resolution #" + sid + "](/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/settle/v2:" + sid + ")"
		}
		n, _ := strconv.ParseUint(k, 10, 64)
		out += "| #" + strconv.FormatUint(n, 10) + " | " + q + " | " + ans + " | " + proof + " |\n"
		return false
	})
	if empty {
		out += "| _no markets yet_ | | | |\n"
	}
	return out
}
