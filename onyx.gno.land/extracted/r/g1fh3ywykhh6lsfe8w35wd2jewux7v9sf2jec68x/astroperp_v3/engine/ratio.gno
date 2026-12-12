package engine

import (
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/oracle_adapter"
)

func extractFeedObs(packed, feedID string) string {
	if strings.Contains(packed, "|") {
		return parseBatchMap(packed)[feedID]
	}
	return packed
}

func absDiffInt64(a, b int64) int64 {
	var d uint64
	if a >= b {
		d = uint64(a) - uint64(b)
	} else {
		d = uint64(b) - uint64(a)
	}
	maxI64 := uint64(1<<63 - 1)
	if d > maxI64 {
		return int64(maxI64)
	}
	return int64(d)
}

func checkRatioSkew(cfg types.MarketConfig, baseTs, quoteTs int64) {
	if cfg.IsRatio() && cfg.MaxLegSkewSec > 0 && absDiffInt64(baseTs, quoteTs) > cfg.MaxLegSkewSec {
		panic(ErrRatioLegSkew)
	}
}

func computeSyntheticMarketPrice(cfg types.MarketConfig, basePD, quotePD types_v2.PriceData) types_v2.PriceData {
	if !cfg.IsRatio() {
		return basePD
	}
	checkRatioSkew(cfg, basePD.Timestamp, quotePD.Timestamp)
	ratio, effTs, ok := math.ComputeRatioPrice(
		basePD.Price,
		basePD.Timestamp,
		quotePD.Price,
		quotePD.Timestamp,
		cfg.MaxLegSkewSec,
	)
	if !ok {
		panic(ErrMathOverflow)
	}
	return types_v2.PriceData{
		Price:     ratio,
		Timestamp: effTs,
	}
}

func fetchAdapterPrice(cur realm, feedID, raw string, minTs, maxTs int64, requireLatestOrNewer bool) types_v2.PriceData {
	if requireLatestOrNewer {
		return oracle_adapter.VerifyLatestOrNewer(cross(cur), feedID, raw, minTs, maxTs, 0)
	}
	return oracle_adapter.VerifyAndFetch(cross(cur), feedID, raw, minTs, maxTs, 0)
}

func resolveMarketPrice(
	cur realm,
	cfg types.MarketConfig,
	packedFeedObs string,
	minTs int64,
	maxTs int64,
	requireLatestOrNewer bool,
) (synPD, basePD, quotePD types_v2.PriceData) {
	if !cfg.IsRatio() {
		raw := extractFeedObs(packedFeedObs, cfg.FeedID)
		pd := fetchAdapterPrice(cur, cfg.FeedID, raw, minTs, maxTs, requireLatestOrNewer)
		return pd, pd, types_v2.PriceData{}
	}
	m := parseBatchMap(packedFeedObs)
	baseRaw := m[cfg.FeedID]
	quoteRaw := m[cfg.QuoteFeedID]
	if baseRaw == "" || quoteRaw == "" {
		panic(ErrMissingPriceFeed)
	}
	basePD = fetchAdapterPrice(cur, cfg.FeedID, baseRaw, minTs, maxTs, requireLatestOrNewer)
	quotePD = fetchAdapterPrice(cur, cfg.QuoteFeedID, quoteRaw, minTs, maxTs, requireLatestOrNewer)
	synPD = computeSyntheticMarketPrice(cfg, basePD, quotePD)
	return synPD, basePD, quotePD
}

func resolveGnotPrice(
	cur realm,
	cfg types.MarketConfig,
	basePD types_v2.PriceData,
	quotePD types_v2.PriceData,
	packedGnotObs string,
	requireLatestOrNewer bool,
) uint64 {
	if cfg.FeedID == "GNOT/USD" {
		return basePD.Price
	}
	if cfg.QuoteFeedID == "GNOT/USD" {
		return quotePD.Price
	}
	raw := extractFeedObs(packedGnotObs, "GNOT/USD")
	return fetchAdapterPrice(cur, "GNOT/USD", raw, 0, 0, true).Price
}

func resolveFeedFromBatch(
	cur realm,
	feedID string,
	batchMap map[string]string,
	cache map[string]types_v2.PriceData,
) types_v2.PriceData {
	if pd, ok := cache[feedID]; ok {
		return pd
	}
	packed, found := batchMap[feedID]
	if !found || packed == "" {
		panic(ErrMissingPriceFeed)
	}
	pd := oracle_adapter.VerifyLatestOrNewer(cross(cur), feedID, packed, 0, 0, 0)
	cache[feedID] = pd
	return pd
}

func resolveFeedFromBatchStateless(
	feedID string,
	batchMap map[string]string,
	cache map[string]types_v2.PriceData,
) types_v2.PriceData {
	if pd, ok := cache[feedID]; ok {
		return pd
	}
	var pd types_v2.PriceData
	if packed, found := batchMap[feedID]; found && packed != "" {
		pd = oracle_adapter.VerifyStateless(feedID, packed, 0, 0, 0)
	} else if latest, ok := oracle_adapter.ReadLatestBestEffort(feedID); ok && latest.Price > 0 {
		pd = latest
	} else {
		panic(ErrMissingPriceFeed)
	}
	cache[feedID] = pd
	return pd
}
