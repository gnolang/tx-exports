package lastcall

// Desk risk controls for perps. The desk/pool is the counterparty, so unbounded
// one-sided open interest would put the liquidity pool at unbounded directional
// risk. Two guards, both pool-protecting and both standard on pool-backed perp
// desks (GMX v2, Ostium, gTrade):
//   - per-market open-interest caps, long and short tracked separately;
//   - per-asset max leverage (can be lowered below the global 10x per market).
// All notional is micro-USD, measured at entry price.

import "gno.land/p/nt/ufmt/v0"

const (
	defaultOICap      = 250_000_000000 // $250,000 of open notional per side, per market
	closedMaxLeverage = 2
	skewImpactMaxBps  = 100            // max +/-1.00% skew price impact on entry
	skewScaleK        = 500_000_000000 // $500,000: net skew at which impact reaches the max
	acctOIDivisor     = 5
	deleverPasses     = 3
)

var (
	oiLong   = map[string]int64{} // open long notional (micro-USD, at entry) per ticker
	oiShort  = map[string]int64{} // open short notional per ticker
	oiCapOv  = map[string]int64{} // per-ticker per-side cap override; 0 => default
	maxLevOv = map[string]int64{} // per-ticker max leverage override; 0 => global maxLeverage
	acctOI   = map[string]int64{}
	skewSnap = map[string][2]int64{}
	snapSeq  = map[string]int64{}
	ownFlow  = map[string][2]int64{}
)

func oiCap(ticker string) int64 {
	if c := oiCapOv[ticker]; c > 0 {
		return c
	}
	return defaultOICap
}

// openLevOf is the leverage ceiling for a market while it trades: a per-asset
// override if set, otherwise the global maxLeverage. Overrides may only lower it.
func openLevOf(ticker string) int64 {
	if l := maxLevOv[ticker]; l > 0 {
		return l
	}
	return maxLeverage
}

// maxLevOf is the ceiling a new position gets right now. While the stock market
// is closed the quote cannot move, but the next open can gap, so new exposure is
// held to closedMaxLeverage until a price observed after the open.
func maxLevOf(ticker string) int64 {
	if l := openLevOf(ticker); l <= closedMaxLeverage || (marketOpen && pricedAfter(ticker, openedAt)) {
		return l
	}
	return closedMaxLeverage
}

func sideOI(ticker string, isLong bool) int64 {
	if isLong {
		return oiLong[ticker]
	}
	return oiShort[ticker]
}

func acctKey(owner address, ticker string, isLong bool) string {
	return owner.String() + "/" + ticker + "/" + sideOf(isLong)
}

func acctCap(ticker string) int64 { return oiCap(ticker) / acctOIDivisor }

func holdsOtherSide(owner address, ticker string, isLong bool) bool {
	return acctOI[acctKey(owner, ticker, !isLong)] > 0
}

func overAcctCap(owner address, ticker string, isLong bool, notional int64) bool {
	return acctOI[acctKey(owner, ticker, isLong)]+notional > acctCap(ticker)
}

// AccountOIOf returns one account's open interest in a market and the cap each
// side has: long,short,cap at 6 dp.
func AccountOIOf(owner address, ticker string) string {
	return ufmt.Sprintf("%d,%d,%d", acctOI[acctKey(owner, ticker, true)], acctOI[acctKey(owner, ticker, false)], acctCap(ticker))
}

func addOI(owner address, ticker string, isLong bool, notional int64) {
	k := acctKey(owner, ticker, isLong)
	acctOI[k] += notional
	if _, ok := skewSnap[ticker]; ok {
		ownFlow[k] = [2]int64{snapSeq[ticker], flowSincePrice(k, ticker) + notional}
	}
	if isLong {
		oiLong[ticker] += notional
	} else {
		oiShort[ticker] += notional
	}
}

func subOI(owner address, ticker string, isLong bool, notional int64) {
	k := acctKey(owner, ticker, isLong)
	if acctOI[k] -= notional; acctOI[k] <= 0 {
		delete(acctOI, k)
	}
	if isLong {
		oiLong[ticker] = floorZero(oiLong[ticker] - notional)
	} else {
		oiShort[ticker] = floorZero(oiShort[ticker] - notional)
	}
}

func floorZero(v int64) int64 {
	if v < 0 {
		return 0
	}
	return v
}

// --- admin config ---

// SetOICap sets the per-side open-interest cap for a market (micro-USD). 0 restores
// the default.
func SetOICap(cur realm, ticker string, perSide int64) {
	assertAdmin(cur)
	if perSide < 0 {
		panic("desk: cap must be >= 0")
	}
	oiCapOv[ticker] = perSide
}

// SetMaxLev lowers (never raises) the max leverage for a market. 0 restores the
// global default.
func SetMaxLev(cur realm, ticker string, lev int64) {
	assertAdmin(cur)
	if lev < 0 || lev > maxLeverage {
		panic("desk: leverage out of range")
	}
	maxLevOv[ticker] = lev
}

// --- reads ---

// OIOf returns a market's open-interest state, comma-separated:
// oiLong,oiShort,capPerSide,maxLev  (notional micro-USD; maxLev a plain integer).
func OIOf(ticker string) string {
	return ufmt.Sprintf("%d,%d,%d,%d", oiLong[ticker], oiShort[ticker], oiCap(ticker), maxLevOf(ticker))
}

// --- skew-priced entry ---
// A desk with no order book discourages one-sided books by pricing open interest:
// a trade that deepens the long/short imbalance fills at a worse entry. Only the
// entry price is adjusted; mark stays the oracle, so the impact is realized as the
// position's starting PnL.

// skewImpactBps is the entry price impact in bps for opening `notional` on
// `isLong`: the opener pays when they deepen the skew and fills at the oracle
// price when they balance it. A rebate would let an instant round trip profit.
// Every fill on one price sees the skew as it stood when that price formed plus
// what the same account already opened on that side since, so the order in
// which different accounts are filled cannot change their entries and splitting
// one account's order into many does not avoid the impact.
func skewImpactBps(owner address, ticker string, isLong bool, notional int64) int64 {
	long, short := oiLong[ticker], oiShort[ticker]
	own := int64(0)
	if s, ok := skewSnap[ticker]; ok {
		long, short = s[0], s[1]
		own = flowSincePrice(acctKey(owner, ticker, isLong), ticker)
	}
	before := long - short
	if !isLong {
		before = short - long
	}
	before += own
	mid := before + notional/2 // average skew the trade pushes through, on its side
	imp := skewImpactMaxBps * mid / skewScaleK
	if imp > skewImpactMaxBps {
		imp = skewImpactMaxBps
	}
	if imp < 0 {
		imp = 0
	}
	return imp
}

// skewEntry applies a bps impact to the oracle price to get the fill/entry price:
// a long fills higher and a short fills lower by `impBps` (worse when impBps > 0).
func snapSkew(ticker string) {
	skewSnap[ticker] = [2]int64{oiLong[ticker], oiShort[ticker]}
	snapSeq[ticker]++
}

func flowSincePrice(k, ticker string) int64 {
	if f, ok := ownFlow[k]; ok && f[0] == snapSeq[ticker] {
		return f[1]
	}
	return 0
}

func skewEntry(price, impBps int64, isLong bool) int64 {
	if isLong {
		return mulDiv(price, bpsDenom+impBps, bpsDenom)
	}
	return mulDiv(price, bpsDenom-impBps, bpsDenom)
}
