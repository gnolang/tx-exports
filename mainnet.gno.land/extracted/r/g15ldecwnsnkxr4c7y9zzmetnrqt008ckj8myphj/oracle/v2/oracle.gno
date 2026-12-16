// Package oracle publishes crypto prices that Tekel reporters measure on
// exchanges, and checks them on-chain before anyone uses them: the median of
// independent sources, how fresh they are and how much they agree
// (gno.land/p/…/quality). A consumer gets the price with a confidence score
// and an OK flag, never a bare number.
//
// Every source also earns a trust score on-chain: a quote far from the median
// of the others raises its doubt, an agreeing one lowers it, and a source in
// doubt is left out until it agrees again. One feed that goes off-market
// cannot block the price, and it needs no admin to recover.
//
// Roles: the admin manages the reporter list and the rules; a reporter can
// only submit quotes. Every change of admin, reporters or rules is an event.
package oracle

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g15ldecwnsnkxr4c7y9zzmetnrqt008ckj8myphj/quality/v2"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
)

// Path is this realm's import path, as in gnomod.toml; the page shows it to
// developers. (This Gno version has no safe way to read it at run time.)
const Path = "gno.land/r/g15ldecwnsnkxr4c7y9zzmetnrqt008ckj8myphj/oracle/v2"

// Decimals of every price: 1 USD = 100000000.
const Decimals = 8

// Limits that keep storage and gas bounded.
const (
	maxAssets       = 32
	maxQuotesPerTx  = 8
	maxNameLen      = 24
	maxFutureSecond = 30 // a quote time this far ahead of the block is refused
)

var (
	admin     = ownable.NewWithAddress("g15ldecwnsnkxr4c7y9zzmetnrqt008ckj8myphj")
	reporters avl.Tree // address → *reporter
	rules     = quality.DefaultConfig()
	feeds     avl.Tree // asset ("BTC/USD") → *feed
)

// reporter is what the page shows about one reporter's health.
type reporter struct {
	last    int64 // block time of the last Submit; 0 = never
	submits int
}

// feed holds the last quote of every reporter/source pair for one asset.
type feed struct {
	quotes []quality.Quote
}

// --- reporter -----------------------------------------------------------------

// Submit records the caller's quotes for one asset. quotes is a comma list of
// source=price@unixSeconds, price scaled by Decimals:
//
//	binance=5951289000000@1733500000,kraken=5951100000000@1733499998
//
// A quote older than the one already stored for the same source is skipped.
func Submit(cur realm, asset, quotes string) {
	caller := callerOf(cur)
	v := reporters.Get(caller.String())
	if v == nil {
		panic("oracle: caller is not a reporter")
	}
	checkAsset(asset)
	now := time.Now().Unix()
	parsed := parseQuotes(quotes, now)

	f := feedFor(asset)
	prefix := caller.String() + "/"
	for _, q := range parsed {
		q.Source = prefix + q.Source
		if f.put(q) {
			f.judge(q.Source, now)
		}
	}
	rep := v.(*reporter)
	rep.last, rep.submits = now, rep.submits+1
}

// --- consumers ----------------------------------------------------------------

// GetPrice returns the checked price of asset now. Act on it only when ok is
// true; confidence (0-100) says how much the sources agree and cover.
func GetPrice(asset string) (price, at int64, confidence int, ok bool) {
	r := evaluate(asset)
	return r.Price, r.Time, r.Confidence, r.OK
}

// Check returns the full verdict, including why a price is not OK.
func Check(asset string) quality.Result {
	return evaluate(asset)
}

// --- admin --------------------------------------------------------------------

// AddReporter lets addr submit quotes.
func AddReporter(cur realm, addr address) {
	by := onlyAdmin(cur)
	if !addr.IsValid() {
		panic("oracle: invalid address")
	}
	if !reporters.Has(addr.String()) {
		reporters.Set(addr.String(), &reporter{})
		chain.Emit("ReporterAdded", "reporter", addr.String(), "by", by.String())
	}
}

// RemoveReporter revokes addr and drops its quotes at once, so a leaked
// reporter key stops counting immediately, not after the quotes go stale.
func RemoveReporter(cur realm, addr address) {
	by := onlyAdmin(cur)
	if _, removed := reporters.Remove(addr.String()); !removed {
		return
	}
	prefix := addr.String() + "/"
	feeds.Iterate("", "", func(_ string, v any) bool {
		v.(*feed).dropPrefix(prefix)
		return false
	})
	chain.Emit("ReporterRemoved", "reporter", addr.String(), "by", by.String())
}

// SetRules changes the quality rules for every asset.
func SetRules(cur realm, maxAgeSeconds, maxSpreadBps int64, minSources int) {
	by := onlyAdmin(cur)
	next := quality.Config{MaxAge: maxAgeSeconds, MaxSpreadBps: maxSpreadBps, MinSources: minSources}
	if msg := next.Validate(); msg != "" {
		panic("oracle: " + msg)
	}
	rules = next
	chain.Emit("RulesChanged",
		"max_age", strconv.FormatInt(maxAgeSeconds, 10),
		"max_spread_bps", strconv.FormatInt(maxSpreadBps, 10),
		"min_sources", strconv.Itoa(minSources),
		"by", by.String())
}

// TransferAdmin hands the admin role to next (event OwnershipTransfer).
func TransferAdmin(cur realm, next address) {
	if err := admin.TransferOwnership(0, cur, next); err != nil {
		panic("oracle: " + err.Error())
	}
}

// Admin returns the admin address; watchers compare it with the expected one.
func Admin() string { return admin.Owner().String() }

// Reporters returns the reporter addresses, comma separated.
func Reporters() string {
	var out []string
	reporters.Iterate("", "", func(addr string, _ any) bool {
		out = append(out, addr)
		return false
	})
	return strings.Join(out, ",")
}

// --- internals ----------------------------------------------------------------

// callerOf is the account or realm that called into this realm.
func callerOf(cur realm) address {
	if !cur.IsCurrent() {
		panic("oracle: spoofed realm")
	}
	return cur.Previous().Address()
}

func onlyAdmin(cur realm) address {
	caller := callerOf(cur)
	if !admin.OwnedBy(caller) {
		panic("oracle: caller is not the admin")
	}
	return caller
}

func evaluate(asset string) quality.Result {
	v := feeds.Get(asset)
	if v == nil {
		return quality.Result{Reason: "unknown asset"}
	}
	return v.(*feed).verdict(time.Now().Unix())
}

// verdict is the one place a feed is judged; GetPrice, Check and Render use it.
func (f *feed) verdict(now int64) quality.Result {
	return quality.Evaluate(f.quotes, now, rules)
}

func feedFor(asset string) *feed {
	if v := feeds.Get(asset); v != nil {
		return v.(*feed)
	}
	if feeds.Size() >= maxAssets {
		panic("oracle: too many assets")
	}
	f := &feed{}
	feeds.Set(asset, f)
	return f
}

// put stores q unless an equal or newer quote from the same source is there,
// keeping the source's doubt. It reports whether q was stored.
func (f *feed) put(q quality.Quote) bool {
	for i, old := range f.quotes {
		if old.Source == q.Source {
			if q.Time <= old.Time {
				return false
			}
			q.Doubt = old.Doubt
			f.quotes[i] = q
			return true
		}
	}
	f.quotes = append(f.quotes, q)
	return true
}

// judge updates the doubt on source from how its new quote compares with
// the others (quality.Reference); with too few others it changes nothing.
func (f *feed) judge(source string, now int64) {
	ref, ok := quality.Reference(f.quotes, source, now, rules)
	if !ok {
		return
	}
	for i := range f.quotes {
		if q := &f.quotes[i]; q.Source == source {
			q.Doubt = quality.Judge(q.Doubt, quality.Agrees(q.Price, ref, rules))
		}
	}
}

func (f *feed) dropPrefix(prefix string) {
	kept := f.quotes[:0]
	for _, q := range f.quotes {
		if !strings.HasPrefix(q.Source, prefix) {
			kept = append(kept, q)
		}
	}
	f.quotes = kept
}

// checkAsset accepts BASE/QUOTE in upper-case letters and digits.
func checkAsset(asset string) {
	base, quote, found := strings.Cut(asset, "/")
	if !found || !isName(base, 'A', 'Z') || !isName(quote, 'A', 'Z') {
		panic("oracle: asset must look like BTC/USD")
	}
}

// parseQuotes reads source=price@unix items; now bounds the quote times.
func parseQuotes(s string, now int64) []quality.Quote {
	items := strings.Split(s, ",")
	if s == "" || len(items) > maxQuotesPerTx {
		panic("oracle: between 1 and " + strconv.Itoa(maxQuotesPerTx) + " quotes per call")
	}
	out := make([]quality.Quote, 0, len(items))
	for _, item := range items {
		source, rest, ok1 := strings.Cut(item, "=")
		priceText, timeText, ok2 := strings.Cut(rest, "@")
		price, err1 := strconv.ParseInt(priceText, 10, 64)
		at, err2 := strconv.ParseInt(timeText, 10, 64)
		if !ok1 || !ok2 || err1 != nil || err2 != nil || !isName(source, 'a', 'z') || price <= 0 {
			panic("oracle: bad quote " + strconv.Quote(item))
		}
		if at > now+maxFutureSecond {
			panic("oracle: quote time is in the future: " + strconv.Quote(item))
		}
		out = append(out, quality.Quote{Source: source, Price: price, Time: at})
	}
	return out
}

// isName: 1..maxNameLen chars, letters in [lo, hi], digits, '-'.
func isName(s string, lo, hi byte) bool {
	if len(s) == 0 || len(s) > maxNameLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= lo && c <= hi) && !(c >= '0' && c <= '9') && c != '-' {
			return false
		}
	}
	return true
}
