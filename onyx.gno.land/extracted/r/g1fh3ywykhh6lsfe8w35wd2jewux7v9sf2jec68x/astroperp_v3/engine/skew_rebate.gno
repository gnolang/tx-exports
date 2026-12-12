package engine

import (
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/lp_vault"
)

type skewFeeResult struct {
	feeUSD           uint64
	cowFeeSavedUSD   uint64
	skewFeeWaivedUSD uint64
	makerRebateUSD   uint64
	reducingUSD      uint64
}

// applySkewFeeAdjustment layers counter-skew fee discounts and negative-fee maker rebates
// onto FLAT opens without double-counting CoW fee discounts or granting rebates on matched flow.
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
		unmatchedNotional := subSat64(notionalUSD, cowMatchedUSD)
		unmatchedSize := subSat64(sizeDeltaUSD, cowMatchedUSD)
		if eligibleNotional > unmatchedNotional {
			eligibleNotional = unmatchedNotional
		}
		if eligibleNotional > unmatchedSize {
			eligibleNotional = unmatchedSize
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
	if makerRebateUSD > 0 && eligibleNotional > reducingUSD {
		var rOk bool
		makerRebateUSD, rOk = fp.MulDiv64Floor(reducingUSD, cfg.CounterSkewMakerRebateBps, fp.BpsScale)
		if !rOk {
			return skewFeeResult{}, false
		}
	}

	res := skewFeeResult{
		reducingUSD: reducingUSD,
	}
	if skewFeeUSD < baseAfterCowUSD {
		res.feeUSD = skewFeeUSD
		res.makerRebateUSD = makerRebateUSD
		if baseFeeUSD > skewFeeUSD {
			res.skewFeeWaivedUSD = baseFeeUSD - skewFeeUSD
		}
	} else {
		res.feeUSD = baseAfterCowUSD
		res.cowFeeSavedUSD = cowSaved
		res.makerRebateUSD = 0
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

func calcDivertFundingAusdc(cfg types.MarketConfig, longOI, shortOI uint64, collateralDenom string, badDebt uint64, fundOwed types_v2.I128) uint64 {
	if collateralDenom != types.CollateralAUSDC || badDebt > 0 || cfg.LossRebateFundingSplitBps == 0 {
		return 0
	}
	if !fundOwed.IsPos() || fundOwed.Mag.Hi != 0 {
		return 0
	}
	var skewAbs, maxOI uint64
	if longOI > shortOI {
		skewAbs = longOI - shortOI
		maxOI = longOI
	} else if shortOI > longOI {
		skewAbs = shortOI - longOI
		maxOI = shortOI
	} else {
		return 0
	}
	fundAusdc := fp.Usd8ToTokens6Floor(fundOwed.Mag.Lo)
	scaledAusdc, ok := fp.MulDiv64Floor(fundAusdc, skewAbs, maxOI)
	if !ok || scaledAusdc == 0 {
		return 0
	}
	divert, ok := fp.MulDiv64Floor(scaledAusdc, cfg.LossRebateFundingSplitBps, fp.BpsScale)
	if !ok {
		return 0
	}
	return divert
}

func divertCollectedFunding(cur realm, cfg types.MarketConfig, longOI, shortOI uint64, collateralDenom string, badDebt uint64, fundOwed types_v2.I128) {
	divert := calcDivertFundingAusdc(cfg, longOI, shortOI, collateralDenom, badDebt, fundOwed)
	if divert > 0 {
		lp_vault.DivertLPToLossRebate(cross(cur), divert)
	}
}
