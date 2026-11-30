package vitadesk2

// Desk risk controls for perps. The desk/pool is the counterparty, so unbounded
// one-sided open interest would put the liquidity pool at unbounded directional
// risk. Two guards, both pool-protecting and both standard on pool-backed perp
// desks (GMX v2, Ostium, gTrade):
//   - per-market open-interest caps, long and short tracked separately;
//   - per-asset max leverage (can be lowered below the global 10x per market).
// All notional is micro-USD, measured at entry price.

import "gno.land/p/nt/ufmt/v0"

const defaultOICap = 250_000_000000 // $250,000 of open notional per side, per market

var (
	oiLong   = map[string]int64{} // open long notional (micro-USD, at entry) per ticker
	oiShort  = map[string]int64{} // open short notional per ticker
	oiCapOv  = map[string]int64{} // per-ticker per-side cap override; 0 => default
	maxLevOv = map[string]int64{} // per-ticker max leverage override; 0 => global maxLeverage
)

func oiCap(ticker string) int64 {
	if c := oiCapOv[ticker]; c > 0 {
		return c
	}
	return defaultOICap
}

// maxLevOf is the leverage ceiling for a market: a per-asset override if set,
// otherwise the global maxLeverage. Overrides may only lower it.
func maxLevOf(ticker string) int64 {
	if l := maxLevOv[ticker]; l > 0 {
		return l
	}
	return maxLeverage
}

func sideOI(ticker string, isLong bool) int64 {
	if isLong {
		return oiLong[ticker]
	}
	return oiShort[ticker]
}

func addOI(ticker string, isLong bool, notional int64) {
	if isLong {
		oiLong[ticker] += notional
	} else {
		oiShort[ticker] += notional
	}
}

func subOI(ticker string, isLong bool, notional int64) {
	if isLong {
		oiLong[ticker] -= notional
		if oiLong[ticker] < 0 {
			oiLong[ticker] = 0
		}
	} else {
		oiShort[ticker] -= notional
		if oiShort[ticker] < 0 {
			oiShort[ticker] = 0
		}
	}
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
