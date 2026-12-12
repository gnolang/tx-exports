// Package math implements deterministic, pool-favoring perpetual futures pricing,
// funding, borrowing, margin evaluation, liquidation, and ALP share math.
package math

import (
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/types"
)

const (
	minImpactBps int64 = -5000 // -50.00% floor to prevent zero/negative execution price
	maxImpactBps int64 = 5000  // +50.00% ceiling
)

// PositionEval captures the live risk and equity breakdown of an isolated-margin position.
type PositionEval struct {
	UnrealizedPnL      types_v2.I128
	CollateralUSD      uint64
	FundingOwed        types_v2.I128
	BorrowOwed         uint64
	CloseFeeUSD        uint64
	EquityUSD          types_v2.I128
	MaintMarginUSD     uint64
	SoftMaintMarginUSD uint64
	InitMarginUSD      uint64
	Liquidatable       bool
	SoftLiquidatable   bool
}

// BatchClearingPlan holds the uniform clearing prices and matched volume of a CoW FBA market batch.
type BatchClearingPlan struct {
	TotalBuyUSD   uint64
	TotalSellUSD  uint64
	MatchedUSD    uint64
	BuyExecPrice  uint64
	SellExecPrice uint64
	ImpactBps     int64
}

func priceFromSkewSum(
	oraclePrice uint64,
	skewSum types_v2.I128,
	isBuy bool,
	skewScaleUSD uint64,
) (execPrice uint64, impactBps int64, ok bool) {
	if oraclePrice == 0 {
		return 0, 0, false
	}
	if skewScaleUSD == 0 || skewSum.IsZero() {
		return oraclePrice, 0, true
	}

	// impactRatio in Bps = skewSum * BpsScale / (2 * skewScaleUSD)
	if skewScaleUSD > (^uint64(0))/2 {
		return 0, 0, false
	}
	denom := 2 * skewScaleUSD
	rawImpact, ok := fp.MulDivI128x64TowardZero(skewSum, fp.BpsScale, denom)
	if !ok {
		return 0, 0, false
	}
	impactI64, ok := rawImpact.Int64()
	if !ok {
		if rawImpact.IsNeg() {
			impactI64 = minImpactBps
		} else {
			impactI64 = maxImpactBps
		}
	}
	if impactI64 < minImpactBps {
		impactI64 = minImpactBps
	} else if impactI64 > maxImpactBps {
		impactI64 = maxImpactBps
	}

	// Bound skewSum magnitude to maxImpactBps equivalent so execPrice never turns <= 0.
	maxSkewMag := types_v2.Mul64(skewScaleUSD, uint64(maxImpactBps)*2)
	maxSkewDiv, _ := maxSkewMag.Div64(fp.BpsScale)
	mag := skewSum.Mag
	if mag.Cmp(maxSkewDiv) > 0 {
		mag = maxSkewDiv
	}

	var deltaAbs uint64
	if !skewSum.IsNeg() {
		if isBuy {
			deltaAbsU128, ok := fp.MulDivU128x64Ceil(mag, oraclePrice, denom)
			if !ok || deltaAbsU128.Hi != 0 {
				return 0, 0, false
			}
			deltaAbs = deltaAbsU128.Lo
		} else {
			deltaAbsU128, ok := fp.MulDivU128x64Floor(mag, oraclePrice, denom)
			if !ok || deltaAbsU128.Hi != 0 {
				return 0, 0, false
			}
			deltaAbs = deltaAbsU128.Lo
		}
		if oraclePrice > (^uint64(0))-deltaAbs {
			return 0, 0, false
		}
		execPrice = oraclePrice + deltaAbs
	} else {
		if isBuy {
			// Rounding price UP means subtracting floor(deltaAbs)
			deltaAbsU128, ok := fp.MulDivU128x64Floor(mag, oraclePrice, denom)
			if !ok || deltaAbsU128.Hi != 0 {
				return 0, 0, false
			}
			deltaAbs = deltaAbsU128.Lo
		} else {
			// Rounding price DOWN means subtracting ceil(deltaAbs)
			deltaAbsU128, ok := fp.MulDivU128x64Ceil(mag, oraclePrice, denom)
			if !ok || deltaAbsU128.Hi != 0 {
				return 0, 0, false
			}
			deltaAbs = deltaAbsU128.Lo
		}
		if deltaAbs >= oraclePrice {
			execPrice = 1
		} else {
			execPrice = oraclePrice - deltaAbs
		}
	}
	if execPrice == 0 {
		execPrice = 1
	}
	return execPrice, impactI64, true
}

// ExecutionPrice computes the skew-adjusted execution price:
//
//	execPrice = oraclePrice * (1 + (skewBefore + skewAfter) / (2 * skewScaleUSD))
//
// Rounding favors the LP pool: rounds UP when trader buys (long increase / short decrease)
// and DOWN when trader sells (short increase / long decrease).
func ExecutionPrice(
	oraclePrice, longOI, shortOI, sizeDeltaUSD uint64,
	isLong, isIncrease bool,
	skewScaleUSD uint64,
) (execPrice uint64, impactBps int64, ok bool) {
	if oraclePrice == 0 {
		return 0, 0, false
	}
	if sizeDeltaUSD == 0 || skewScaleUSD == 0 {
		return oraclePrice, 0, true
	}

	skewBefore := types_v2.I128FromUint64(longOI)
	skewBefore, ok = skewBefore.Sub(types_v2.I128FromUint64(shortOI))
	if !ok {
		return 0, 0, false
	}

	// Buying increases net skew (long increase or short decrease).
	// Selling decreases net skew (short increase or long decrease).
	isBuy := isLong == isIncrease
	deltaSigned := types_v2.I128FromUint64(sizeDeltaUSD)
	if !isBuy {
		deltaSigned = deltaSigned.Negate()
	}

	skewAfter, ok := skewBefore.Add(deltaSigned)
	if !ok {
		return 0, 0, false
	}
	skewSum, ok := skewBefore.Add(skewAfter)
	if !ok {
		return 0, 0, false
	}

	return priceFromSkewSum(oraclePrice, skewSum, isBuy, skewScaleUSD)
}

// ComputeBatchClearing computes uniform FBA clearing prices from the net skew transition
// of a simultaneous batch of buys and sells, guaranteeing BuyExecPrice >= SellExecPrice.
func ComputeBatchClearing(
	oraclePrice, longOI, shortOI, totalBuyUSD, totalSellUSD, skewScaleUSD uint64,
) (BatchClearingPlan, bool) {
	if oraclePrice == 0 {
		return BatchClearingPlan{}, false
	}
	if totalBuyUSD == 0 && totalSellUSD == 0 {
		return BatchClearingPlan{
			BuyExecPrice:  oraclePrice,
			SellExecPrice: oraclePrice,
		}, true
	}

	matchedUSD := totalBuyUSD
	if totalSellUSD < matchedUSD {
		matchedUSD = totalSellUSD
	}

	skewBefore, ok := types_v2.I128FromUint64(longOI).Sub(types_v2.I128FromUint64(shortOI))
	if !ok {
		return BatchClearingPlan{}, false
	}
	netDelta, ok := types_v2.I128FromUint64(totalBuyUSD).Sub(types_v2.I128FromUint64(totalSellUSD))
	if !ok {
		return BatchClearingPlan{}, false
	}
	skewAfter, ok := skewBefore.Add(netDelta)
	if !ok {
		return BatchClearingPlan{}, false
	}
	skewSum, ok := skewBefore.Add(skewAfter)
	if !ok {
		return BatchClearingPlan{}, false
	}

	buyPrice, impactBps, ok := priceFromSkewSum(oraclePrice, skewSum, true, skewScaleUSD)
	if !ok {
		return BatchClearingPlan{}, false
	}
	sellPrice, _, ok := priceFromSkewSum(oraclePrice, skewSum, false, skewScaleUSD)
	if !ok {
		return BatchClearingPlan{}, false
	}
	if buyPrice < sellPrice {
		buyPrice = sellPrice
	}

	return BatchClearingPlan{
		TotalBuyUSD:   totalBuyUSD,
		TotalSellUSD:  totalSellUSD,
		MatchedUSD:    matchedUSD,
		BuyExecPrice:  buyPrice,
		SellExecPrice: sellPrice,
		ImpactBps:     impactBps,
	}, true
}

// BatchSideFeeUSD computes taker fee (pool-favoring ceil) with pro-rata CoW discount on MatchedUSD.
func BatchSideFeeUSD(
	notionalUSD, sideTotalUSD, matchedUSD, takerFeeBps, cowFeeDiscountBps uint64,
) (feeUSD, matchedPortionUSD uint64, ok bool) {
	if notionalUSD == 0 || takerFeeBps == 0 {
		return 0, 0, true
	}
	if matchedUSD == 0 || sideTotalUSD == 0 || cowFeeDiscountBps == 0 {
		fee, fok := fp.MulDiv64Ceil(notionalUSD, takerFeeBps, fp.BpsScale)
		return fee, 0, fok
	}

	m := matchedUSD
	if m > sideTotalUSD {
		m = sideTotalUSD
	}
	disc := cowFeeDiscountBps
	if disc > fp.BpsScale {
		disc = fp.BpsScale
	}

	matchedPortion, ok := fp.MulDiv64Floor(notionalUSD, m, sideTotalUSD)
	if !ok {
		return 0, 0, false
	}
	unmatchedPortion := notionalUSD - matchedPortion

	discountDelta, ok := fp.MulDiv64Floor(takerFeeBps, disc, fp.BpsScale)
	if !ok {
		return 0, 0, false
	}
	matchedRate := takerFeeBps - discountDelta

	tMatched := types_v2.Mul64(matchedPortion, matchedRate)
	tUnmatched := types_v2.Mul64(unmatchedPortion, takerFeeBps)
	sumTerm, ov := tMatched.Add(tUnmatched)
	if ov {
		return 0, 0, false
	}
	feeU128, ok := fp.MulDivU128x64Ceil(sumTerm, 1, fp.BpsScale)
	if !ok || feeU128.Hi != 0 {
		return 0, 0, false
	}
	return feeU128.Lo, matchedPortion, true
}

// ComputeRatioPrice derives a 1e8-scaled synthetic ratio index price floor(basePrice * 1e8 / quotePrice)
// and enforces |baseTs - quoteTs| <= maxLegSkewSec when maxLegSkewSec > 0.
// Returns effectiveTs = min(baseTs, quoteTs) for conservative freshness/causality checks.
func ComputeRatioPrice(
	basePrice uint64,
	baseTs int64,
	quotePrice uint64,
	quoteTs int64,
	maxLegSkewSec int64,
) (ratioPrice uint64, effectiveTs int64, ok bool) {
	if basePrice == 0 || quotePrice == 0 || baseTs <= 0 || quoteTs <= 0 || maxLegSkewSec < 0 {
		return 0, 0, false
	}
	var skew uint64
	if baseTs >= quoteTs {
		skew = uint64(baseTs) - uint64(quoteTs)
	} else {
		skew = uint64(quoteTs) - uint64(baseTs)
	}
	if maxLegSkewSec > 0 && skew > uint64(maxLegSkewSec) {
		return 0, 0, false
	}
	ratio, rok := fp.MulDiv64Floor(basePrice, fp.PriceScale, quotePrice)
	if !rok || ratio == 0 {
		return 0, 0, false
	}
	effTs := baseTs
	if quoteTs < effTs {
		effTs = quoteTs
	}
	return ratio, effTs, true
}

// ComputePnLShareCloseFee calculates the close fee (1e8 USD, pool-favoring ceil) for a PNL_SHARE position.
// When heldSec >= minHoldSec: charges ceil(preFeePnL * pnlShareBps / 10000) (clamped to preFeePnL) if preFeePnL > 0, else 0.
// When heldSec < minHoldSec (early-close anti-spam guard): charges max(shareFee, 2 * flatCloseFee).
func ComputePnLShareCloseFee(
	closeNotionalUSD uint64,
	preFeePnL types_v2.I128,
	heldSec int64,
	takerFeeBps uint64,
	pnlShareBps uint64,
	minHoldSec int64,
) (uint64, bool) {
	var shareFee uint64
	if preFeePnL.IsPos() && pnlShareBps > 0 {
		sfU128, ok := fp.MulDivU128x64Ceil(preFeePnL.Mag, pnlShareBps, fp.BpsScale)
		if !ok || sfU128.Hi != 0 {
			return 0, false
		}
		shareFee = sfU128.Lo
		if preFeePnL.Mag.Hi == 0 && shareFee > preFeePnL.Mag.Lo {
			shareFee = preFeePnL.Mag.Lo
		}
	}

	if minHoldSec > 0 && heldSec < minHoldSec {
		if takerFeeBps > (^uint64(0))/2 {
			return 0, false
		}
		rtBps := takerFeeBps * 2
		minRoundTripFee, ok := fp.MulDiv64Ceil(closeNotionalUSD, rtBps, fp.BpsScale)
		if !ok {
			return 0, false
		}
		if minRoundTripFee > shareFee {
			return minRoundTripFee, true
		}
	}
	return shareFee, true
}

// SkewReducingPortion returns the portion of sizeDeltaUSD that strictly reduces |LongSizeUSD - ShortSizeUSD|.
func SkewReducingPortion(longOI, shortOI uint64, isBuy bool, sizeDeltaUSD uint64) uint64 {
	if sizeDeltaUSD == 0 || longOI == shortOI {
		return 0
	}
	var imbalance uint64
	if isBuy && shortOI > longOI {
		imbalance = shortOI - longOI
	} else if !isBuy && longOI > shortOI {
		imbalance = longOI - shortOI
	} else {
		return 0
	}
	if sizeDeltaUSD < imbalance {
		return sizeDeltaUSD
	}
	return imbalance
}

// CounterSkewFeeAndRebate calculates the taker fee (ceil) and optional maker rebate (floor)
// when eligibleReducingUSD strictly reduces net skew. Negative-fee maker rebates apply only
// when feeDiscountBps == fp.BpsScale (100% fee waiver).
func CounterSkewFeeAndRebate(
	notionalUSD uint64,
	eligibleReducingUSD uint64,
	takerFeeBps uint64,
	feeDiscountBps uint64,
	makerRebateBps uint64,
) (feeUSD, makerRebateUSD uint64, ok bool) {
	if feeDiscountBps > fp.BpsScale {
		return 0, 0, false
	}
	if notionalUSD == 0 {
		return 0, 0, true
	}
	red := eligibleReducingUSD
	if red > notionalUSD {
		red = notionalUSD
	}
	nonRed := notionalUSD - red

	fullFee, okFull := fp.MulDiv64Ceil(notionalUSD, takerFeeBps, fp.BpsScale)
	if !okFull {
		return 0, 0, false
	}
	if red == 0 || (feeDiscountBps == 0 && makerRebateBps == 0) {
		return fullFee, 0, true
	}

	nonRedFee, ok1 := fp.MulDiv64Ceil(nonRed, takerFeeBps, fp.BpsScale)
	if !ok1 {
		return 0, 0, false
	}

	var redFee uint64
	keepBps := fp.BpsScale - feeDiscountBps
	if keepBps > 0 && takerFeeBps > 0 {
		prod := types_v2.Mul64(red, takerFeeBps)
		redFeeU128, ok2 := fp.MulDivU128x64Ceil(prod, keepBps, fp.BpsScale*fp.BpsScale)
		if !ok2 || redFeeU128.Hi != 0 {
			return 0, 0, false
		}
		redFee = redFeeU128.Lo
	}

	if nonRedFee > ^uint64(0)-redFee {
		return 0, 0, false
	}
	feeUSD = nonRedFee + redFee
	if feeUSD > fullFee {
		feeUSD = fullFee
	}

	if feeDiscountBps == fp.BpsScale && makerRebateBps > 0 {
		var ok3 bool
		makerRebateUSD, ok3 = fp.MulDiv64Floor(red, makerRebateBps, fp.BpsScale)
		if !ok3 {
			return 0, 0, false
		}
	}
	return feeUSD, makerRebateUSD, true
}

// ComputeLossRebateUSD computes the partial realized-loss reimbursement (floored)
// for a qualifying counter-skew-opened position closed at a loss after minHoldSec.
func ComputeLossRebateUSD(
	netPnL types_v2.I128,
	spotCollateralUSD uint64,
	lossRebateBps uint64,
	heldSec int64,
	minHoldSec int64,
	eligible bool,
) uint64 {
	if !eligible || !netPnL.IsNeg() || lossRebateBps == 0 || spotCollateralUSD == 0 || heldSec < minHoldSec {
		return 0
	}
	bps := lossRebateBps
	if bps > fp.BpsScale {
		bps = fp.BpsScale
	}
	lossUSD := spotCollateralUSD
	if netPnL.Mag.Hi == 0 && netPnL.Mag.Lo < lossUSD {
		lossUSD = netPnL.Mag.Lo
	}
	rebate, ok := fp.MulDiv64Floor(lossUSD, bps, fp.BpsScale)
	if !ok {
		return 0
	}
	return rebate
}

// ComputeAccrualDeltas calculates funding and borrowing index deltas over elapsedSec.
// Positive funding delta means traders on that side PAY; negative means traders RECEIVE.
// Borrow delta is always >= 0 (owed by traders to LP pool).
func ComputeAccrualDeltas(
	state types.MarketState,
	cfg types.MarketConfig,
	poolEquityUSD uint64,
	elapsedSec int64,
) (dFundLong, dFundShort types_v2.I128, dBorrowLong, dBorrowShort types_v2.U128, ok bool) {
	if elapsedSec <= 0 {
		return types_v2.I128Zero(), types_v2.I128Zero(), types_v2.U128{}, types_v2.U128{}, true
	}
	dt := uint64(elapsedSec)

	// 1. Continuous funding rate proportional to net skew, clamped to MaxFundingRatePerYearBps.
	if cfg.MaxFundingRatePerYearBps > 0 && cfg.SkewScaleUSD > 0 && state.LongSizeUSD != state.ShortSizeUSD {
		var skewAbs uint64
		longHeavy := state.LongSizeUSD > state.ShortSizeUSD
		if longHeavy {
			skewAbs = state.LongSizeUSD - state.ShortSizeUSD
		} else {
			skewAbs = state.ShortSizeUSD - state.LongSizeUSD
		}

		rateBps, ok := fp.MulDiv64Floor(skewAbs, cfg.MaxFundingRatePerYearBps, cfg.SkewScaleUSD)
		if !ok || rateBps > cfg.MaxFundingRatePerYearBps {
			rateBps = cfg.MaxFundingRatePerYearBps
		}

		if rateBps > 0 {
			// Scale by AccScale BEFORE dividing by yearDenom so short intervals and small OI retain precision.
			yearDenom := fp.BpsScale * fp.SecPerYear
			rateTerm := types_v2.Mul64(rateBps, dt)
			rateIdxPay, ok := fp.MulDivU128x64Ceil(rateTerm, fp.AccScale, yearDenom)
			if !ok {
				return types_v2.I128Zero(), types_v2.I128Zero(), types_v2.U128{}, types_v2.U128{}, false
			}
			rateIdxRecv, ok := fp.MulDivU128x64Floor(rateTerm, fp.AccScale, yearDenom)
			if !ok {
				return types_v2.I128Zero(), types_v2.I128Zero(), types_v2.U128{}, types_v2.U128{}, false
			}

			if state.LongSizeBase > 0 && state.LongSizeUSD > 0 {
				var mag types_v2.U128
				if longHeavy {
					mag, ok = fp.MulDivU128x64Ceil(rateIdxPay, state.LongSizeUSD, state.LongSizeBase)
				} else {
					mag, ok = fp.MulDivU128x64Floor(rateIdxRecv, state.LongSizeUSD, state.LongSizeBase)
				}
				if !ok {
					return types_v2.I128Zero(), types_v2.I128Zero(), types_v2.U128{}, types_v2.U128{}, false
				}
				dFundLong = types_v2.I128FromU128(mag, !longHeavy)
			}

			if state.ShortSizeBase > 0 && state.ShortSizeUSD > 0 {
				var mag types_v2.U128
				if !longHeavy {
					mag, ok = fp.MulDivU128x64Ceil(rateIdxPay, state.ShortSizeUSD, state.ShortSizeBase)
				} else {
					mag, ok = fp.MulDivU128x64Floor(rateIdxRecv, state.ShortSizeUSD, state.ShortSizeBase)
				}
				if !ok {
					return types_v2.I128Zero(), types_v2.I128Zero(), types_v2.U128{}, types_v2.U128{}, false
				}
				dFundShort = types_v2.I128FromU128(mag, longHeavy)
			}
		}
	}

	// 2. Borrowing fee proportional to sideOI / poolEquityUSD, capped at MaxBorrowRatePerYearBps.
	if cfg.MaxBorrowRatePerYearBps > 0 {
		yearDenom := fp.BpsScale * fp.SecPerYear
		if state.LongSizeUSD > 0 {
			rateBps := cfg.MaxBorrowRatePerYearBps
			if poolEquityUSD > 0 && state.LongSizeUSD < poolEquityUSD {
				r, rok := fp.MulDiv64Ceil(state.LongSizeUSD, cfg.MaxBorrowRatePerYearBps, poolEquityUSD)
				if rok && r < rateBps {
					rateBps = r
				}
			}
			dBorrowLong, ok = fp.MulDivU128x64Ceil(types_v2.Mul64(rateBps, dt), fp.AccScale, yearDenom)
			if !ok {
				return types_v2.I128Zero(), types_v2.I128Zero(), types_v2.U128{}, types_v2.U128{}, false
			}
		}
		if state.ShortSizeUSD > 0 {
			rateBps := cfg.MaxBorrowRatePerYearBps
			if poolEquityUSD > 0 && state.ShortSizeUSD < poolEquityUSD {
				r, rok := fp.MulDiv64Ceil(state.ShortSizeUSD, cfg.MaxBorrowRatePerYearBps, poolEquityUSD)
				if rok && r < rateBps {
					rateBps = r
				}
			}
			dBorrowShort, ok = fp.MulDivU128x64Ceil(types_v2.Mul64(rateBps, dt), fp.AccScale, yearDenom)
			if !ok {
				return types_v2.I128Zero(), types_v2.I128Zero(), types_v2.U128{}, types_v2.U128{}, false
			}
		}
	}

	return dFundLong, dFundShort, dBorrowLong, dBorrowShort, true
}

// PositionPnLUSD computes unrealized PnL at markPrice in 1e8 USD precision.
// Profit rounds down; loss magnitude rounds up (pool-favoring).
func PositionPnLUSD(side string, sizeUSD, sizeBase, markPrice uint64) (types_v2.I128, bool) {
	if sizeBase == 0 || sizeUSD == 0 {
		return types_v2.I128Zero(), true
	}
	if markPrice == 0 {
		return types_v2.I128Zero(), false
	}

	if side == types.SideLong {
		// value = sizeBase * markPrice / PriceScale
		valFloor, ok := fp.MulDivU128x64Floor(types_v2.U128{Lo: sizeBase}, markPrice, fp.PriceScale)
		if !ok {
			return types_v2.I128{}, false
		}
		entry := types_v2.U128{Lo: sizeUSD}
		if valFloor.Cmp(entry) >= 0 {
			diff, _ := valFloor.Sub(entry)
			return types_v2.I128FromU128(diff, false), true
		}
		// Loss: compute ceil(sizeBase * markPrice / PriceScale) vs no: loss = entry - valFloor (which rounds loss magnitude UP!)
		diff, _ := entry.Sub(valFloor)
		return types_v2.I128FromU128(diff, true), true
	}

	// SHORT: profit = entry - currentValue; pool-favoring means currentValue rounds UP
	valCeil, ok := fp.MulDivU128x64Ceil(types_v2.U128{Lo: sizeBase}, markPrice, fp.PriceScale)
	if !ok {
		return types_v2.I128{}, false
	}
	entry := types_v2.U128{Lo: sizeUSD}
	if entry.Cmp(valCeil) >= 0 {
		diff, _ := entry.Sub(valCeil)
		return types_v2.I128FromU128(diff, false), true
	}
	diff, _ := valCeil.Sub(entry)
	return types_v2.I128FromU128(diff, true), true
}

// MarketNetTraderUPnLUSD computes aggregate net unrealized PnL across all open longs and shorts in O(1).
func MarketNetTraderUPnLUSD(state types.MarketState, markPrice uint64) (types_v2.I128, bool) {
	longPnL, ok := PositionPnLUSD(types.SideLong, state.LongSizeUSD, state.LongSizeBase, markPrice)
	if !ok {
		return types_v2.I128Zero(), false
	}
	shortPnL, ok := PositionPnLUSD(types.SideShort, state.ShortSizeUSD, state.ShortSizeBase, markPrice)
	if !ok {
		return types_v2.I128Zero(), false
	}
	return longPnL.Add(shortPnL)
}

// CollateralValueUSD values collateral amt (1e6 scale) in 1e8 USD precision (floored).
// For ugnot, applies the collateral discount factor ugnotFactorBps (e.g. 8500 = 85%).
func CollateralValueUSD(denom string, amt, gnotPriceUSD, ugnotFactorBps uint64) (uint64, bool) {
	if amt == 0 {
		return 0, true
	}
	if denom == types.CollateralAUSDC {
		return fp.Tokens6ToUsd8(amt)
	}
	if denom == types.CollateralUGNOT {
		if gnotPriceUSD == 0 {
			return 0, false
		}
		rawUSD, ok := fp.MulDiv64Floor(amt, gnotPriceUSD, fp.TokenScale)
		if !ok {
			return 0, false
		}
		if ugnotFactorBps == 0 || ugnotFactorBps == fp.BpsScale {
			if ugnotFactorBps == 0 {
				return 0, true
			}
			return rawUSD, true
		}
		return fp.MulDiv64Floor(rawUSD, ugnotFactorBps, fp.BpsScale)
	}
	return 0, false
}

// CollateralSpotValueUSD returns un-haircutted 1e8 USD value of collateral (used for solvency & settlement).
func CollateralSpotValueUSD(denom string, amt, gnotPriceUSD uint64) (uint64, bool) {
	if denom == types.CollateralAUSDC {
		return fp.Tokens6ToUsd8(amt)
	}
	if denom == types.CollateralUGNOT {
		return fp.MulDiv64Floor(amt, gnotPriceUSD, fp.TokenScale)
	}
	return 0, false
}

// UsdToCollateralCeil converts 1e8 USD amount to 1e6 collateral units rounding UP (for seizing losses/fees).
func UsdToCollateralCeil(denom string, usdAmt, gnotPriceUSD uint64) (uint64, bool) {
	if usdAmt == 0 {
		return 0, true
	}
	if denom == types.CollateralAUSDC {
		return fp.Usd8ToTokens6Ceil(usdAmt)
	}
	if denom == types.CollateralUGNOT {
		if gnotPriceUSD == 0 {
			return 0, false
		}
		return fp.MulDiv64Ceil(usdAmt, fp.TokenScale, gnotPriceUSD)
	}
	return 0, false
}

// FundingOwedUSD computes funding owed by a position (positive = trader owes pool, negative = pool owes trader).
func FundingOwedUSD(sizeBase uint64, curCum, entryCum types_v2.I128) (types_v2.I128, bool) {
	if sizeBase == 0 {
		return types_v2.I128Zero(), true
	}
	delta, ok := curCum.Sub(entryCum)
	if !ok {
		return types_v2.I128Zero(), false
	}
	return fp.MulDivI128x64FavorPool(delta, sizeBase, fp.AccScale)
}

// BorrowOwedUSD computes borrowing fee owed by a position in 1e8 USD (rounded up).
func BorrowOwedUSD(sizeUSD uint64, curCum, entryCum types_v2.U128) (uint64, bool) {
	if sizeUSD == 0 || curCum.Cmp(entryCum) <= 0 {
		return 0, true
	}
	delta, _ := curCum.Sub(entryCum)
	res, ok := fp.MulDivU128x64Ceil(delta, sizeUSD, fp.AccScale)
	if !ok || res.Hi != 0 {
		return 0, false
	}
	return res.Lo, true
}

// SoftMaintMarginBps derives the soft partial liquidation threshold in bps above maintMarginBps.
func SoftMaintMarginBps(maintMarginBps, softLiqFactorBps uint64) (uint64, bool) {
	if softLiqFactorBps == 0 {
		return 0, true
	}
	if softLiqFactorBps <= fp.BpsScale {
		return 0, false
	}
	return fp.MulDiv64Ceil(maintMarginBps, softLiqFactorBps, fp.BpsScale)
}

// ComputeSoftLiqSlice computes a partial liquidation slice and signals escalateFull
// when the remaining position would become sub-minimum dust or size cannot split cleanly.
func ComputeSoftLiqSlice(sizeUSD, sizeBase, closeBps, minOrderSizeUSD uint64) (closeUSD, closeBase uint64, escalateFull bool) {
	if sizeUSD == 0 || sizeBase == 0 || closeBps == 0 || closeBps >= fp.BpsScale {
		return sizeUSD, sizeBase, true
	}
	var ok1, ok2 bool
	closeUSD, ok1 = fp.MulDiv64Floor(sizeUSD, closeBps, fp.BpsScale)
	if !ok1 || closeUSD == 0 || closeUSD >= sizeUSD {
		return sizeUSD, sizeBase, true
	}
	closeBase, ok2 = fp.MulDiv64Floor(sizeBase, closeUSD, sizeUSD)
	if !ok2 || closeBase == 0 || closeBase >= sizeBase || sizeUSD-closeUSD < minOrderSizeUSD {
		return sizeUSD, sizeBase, true
	}
	return closeUSD, closeBase, false
}

// EvaluatePosition computes live margin, equity, and liquidatability of a position.
func EvaluatePosition(
	pos types.Position,
	state types.MarketState,
	cfg types.MarketConfig,
	markPrice, gnotPriceUSD, ugnotFactorBps uint64,
) (PositionEval, bool) {
	var out PositionEval
	if pos.SizeUSD == 0 || pos.SizeBase == 0 {
		return out, true
	}
	upnl, ok := PositionPnLUSD(pos.Side, pos.SizeUSD, pos.SizeBase, markPrice)
	if !ok {
		return out, false
	}
	collUSD, ok := CollateralValueUSD(pos.CollateralDenom, pos.CollateralAmt, gnotPriceUSD, ugnotFactorBps)
	if !ok {
		return out, false
	}

	var fundOwed types_v2.I128
	var borrowOwed uint64
	if pos.Side == types.SideLong {
		fundOwed, ok = FundingOwedUSD(pos.SizeBase, state.CumFundingLong, pos.EntryFundingCum)
		if !ok {
			return out, false
		}
		borrowOwed, ok = BorrowOwedUSD(pos.SizeUSD, state.CumBorrowLong, pos.EntryBorrowCum)
		if !ok {
			return out, false
		}
	} else {
		fundOwed, ok = FundingOwedUSD(pos.SizeBase, state.CumFundingShort, pos.EntryFundingCum)
		if !ok {
			return out, false
		}
		borrowOwed, ok = BorrowOwedUSD(pos.SizeUSD, state.CumBorrowShort, pos.EntryBorrowCum)
		if !ok {
			return out, false
		}
	}

	// Estimate close notional & close fee
	curNotional, ok := fp.MulDiv64Ceil(pos.SizeBase, markPrice, fp.PriceScale)
	if !ok {
		return out, false
	}
	closeFeeUSD, ok := fp.MulDiv64Ceil(curNotional, cfg.TakerFeeBps, fp.BpsScale)
	if !ok {
		return out, false
	}
	if types.EffectiveFeeMode(pos.FeeMode) == types.FeeModePnLShare {
		preFee, ok1 := upnl.Sub(fundOwed)
		if !ok1 {
			return out, false
		}
		preFee, ok2 := preFee.Sub(types_v2.I128FromUint64(borrowOwed))
		if !ok2 {
			return out, false
		}
		shareBps := pos.PnLShareBps
		if shareBps == 0 {
			shareBps = cfg.PnLShareBps
		}
		shareFee, sOk := ComputePnLShareCloseFee(curNotional, preFee, 0, cfg.TakerFeeBps, shareBps, 0)
		if !sOk {
			return out, false
		}
		if shareFee > closeFeeUSD {
			closeFeeUSD = shareFee
		}
	}

	// Equity = CollateralUSD + UnrealizedPnL - FundingOwed - BorrowOwed - CloseFeeUSD
	eq := types_v2.I128FromUint64(collUSD)
	eq, ok = eq.Add(upnl)
	if !ok {
		return out, false
	}
	eq, ok = eq.Sub(fundOwed)
	if !ok {
		return out, false
	}
	eq, ok = eq.Sub(types_v2.I128FromUint64(borrowOwed))
	if !ok {
		return out, false
	}
	eq, ok = eq.Sub(types_v2.I128FromUint64(closeFeeUSD))
	if !ok {
		return out, false
	}

	maintBase := curNotional
	if pos.SizeUSD > maintBase {
		maintBase = pos.SizeUSD
	}
	maintMargin, ok := fp.MulDiv64Ceil(maintBase, cfg.MaintMarginBps, fp.BpsScale)
	if !ok {
		return out, false
	}
	initMargin, ok := fp.MulDiv64Ceil(pos.SizeUSD, fp.BpsScale, cfg.MaxLeverageBps)
	if !ok {
		return out, false
	}

	out = PositionEval{
		UnrealizedPnL:      upnl,
		CollateralUSD:      collUSD,
		FundingOwed:        fundOwed,
		BorrowOwed:         borrowOwed,
		CloseFeeUSD:        closeFeeUSD,
		EquityUSD:          eq,
		MaintMarginUSD:     maintMargin,
		InitMarginUSD:      initMargin,
	}
	hardLiq := eq.Cmp(types_v2.I128FromUint64(maintMargin)) <= 0
	var softMaintMargin uint64
	var softLiq bool
	if cfg.SoftLiqFactorBps > fp.BpsScale {
		softMMRBps, sOk := SoftMaintMarginBps(cfg.MaintMarginBps, cfg.SoftLiqFactorBps)
		if !sOk {
			return PositionEval{}, false
		}
		softMaintMargin, ok = fp.MulDiv64Ceil(maintBase, softMMRBps, fp.BpsScale)
		if !ok {
			return PositionEval{}, false
		}
		if softMaintMargin < maintMargin {
			softMaintMargin = maintMargin
		}
		softLiq = !hardLiq && eq.Cmp(types_v2.I128FromUint64(softMaintMargin)) <= 0
	}
	out.SoftMaintMarginUSD = softMaintMargin
	out.Liquidatable = hardLiq
	out.SoftLiquidatable = softLiq
	return out, true
}

// EstLiquidationPrice approximates the mark price at which position equity reaches maintenance margin.
func EstLiquidationPrice(
	pos types.Position,
	cfg types.MarketConfig,
	gnotPriceUSD, ugnotFactorBps uint64,
	fundingOwed types_v2.I128,
	borrowOwed uint64,
) uint64 {
	if pos.SizeBase == 0 || pos.SizeUSD == 0 {
		return 0
	}
	collUSD, ok := CollateralValueUSD(pos.CollateralDenom, pos.CollateralAmt, gnotPriceUSD, ugnotFactorBps)
	if !ok {
		return 0
	}
	maintMargin, ok := fp.MulDiv64Ceil(pos.SizeUSD, cfg.MaintMarginBps, fp.BpsScale)
	if !ok {
		return 0
	}
	closeFeeEst, ok := fp.MulDiv64Ceil(pos.SizeUSD, cfg.TakerFeeBps, fp.BpsScale)
	if !ok {
		return 0
	}

	// netMargin = collUSD - fundingOwed - borrowOwed - closeFeeEst
	netMargin := types_v2.I128FromUint64(collUSD)
	netMargin, ok = netMargin.Sub(fundingOwed)
	if !ok {
		return 0
	}
	netMargin, ok = netMargin.Sub(types_v2.I128FromUint64(borrowOwed))
	if !ok {
		return 0
	}
	netMargin, ok = netMargin.Sub(types_v2.I128FromUint64(closeFeeEst))
	if !ok {
		return 0
	}

	maintI := types_v2.I128FromUint64(maintMargin)
	var targetVal types_v2.I128
	if pos.Side == types.SideLong {
		// sizeBase * P / PriceScale = sizeUSD + maintMargin - netMargin
		targetVal, ok = types_v2.I128FromUint64(pos.SizeUSD).Add(maintI)
		if !ok {
			return 0
		}
		targetVal, ok = targetVal.Sub(netMargin)
		if !ok || !targetVal.IsPos() {
			return 0
		}
		p, ok := fp.MulDivU128x64Ceil(targetVal.Mag, fp.PriceScale, pos.SizeBase)
		if !ok || p.Hi != 0 {
			return 0
		}
		return p.Lo
	}

	// SHORT: sizeBase * P / PriceScale = sizeUSD + netMargin - maintMargin
	targetVal, ok = types_v2.I128FromUint64(pos.SizeUSD).Add(netMargin)
	if !ok {
		return 0
	}
	targetVal, ok = targetVal.Sub(maintI)
	if !ok || !targetVal.IsPos() {
		return 0
	}
	p, ok := fp.MulDivU128x64Floor(targetVal.Mag, fp.PriceScale, pos.SizeBase)
	if !ok || p.Hi != 0 {
		return 0
	}
	return p.Lo
}

// CalcMintShares calculates ALP shares to mint for netDepositAusdc (1:1 bootstrap if totalShares == 0).
func CalcMintShares(netDepositAusdc, poolEquityAusdc, totalShares uint64) (uint64, bool) {
	if netDepositAusdc == 0 {
		return 0, false
	}
	if totalShares == 0 {
		return netDepositAusdc, true
	}
	if poolEquityAusdc == 0 {
		return 0, false
	}
	return fp.MulDiv64Floor(netDepositAusdc, totalShares, poolEquityAusdc)
}

// CalcBurnPayout calculates gross aUSDC payout for burning ALP shares (floored).
func CalcBurnPayout(shares, poolEquityAusdc, totalShares uint64) (uint64, bool) {
	if shares == 0 || totalShares == 0 || shares > totalShares || poolEquityAusdc == 0 {
		return 0, false
	}
	return fp.MulDiv64Floor(shares, poolEquityAusdc, totalShares)
}

func satAddU64(a, b uint64) uint64 {
	if a > ^uint64(0)-b {
		return ^uint64(0)
	}
	return a + b
}

// SplitTrancheAmount splits an amount (fees, realized PnL gains, or inflows) between
// Senior and Junior LP tranches based on seniorShareBps and active tranche share supplies.
func SplitTrancheAmount(amount, seniorShareBps uint64, hasSenior, hasJunior bool) (seniorAmt, juniorAmt uint64) {
	if amount == 0 {
		return 0, 0
	}
	if hasSenior && !hasJunior {
		return amount, 0
	}
	if !hasSenior {
		return 0, amount
	}
	bps := seniorShareBps
	if bps > fp.BpsScale {
		bps = fp.BpsScale
	}
	s, ok := fp.MulDiv64Floor(amount, bps, fp.BpsScale)
	if !ok || s > amount {
		s = amount
	}
	return s, amount - s
}

func clampTotalEquityUSD(seniorPoolUSD, juniorPoolUSD uint64, netTraderUPnLUSD types_v2.I128) uint64 {
	total := types_v2.U128{Lo: seniorPoolUSD}
	total, _ = total.Add(types_v2.U128{Lo: juniorPoolUSD})
	totalI := types_v2.I128FromU128(total, false)
	eq, ok := totalI.Sub(netTraderUPnLUSD)
	if !ok || !eq.IsPos() {
		return 0
	}
	if eq.Mag.Hi != 0 {
		return ^uint64(0)
	}
	return eq.Mag.Lo
}

// ComputeTrancheEquitiesUSD applies mark-to-market trader unrealized PnL across tranches:
// positive trader uPnL (unrealized LP loss) absorbs Junior equity first before hitting Senior;
// negative trader uPnL (unrealized LP gain) splits proportionally by seniorPnLGainShareBps.
func ComputeTrancheEquitiesUSD(
	seniorPoolUSD uint64,
	juniorPoolUSD uint64,
	netTraderUPnLUSD types_v2.I128,
	seniorPnLGainShareBps uint64,
	hasSenior bool,
	hasJunior bool,
) (seniorEqUSD, juniorEqUSD uint64) {
	if !hasSenior {
		return 0, clampTotalEquityUSD(seniorPoolUSD, juniorPoolUSD, netTraderUPnLUSD)
	}
	if !hasJunior {
		return clampTotalEquityUSD(seniorPoolUSD, juniorPoolUSD, netTraderUPnLUSD), 0
	}
	if netTraderUPnLUSD.IsZero() {
		return seniorPoolUSD, juniorPoolUSD
	}
	if netTraderUPnLUSD.IsPos() {
		loss := netTraderUPnLUSD.Mag
		jU := types_v2.U128{Lo: juniorPoolUSD}
		if loss.Cmp(jU) <= 0 {
			return seniorPoolUSD, juniorPoolUSD - loss.Lo
		}
		rem, _ := loss.Sub(jU)
		sU := types_v2.U128{Lo: seniorPoolUSD}
		if rem.Cmp(sU) >= 0 {
			return 0, 0
		}
		return seniorPoolUSD - rem.Lo, 0
	}

	// netTraderUPnLUSD < 0 -> unrealized LP profit split by seniorPnLGainShareBps
	bps := seniorPnLGainShareBps
	if bps > fp.BpsScale {
		bps = fp.BpsScale
	}
	sGainU, ok := fp.MulDivU128x64Floor(netTraderUPnLUSD.Mag, bps, fp.BpsScale)
	if !ok || sGainU.Cmp(netTraderUPnLUSD.Mag) > 0 {
		sGainU = netTraderUPnLUSD.Mag
	}
	jGainU, _ := netTraderUPnLUSD.Mag.Sub(sGainU)

	seniorEqUSD = ^uint64(0)
	if sGainU.Hi == 0 {
		seniorEqUSD = satAddU64(seniorPoolUSD, sGainU.Lo)
	}
	juniorEqUSD = ^uint64(0)
	if jGainU.Hi == 0 {
		juniorEqUSD = satAddU64(juniorPoolUSD, jGainU.Lo)
	}
	return seniorEqUSD, juniorEqUSD
}
