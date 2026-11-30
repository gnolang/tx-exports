// Package oracle (deployed as r/clearcast/oracle) turns several attesters'
// signed submissions into one aggregated reading per symbol, rejecting
// outliers before they can move the result (see p/clearcast/feed).
package oracle

import (
	"strconv"

	"gno.land/p/g14ypwxsv5m6q72a4jsyw6zf3wd6fe4pj0r3l86t/clearcast/feed"
	"gno.land/p/g14ypwxsv5m6q72a4jsyw6zf3wd6fe4pj0r3l86t/clearcast/types"
	"gno.land/p/nt/avl/v0"
)

// MaxDeviationBps bounds how far a new submission may sit from the current
// aggregate before it is rejected outright, in basis points (10000 = 100%).
const MaxDeviationBps = 500 // 5%

type submissionSet struct {
	points map[string]int64 // attester address string -> price
}

var (
	feeds       avl.Tree // key: symbol -> *types.PriceFeed
	submissions avl.Tree // key: symbol -> *submissionSet
)

// Submit records one attester's reading for symbol. A submission outside
// MaxDeviationBps of the current aggregate is rejected before it ever
// reaches Median, so one bad or stale attester can only nudge the result,
// never swing it.
func Submit(cur realm, symbol string, price int64, timestamp int64) {
	if !cur.IsCurrent() {
		panic("clearcast/oracle: spoofed realm")
	}
	caller := cur.Previous().Address()
	if !isAttester(caller) {
		panic("clearcast/oracle: not a registered attester")
	}

	if existing := feeds.Get(symbol); existing != nil {
		ref := existing.(*types.PriceFeed).Price
		if !feed.WithinDeviation(price, ref, MaxDeviationBps) {
			panic("clearcast/oracle: submission outside deviation band")
		}
	}

	set := submissionSetFor(symbol)
	set.points[caller.String()] = price

	var all []int64
	for _, p := range set.points {
		all = append(all, p)
	}
	median, ok := feed.Median(all)
	if !ok {
		return
	}

	feeds.Set(symbol, &types.PriceFeed{
		Symbol:     symbol,
		Price:      median,
		Timestamp:  timestamp,
		Submitters: len(set.points),
	})
}

// GetPrice is a free, public read — deliberately not a crossing function,
// so any realm (or gnokey qrender) can call it without paying for a
// registry write it didn't ask for. Consumers that want to show up on the
// adoption leaderboard call registry.Record themselves (see
// r/clearcast/demo/resolver for the pattern).
func GetPrice(symbol string) (feedOut types.PriceFeed, ok bool) {
	v := feeds.Get(symbol)
	if v == nil {
		return types.PriceFeed{}, false
	}
	return *v.(*types.PriceFeed), true
}

func ListFeeds() []string {
	var out []string
	feeds.Iterate("", "", func(k string, _ interface{}) bool {
		out = append(out, k)
		return false
	})
	return out
}

func submissionSetFor(symbol string) *submissionSet {
	if v := submissions.Get(symbol); v != nil {
		return v.(*submissionSet)
	}
	set := &submissionSet{points: make(map[string]int64)}
	submissions.Set(symbol, set)
	return set
}

// Render shows every live feed so gnoweb is the whole UI for inspecting
// the oracle's current state.
func Render(path string) string {
	out := "# Clearcast Oracle\n\n"
	out += "Multi-attester price feeds, aggregated by median with an outlier band (see p/clearcast/feed).\n\n"
	out += "| symbol | price (1e8 fixed-point) | submitters | timestamp |\n"
	out += "|---|---|---|---|\n"

	empty := true
	feeds.Iterate("", "", func(k string, val interface{}) bool {
		empty = false
		f := val.(*types.PriceFeed)
		out += "| " + f.Symbol + " | " +
			strconv.FormatInt(f.Price, 10) + " | " +
			strconv.Itoa(f.Submitters) + " | " +
			strconv.FormatInt(f.Timestamp, 10) + " |\n"
		return false
	})
	if empty {
		out += "| _no feeds yet_ | | | |\n"
	}

	out += "\n## Attesters\n\n"
	out += "| address |\n"
	out += "|---|\n"
	attesterEmpty := true
	attesters.Iterate("", "", func(k string, _ interface{}) bool {
		attesterEmpty = false
		out += "| `" + k + "` |\n"
		return false
	})
	if attesterEmpty {
		out += "| _none registered yet_ |\n"
	}
	return out
}
