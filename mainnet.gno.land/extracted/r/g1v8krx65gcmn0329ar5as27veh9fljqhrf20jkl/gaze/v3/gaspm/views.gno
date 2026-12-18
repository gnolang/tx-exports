// Queries over the samples of a metric market.
//
// GasPM.sol answers how a metric behaved since a market opened. This file ports
// those queries and the paged market lookups.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// See docs/PORTING.md for the adaptation.
package gaspm

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
)

// AverageSince returns the average of the samples recorded after a market
// opened.
func AverageSince(marketId string) *uint256.Uint {
	_, avg, _, _ := metricsSince(getMarket(marketId))
	return avg
}

// AverageSinceHeight returns the average of the samples recorded after a height.
func AverageSinceHeight(height int64) *uint256.Uint {
	start := firstSample(func(o Observation) bool { return o.Height > height })
	_, avg, _, _ := intervalStats(start, sampleCount)
	return avg
}

// MaxSince returns the highest sample recorded after a market opened.
func MaxSince(marketId string) *uint256.Uint {
	_, _, max, _ := metricsSince(getMarket(marketId))
	return max
}

// MinSince returns the lowest sample recorded after a market opened.
func MinSince(marketId string) *uint256.Uint {
	_, _, _, min := metricsSince(getMarket(marketId))
	return min
}

// SpreadSince returns the spread of the samples recorded after a market opened.
func SpreadSince(marketId string) *uint256.Uint {
	_, _, max, min := metricsSince(getMarket(marketId))
	return math.Sub(max, min)
}

// InRangeSince reports whether every sample since a market opened stayed inside
// the band of the market. A market without a sample is not in range yet.
func InRangeSince(marketId string) bool {
	m := getMarket(marketId)
	count, _, max, min := metricsSince(m)
	if count == 0 {
		return false
	}
	return max.Lte(m.Upper) && min.Gte(m.Threshold)
}

// OutOfRangeSince reports whether a sample since the market opened left the
// band, or whether no sample exists yet.
func OutOfRangeSince(marketId string) bool {
	m := getMarket(marketId)
	count, _, max, min := metricsSince(m)
	if count == 0 {
		return true
	}
	return max.Gt(m.Upper) || min.Lt(m.Threshold)
}

// HigherThanStart reports whether the latest value is above the value that was
// recorded when the market opened.
func HigherThanStart(marketId string) bool {
	m := getMarket(marketId)
	return latest(endIndex(m)).Gt(m.StartValue)
}

// InRange reports whether the window statistics of a market stay inside its
// band.
func InRange(marketId string) bool {
	m := getMarket(marketId)
	count, _, max, min := windowMetrics(m)
	if count == 0 {
		return false
	}
	return max.Lte(m.Upper) && min.Gte(m.Threshold)
}

// OutOfRange reports whether the window statistics of a market left its band.
func OutOfRange(marketId string) bool {
	return !InRange(marketId)
}

// WindowAverage returns the average the evaluation of a market runs over.
func WindowAverage(marketId string) *uint256.Uint {
	_, avg, _, _ := windowMetrics(getMarket(marketId))
	return avg
}

// GetMarkets returns a page of market ids.
func GetMarkets(start, count int) []string {
	if count <= 0 {
		count = 50
	}
	out := []string{}
	for i := start; i < marketCount && len(out) < count; i++ {
		id, ok := MarketAt(i)
		if ok {
			out = append(out, id)
		}
	}
	return out
}

// MarketInfo is a copy of a market record for callers outside the realm.
type MarketInfo struct {
	MarketId    string
	Kind        Kind
	Threshold   *uint256.Uint
	Upper       *uint256.Uint
	Window      int
	CreatedAt   int64
	Windowed    bool
	StartValue  *uint256.Uint
	Resolved    bool
	Outcome     bool
	Description string
	Close       int64
}

// GetMarketInfos returns a page of market records.
func GetMarketInfos(start, count int) []MarketInfo {
	out := []MarketInfo{}
	for _, id := range GetMarkets(start, count) {
		out = append(out, marketInfoOf(id))
	}
	return out
}

// marketInfoOf copies a market record together with its lifecycle data.
func marketInfoOf(id string) MarketInfo {
	m := getMarket(id)
	live := pamm.MarketInfo(id)
	return MarketInfo{
		MarketId:    m.MarketId,
		Kind:        m.Kind,
		Threshold:   m.Threshold.Clone(),
		Upper:       m.Upper.Clone(),
		Window:      m.Window,
		CreatedAt:   m.CreatedAt,
		Windowed:    m.Windowed,
		StartValue:  m.StartValue.Clone(),
		Resolved:    m.Resolved,
		Outcome:     m.Outcome,
		Description: live.Description,
		Close:       live.Close,
	}
}

// GetAllMarketInfos returns every market record.
func GetAllMarketInfos() []MarketInfo {
	return GetMarketInfos(0, marketCount)
}

// KindName returns a readable name of a condition kind.
func KindName(kind Kind) string {
	switch kind {
	case GTE:
		return "gte"
	case LTE:
		return "lte"
	case RangeMarket:
		return "range"
	case SpreadMarket:
		return "spread"
	case AverageMarket:
		return "average"
	case Peak:
		return "peak"
	case Trough:
		return "trough"
	case VolatilityMarket:
		return "volatility"
	case StabilityMarket:
		return "stability"
	case SpotMarket:
		return "spot"
	case BreakoutMarket:
		return "breakout"
	case ComparisonMarket:
		return "comparison"
	}
	return "unknown"
}
