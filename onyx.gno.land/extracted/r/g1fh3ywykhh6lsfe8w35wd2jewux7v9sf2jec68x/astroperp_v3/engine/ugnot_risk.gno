package engine

import (
	"chain"
	"strconv"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/lp_vault"
)

func SetMarketUgnotOICaps(cur realm, marketID string, maxLongUgnotOIUSD, maxShortUgnotOIUSD uint64) {
	assertAdmin(cur)
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	rec.cfg.MaxUgnotLongOIUSD = maxLongUgnotOIUSD
	rec.cfg.MaxUgnotShortOIUSD = maxShortUgnotOIUSD
	chain.Emit(
		"MarketUgnotOICapsUpdated",
		"market_id", marketID,
		"max_ugnot_long_oi_usd", strconv.FormatUint(maxLongUgnotOIUSD, 10),
		"max_ugnot_short_oi_usd", strconv.FormatUint(maxShortUgnotOIUSD, 10),
	)
}

func totalUgnotGrossOI() (uint64, bool) {
	var total uint64
	for _, id := range marketIDs {
		rec, exists := getMarket(id)
		if !exists {
			continue
		}
		mktGross, ok1 := addU64(rec.state.LongUgnotSizeUSD, rec.state.ShortUgnotSizeUSD)
		if !ok1 {
			return 0, false
		}
		total, ok1 = addU64(total, mktGross)
		if !ok1 {
			return 0, false
		}
	}
	return total, true
}

func addMarketOI(rec *marketRecord, isLong bool, denom string, sizeUSD, sizeBase uint64) {
	if isLong {
		rec.state.LongSizeUSD = satAdd64(rec.state.LongSizeUSD, sizeUSD)
		rec.state.LongSizeBase = satAdd64(rec.state.LongSizeBase, sizeBase)
		if denom == types.CollateralUGNOT {
			rec.state.LongUgnotSizeUSD = satAdd64(rec.state.LongUgnotSizeUSD, sizeUSD)
		}
		return
	}
	rec.state.ShortSizeUSD = satAdd64(rec.state.ShortSizeUSD, sizeUSD)
	rec.state.ShortSizeBase = satAdd64(rec.state.ShortSizeBase, sizeBase)
	if denom == types.CollateralUGNOT {
		rec.state.ShortUgnotSizeUSD = satAdd64(rec.state.ShortUgnotSizeUSD, sizeUSD)
	}
}

func subMarketOI(rec *marketRecord, isLong bool, denom string, sizeUSD, sizeBase uint64) {
	if isLong {
		rec.state.LongSizeUSD = subSat64(rec.state.LongSizeUSD, sizeUSD)
		rec.state.LongSizeBase = subSat64(rec.state.LongSizeBase, sizeBase)
		if denom == types.CollateralUGNOT {
			rec.state.LongUgnotSizeUSD = subSat64(rec.state.LongUgnotSizeUSD, sizeUSD)
		}
		return
	}
	rec.state.ShortSizeUSD = subSat64(rec.state.ShortSizeUSD, sizeUSD)
	rec.state.ShortSizeBase = subSat64(rec.state.ShortSizeBase, sizeBase)
	if denom == types.CollateralUGNOT {
		rec.state.ShortUgnotSizeUSD = subSat64(rec.state.ShortUgnotSizeUSD, sizeUSD)
	}
}

func ugnotOpenCapExceeded(
	cfg types.MarketConfig,
	curMktUgnotLong uint64,
	curMktUgnotShort uint64,
	curTotalUgnotOI uint64,
	poolEqUSD uint64,
	isLong bool,
	denom string,
	deltaUSD uint64,
) bool {
	if denom != types.CollateralUGNOT || deltaUSD == 0 {
		return false
	}
	maxTres := lp_vault.MaxTreasuryUgnot()
	if maxTres > 0 && lp_vault.TreasuryUgnot() >= maxTres {
		return true
	}
	if isLong {
		nextLong, ok := addU64(curMktUgnotLong, deltaUSD)
		if !ok || (cfg.MaxUgnotLongOIUSD > 0 && nextLong > cfg.MaxUgnotLongOIUSD) {
			return true
		}
	} else {
		nextShort, ok := addU64(curMktUgnotShort, deltaUSD)
		if !ok || (cfg.MaxUgnotShortOIUSD > 0 && nextShort > cfg.MaxUgnotShortOIUSD) {
			return true
		}
	}
	maxBps := lp_vault.MaxUgnotOIBps()
	if maxBps > 0 {
		nextTotal, ok := addU64(curTotalUgnotOI, deltaUSD)
		if !ok {
			return true
		}
		if types_v2.Mul64(nextTotal, fp.BpsScale).Cmp(types_v2.Mul64(poolEqUSD, maxBps)) > 0 {
			return true
		}
	}
	return false
}
