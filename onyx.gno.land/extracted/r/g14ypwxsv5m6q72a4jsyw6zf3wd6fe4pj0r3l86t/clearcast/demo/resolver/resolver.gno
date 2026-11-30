// Package resolver is the second deliberately tiny consumer realm: a toy
// yes/no market ("will symbol be >= strike") that settles itself by
// reading r/clearcast/oracle instead of trusting a human to call it.
//
// It also shows the self-reporting pattern for the adoption leaderboard:
// since GetPrice is a free read, this realm logs its own usage to
// r/clearcast/registry when it settles — see oracle.gno's comment on why
// that write doesn't live inside GetPrice itself.
package resolver

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g14ypwxsv5m6q72a4jsyw6zf3wd6fe4pj0r3l86t/clearcast/oracle"
	"gno.land/r/g14ypwxsv5m6q72a4jsyw6zf3wd6fe4pj0r3l86t/clearcast/registry"
)

const selfPkgPath = "gno.land/r/g14ypwxsv5m6q72a4jsyw6zf3wd6fe4pj0r3l86t/clearcast/demo/resolver"

type market struct {
	Symbol    string
	Strike    int64
	Resolved  bool
	Outcome   bool // true = settled at or above strike
	SettledAt int64
}

var (
	markets    avl.Tree // key: market id string -> *market
	nextMarket uint64
)

// CreateMarket opens a toy market: "will Symbol be >= Strike when
// Resolve is called".
func CreateMarket(_ realm, symbol string, strike int64) (marketID uint64) {
	marketID = nextMarket
	nextMarket++
	markets.Set(key(marketID), &market{Symbol: symbol, Strike: strike})
	return marketID
}

// Resolve settles a market from the oracle's current aggregated price and
// logs this realm's usage on Clearcast's adoption registry.
func Resolve(cur realm, marketID uint64) (outcome bool) {
	v := markets.Get(key(marketID))
	if v == nil {
		panic("resolver: unknown market")
	}
	m := v.(*market)
	if m.Resolved {
		return m.Outcome
	}

	feed, ok := oracle.GetPrice(m.Symbol)
	if !ok {
		panic("resolver: oracle has no feed for this symbol yet")
	}

	m.Outcome = feed.Price >= m.Strike
	m.Resolved = true
	m.SettledAt = feed.Timestamp
	markets.Set(key(marketID), m)

	registry.Record(cross(cur), selfPkgPath, "oracle")
	return m.Outcome
}

func key(id uint64) string {
	return strconv.FormatUint(id, 10)
}

// Render shows every market so settlement is visible straight from
// gnoweb, with the oracle symbol each one reads from.
func Render(path string) string {
	out := "# Resolver — a Clearcast demo\n\n"
	out += "Toy yes/no markets settled from r/clearcast/oracle's live feed, not a human.\n\n"
	out += "| market | symbol | strike | outcome |\n"
	out += "|---|---|---|---|\n"

	empty := true
	markets.Iterate("", "", func(k string, val interface{}) bool {
		empty = false
		m := val.(*market)
		outcome := "pending"
		if m.Resolved {
			if m.Outcome {
				outcome = "YES (>= strike)"
			} else {
				outcome = "NO (< strike)"
			}
		}
		out += "| #" + k + " | " + m.Symbol + " | " + strconv.FormatInt(m.Strike, 10) + " | " + outcome + " |\n"
		return false
	})
	if empty {
		out += "| _no markets yet_ | | | |\n"
	}
	return out
}
