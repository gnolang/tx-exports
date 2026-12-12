package engine

import (
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/lp_vault"
)

type skewFeeResult struct {
	feeUSD           uint64
	cowFeeSavedUSD   uint64
	skewFeeWaivedUSD uint64
	makerRebateUSD   uint64
	reducingUSD      uint64
}

// applySkewFeeAdjustment layers counter-skew fee discounts and negative-fee maker rebates
// onto FLAT trades without double-counting CoW fee discounts or granting rebates on matched flow.
func applySkewFeeAdjustment(
	cfg types.MarketConfig,
	feeMode string,
	notionalUSD uint64,
	sizeDeltaUSD uint64,
	longOI uint64,
	shortOI uint64,
	isBuy bool,
	ovActive bool,
	baseAfterCowUSD uint64,
	baseFeeUSD uint64,
	cowMatchedUSD uint64,
) (skewFeeResult, bool) {
	reducingUSD := math.SkewReducingPortion(longOI, shortOI, isBuy, sizeDeltaUSD)
	if types.EffectiveFeeMode(feeMode) == types.FeeModePnLShare {
		return skewFeeResult{
			feeUSD:      baseAfterCowUSD,
			reducingUSD: reducingUSD,
		}, true
	}

	var cowSaved uint64
	if baseFeeUSD > baseAfterCowUSD {
		cowSaved = baseFeeUSD - baseAfterCowUSD
	}

	if cfg.CounterSkewFeeDiscountBps == 0 && cfg.CounterSkewMakerRebateBps == 0 {
		return skewFeeResult{
			feeUSD:         baseAfterCowUSD,
			cowFeeSavedUSD: cowSaved,
			reducingUSD:    reducingUSD,
		}, true
	}

	var eligibleNotional uint64
	if sizeDeltaUSD > 0 && reducingUSD > 0 && notionalUSD > 0 {
		var ok bool
		eligibleNotional, ok = fp.MulDiv64Floor(notionalUSD, reducingUSD, sizeDeltaUSD)
		if !ok {
			return skewFeeResult{}, false
		}
	}

	if ovActive {
		var unmatched uint64
		if notionalUSD > cowMatchedUSD {
			unmatched = notionalUSD - cowMatchedUSD
		}
		if eligibleNotional > unmatched {
			eligibleNotional = unmatched
		}
	}

	skewFeeUSD, makerRebateUSD, ok := math.CounterSkewFeeAndRebate(
		notionalUSD,
		eligibleNotional,
		cfg.TakerFeeBps,
		cfg.CounterSkewFeeDiscountBps,
		cfg.CounterSkewMakerRebateBps,
	)
	if !ok {
		return skewFeeResult{}, false
	}

	res := skewFeeResult{
		makerRebateUSD: makerRebateUSD,
		reducingUSD:    reducingUSD,
	}
	if skewFeeUSD < baseAfterCowUSD {
		res.feeUSD = skewFeeUSD
		if baseFeeUSD > skewFeeUSD {
			res.skewFeeWaivedUSD = baseFeeUSD - skewFeeUSD
		}
	} else {
		res.feeUSD = baseAfterCowUSD
		res.cowFeeSavedUSD = cowSaved
	}
	return res, true
}

func isFullCounterSkewOpen(feeMode string, sizeDeltaUSD, reducingUSD, cowMatchedUSD uint64, ovActive bool) bool {
	return types.EffectiveFeeMode(feeMode) == types.FeeModeFlat &&
		sizeDeltaUSD > 0 &&
		reducingUSD == sizeDeltaUSD &&
		(!ovActive || cowMatchedUSD == 0)
}

func payRebateAusdc(cur realm, trader address, amountUSD uint64) uint64 {
	tokens := fp.Usd8ToTokens6Floor(amountUSD)
	if tokens == 0 {
		return 0
	}
	paid := lp_vault.PayLossRebateAusdc(cross(cur), trader, tokens)
	paidUSD, _ := fp.Tokens6ToUsd8(paid)
	return paidUSD
}

func divertCollectedFunding(cur realm, cfg types.MarketConfig, collateralDenom string, badDebt uint64, fundOwed types_v2.I128) {
	if collateralDenom != types.CollateralAUSDC || badDebt > 0 || cfg.LossRebateFundingSplitBps == 0 {
		return
	}
	if !fundOwed.IsPos() || fundOwed.Mag.Hi != 0 {
		return
	}
	fundAusdc := fp.Usd8ToTokens6Floor(fundOwed.Mag.Lo)
	divert, ok := fp.MulDiv64Floor(fundAusdc, cfg.LossRebateFundingSplitBps, fp.BpsScale)
	if ok && divert > 0 {
		lp_vault.DivertLPToLossRebate(cross(cur), divert)
	}
}
