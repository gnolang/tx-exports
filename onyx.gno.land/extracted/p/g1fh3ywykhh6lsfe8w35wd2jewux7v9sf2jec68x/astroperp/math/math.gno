// Package math implements deterministic, pool-favoring perpetual futures pricing,
// funding, borrowing, margin evaluation, liquidation, and ALP share math.
package math

import (
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp/types"
)

const (
	minImpactBps int64 = -5000 // -50.00% floor to prevent zero/negative execution price
	maxImpactBps int64 = 5000  // +50.00% ceiling
)

// PositionEval captures the live risk and equity breakdown of an isolated-margin position.
type PositionEval struct {
	UnrealizedPnL  types_v2.I128
	CollateralUSD  uint64
	FundingOwed    types_v2.I128
	BorrowOwed     uint64
	CloseFeeUSD    uint64
	EquityUSD      types_v2.I128
	MaintMarginUSD uint64
	InitMarginUSD  uint64
	Liquidatable   bool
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

	// Calculate precise price using unrounded skewSum/denom clamped to [minImpactBps, maxImpactBps].
	// Compute price delta = oraclePrice * skewSum / denom.
	var deltaAbs uint64
	if skewSum.IsZero() {
		return oraclePrice, 0, true
	}

	// Bound skewSum magnitude to maxImpactBps equivalent so execPrice never turns <= 0.
	maxSkewMag := types_v2.Mul64(skewScaleUSD, uint64(maxImpactBps)*2)
	maxSkewDiv, _ := maxSkewMag.Div64(fp.BpsScale)
	mag := skewSum.Mag
	if mag.Cmp(maxSkewDiv) > 0 {
		mag = maxSkewDiv
	}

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
		UnrealizedPnL:  upnl,
		CollateralUSD:  collUSD,
		FundingOwed:    fundOwed,
		BorrowOwed:     borrowOwed,
		CloseFeeUSD:    closeFeeUSD,
		EquityUSD:      eq,
		MaintMarginUSD: maintMargin,
		InitMarginUSD:  initMargin,
		Liquidatable:   eq.Cmp(types_v2.I128FromUint64(maintMargin)) <= 0,
	}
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
