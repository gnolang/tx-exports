// Package oracle (deployed as r/clarion/oracle) turns several attesters'
// signed submissions into one aggregated reading per symbol, rejecting
// outliers before they can move the result (see p/clarion/feed).
//
// v2 adds GetSubmissions (below) — the getter that exposes every
// attester's raw submitted price, not just the aggregate, so the
// dashboard's Proof Room can recompute feed.Median and feed.WithinDeviation
// client-side and check them against the stored result instead of trusting
// it. Nothing about Submit's logic changed; this is a purely additive read.
package oracle

import (
	"sort"
	"strconv"

	"gno.land/p/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/feed"
	"gno.land/p/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/types"
	"gno.land/p/nt/avl/v0"
)

// stringSlice implements sort.Interface over plain strings — Gno's sort
// package ships no sort.Strings/Slice (see go-gno-compatibility), the same
// reason p/clarion/feed builds int64Slice for Median and beacon's pool.gno
// builds addrSlice for its own address sorting.
type stringSlice []string

func (s stringSlice) Len() int           { return len(s) }
func (s stringSlice) Less(i, j int) bool { return s[i] < s[j] }
func (s stringSlice) Swap(i, j int)      { s[i], s[j] = s[j], s[i] }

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
		panic("clarion/oracle: spoofed realm")
	}
	caller := cur.Previous().Address()
	if !isAttester(caller) {
		panic("clarion/oracle: not a registered attester")
	}

	if existing := feeds.Get(symbol); existing != nil {
		ref := existing.(*types.PriceFeed).Price
		if !feed.WithinDeviation(price, ref, MaxDeviationBps) {
			panic("clarion/oracle: submission outside deviation band")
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
// r/clarion/demo/resolver for the pattern).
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

// GetSubmissions is a free, public read exposing every attester's raw
// submitted price for symbol — not just the aggregate GetPrice returns —
// as one plain string, "addr=price" pairs comma-separated and sorted by
// attester address, deliberately not a []string/[]int64 slice return: see
// beacon.gno's GetRequest in r/clarion/beacon for why a slice return
// rendered through vm/qeval is a risk this scaffold chose not to take. A
// client can split on "," then "=" and run p/clarion/feed's own Median
// and WithinDeviation itself and check the result instead of trusting it.
// Returns ok=false for a symbol nobody has submitted to yet.
func GetSubmissions(symbol string) (record string, ok bool) {
	v := submissions.Get(symbol)
	if v == nil {
		return "", false
	}
	set := v.(*submissionSet)
	var addrs []string
	for addr := range set.points {
		addrs = append(addrs, addr)
	}
	sort.Sort(stringSlice(addrs))

	for i, addr := range addrs {
		if i > 0 {
			record += ","
		}
		record += addr + "=" + strconv.FormatInt(set.points[addr], 10)
	}
	return record, true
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
	out := "# Clarion Oracle\n\n"
	out += "Multi-attester price feeds, aggregated by median with an outlier band (see p/clarion/feed).\n\n"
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
