package vinalize_host

import (
	feed "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/feed"
	vinalize "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize"
)

// Vinalize host realm. A reference for other builders: it treats the Vinalize
// market realm and the feed realm as plain dependencies, opening and settling
// markets from its own functions and reading public prices and results.

func OpenMarket(cur realm, question string, closeHeight int64, resolverKind string, target string, targetAmount int64) uint64 {
	return vinalize.CreateMarket(cross(cur), question, closeHeight, resolverKind, target, targetAmount)
}

func SettleMarket(cur realm, marketID uint64) {
	vinalize.Settle(cross(cur), marketID)
}

func Markets() string {
	return vinalize.GetMarketsJSON()
}

func Market(marketID uint64) string {
	return vinalize.GetMarketJSON(marketID)
}

func Price(symbol string) (int64, uint8, int64, bool) {
	return feed.GetPrice(symbol)
}

func Result(matchID string) (string, int64, bool) {
	return feed.GetResult(matchID)
}
