package vinalize

import "chain/runtime"

// Reports arrive from the resolver realm registered on the market. The market
// realm cannot import user packages, so resolution data crosses the boundary
// in this direction only: user code reads the target realm and reports here,
// and the caller's package path must be the one pinned at creation.
func Report(cur realm, marketID uint64, outcome string) {
	market, ok := marketByID(marketID)
	if !ok {
		panic("market not found")
	}
	if market.Status != MarketOpen {
		panic("market already settled")
	}
	if market.Resolver.Kind != ResolverExternalReport {
		panic("unregistered resolver")
	}
	if market.Resolver.Target != cur.Previous().PkgPath() {
		panic("unregistered resolver")
	}
	if runtime.ChainHeight() < market.CloseHeight {
		panic("settlement not ready")
	}
	if outcome != "yes" && outcome != "no" {
		panic("invalid outcome")
	}
	if market.ReportedOutcome != "" {
		panic("outcome already reported")
	}
	market.ReportedOutcome = outcome
	market.ReportedHeight = runtime.ChainHeight()
	markets.Set(marketKey(marketID), market)
}
