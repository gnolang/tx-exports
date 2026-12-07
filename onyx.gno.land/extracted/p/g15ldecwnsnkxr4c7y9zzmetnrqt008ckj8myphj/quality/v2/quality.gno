// Package quality decides whether a set of price quotes from independent
// sources can be trusted, and how much. It is pure: no state, no realm, no
// clock. The oracle realm passes the block time in.
//
// Prices are integers with a fixed number of decimals chosen by the caller
// (the oracle uses 8). The spread math multiplies by 10 000, so prices must
// stay below ~9e14 (9 million at 8 decimals).
package quality

// Quote is one source's last price for one asset.
type Quote struct {
	Source string // who measured it, e.g. "g1…/binance"
	Price  int64  // scaled integer, > 0
	Time   int64  // unix seconds when the source saw the price
	Doubt  int    // 0-100, how often the source has missed the market lately (see Judge)
}

// MaxDoubt: a source doubted more than this is left out until it agrees again.
// Three misses in a row cross it; a source that never missed has 0.
const MaxDoubt = 50

// Config holds the rules a set of quotes must pass.
type Config struct {
	MaxAge       int64 // seconds; an older quote is ignored
	MaxSpreadBps int64 // max (highest - lowest) / median, in basis points
	MinSources   int   // fresh quotes needed for a usable price
}

// DefaultConfig: three minutes of freshness (a reporter publishing every
// minute may miss one round), 1% spread, two sources.
func DefaultConfig() Config {
	return Config{MaxAge: 180, MaxSpreadBps: 100, MinSources: 2}
}

// Validate reports the first rule that cannot work.
func (c Config) Validate() string {
	switch {
	case c.MaxAge <= 0:
		return "max age must be positive"
	case c.MaxSpreadBps <= 0:
		return "max spread must be positive"
	case c.MinSources < 1:
		return "min sources must be at least 1"
	}
	return ""
}

// Result is the verdict on a set of quotes at one moment.
type Result struct {
	Price      int64  // median of the fresh quotes; 0 when there are none
	Time       int64  // newest fresh quote
	Fresh      int    // quotes young enough to use
	Total      int    // quotes given
	SpreadBps  int64  // disagreement among the fresh quotes
	Confidence int    // 0-100: coverage × agreement
	OK         bool   // safe to act on
	Reason     string // why not OK; empty when OK
}

// Evaluate applies cfg to quotes at time now.
//
// Only usable quotes count: positive, fresh, and from a source not in doubt
// (Doubt <= MaxDoubt). Confidence is coverage (usable / total) times
// agreement, where agreement is 100 at zero spread, 50 at MaxSpreadBps and 0
// at twice that. A price is OK when enough sources are usable and they agree
// within MaxSpreadBps.
func Evaluate(quotes []Quote, now int64, cfg Config) Result {
	r := Result{Total: len(quotes)}
	var prices []int64
	for _, q := range quotes {
		if !usable(q, now, cfg) {
			continue
		}
		prices = insertSorted(prices, q.Price)
		if q.Time > r.Time {
			r.Time = q.Time
		}
	}
	r.Fresh = len(prices)
	if r.Fresh == 0 {
		r.Reason = "no fresh quotes"
		return r
	}
	r.Price = Median(prices)
	r.SpreadBps = (prices[len(prices)-1] - prices[0]) * 10000 / r.Price

	agreement := 100 - r.SpreadBps*50/cfg.MaxSpreadBps
	if agreement < 0 {
		agreement = 0
	}
	r.Confidence = int(int64(r.Fresh*100/r.Total) * agreement / 100)

	switch {
	case r.Fresh < cfg.MinSources:
		r.Reason = "too few fresh sources"
	case r.SpreadBps > cfg.MaxSpreadBps:
		r.Reason = "sources disagree"
	default:
		r.OK = true
	}
	return r
}

// Reference is the price source is judged against: the median of its own
// fresh quote and the other usable quotes. Its own quote counts even when in
// doubt, so a fixed source can earn its place back; ok is false with fewer
// than two others, because then nobody can tell which side is wrong.
func Reference(quotes []Quote, source string, now int64, cfg Config) (price int64, ok bool) {
	var prices []int64
	others := 0
	for _, q := range quotes {
		self := q.Source == source
		if self {
			q.Doubt = 0
		}
		if !usable(q, now, cfg) {
			continue
		}
		prices = insertSorted(prices, q.Price)
		if !self {
			others++
		}
	}
	if others < 2 {
		return 0, false
	}
	return Median(prices), true
}

// Agrees reports whether price is within cfg.MaxSpreadBps of reference, the
// same tolerance the sources must keep among themselves.
func Agrees(price, reference int64, cfg Config) bool {
	diff := price - reference
	if diff < 0 {
		diff = -diff
	}
	return diff*10000/reference <= cfg.MaxSpreadBps
}

// Judge moves doubt a quarter of the way towards 0 when the source agreed
// and towards 100 when it missed, at least one point per call. Recent
// behaviour weighs most, so a source that is fixed earns its place back.
func Judge(doubt int, agreed bool) int {
	target := 100
	if agreed {
		target = 0
	}
	step := (target - doubt) / 4
	switch {
	case step == 0 && target > doubt:
		step = 1
	case step == 0 && target < doubt:
		step = -1
	}
	return doubt + step
}

// usable: a positive, fresh quote from a source that is not in doubt.
func usable(q Quote, now int64, cfg Config) bool {
	return q.Price > 0 && now-q.Time <= cfg.MaxAge && q.Doubt <= MaxDoubt
}

// Median of sorted, non-empty values; for an even count, the mean of the two
// middle values, computed without overflow.
func Median(sorted []int64) int64 {
	n := len(sorted)
	if n%2 == 1 {
		return sorted[n/2]
	}
	a, b := sorted[n/2-1], sorted[n/2]
	return a/2 + b/2 + (a%2+b%2)/2
}

// insertSorted adds v keeping s ascending; quote sets are a handful of items.
func insertSorted(s []int64, v int64) []int64 {
	i := len(s)
	s = append(s, v)
	for ; i > 0 && s[i-1] > v; i-- {
		s[i] = s[i-1]
	}
	s[i] = v
	return s
}
