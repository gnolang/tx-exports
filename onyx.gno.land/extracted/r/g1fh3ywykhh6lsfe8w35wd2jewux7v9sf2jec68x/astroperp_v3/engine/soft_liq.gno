package engine

import (
	"chain"
	"strconv"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/lp_vault"
)

func validateSoftLiqCfg(cfg types.MarketConfig) {
	if cfg.SoftLiqFactorBps == 0 {
		if cfg.SoftLiqCloseBps != 0 || cfg.SoftLiqBonusBps != 0 {
			panic(ErrInvalidConfig)
		}
		return
	}
	if cfg.SoftLiqFactorBps < MinSoftLiqFactorBps || cfg.SoftLiqFactorBps > MaxSoftLiqFactorBps ||
		cfg.SoftLiqCloseBps < MinSoftLiqCloseBps || cfg.SoftLiqCloseBps > MaxSoftLiqCloseBps ||
		cfg.SoftLiqBonusBps > cfg.LiqBonusBps {
		panic(ErrInvalidConfig)
	}
	softMMRBps, ok := math.SoftMaintMarginBps(cfg.MaintMarginBps, cfg.SoftLiqFactorBps)
	initMMRBps, ok2 := fp.MulDiv64Floor(fp.BpsScale, fp.BpsScale, cfg.MaxLeverageBps)
	if !ok || !ok2 || softMMRBps <= cfg.MaintMarginBps || softMMRBps >= initMMRBps {
		panic(ErrInvalidConfig)
	}
}

func equityRatioStrictlyImproved(prevEq, nextEq types_v2.I128, prevSize, nextSize uint64) bool {
	if !prevEq.IsPos() || !nextEq.IsPos() || prevEq.Mag.Hi != 0 || nextEq.Mag.Hi != 0 || nextSize == 0 {
		return false
	}
	return types_v2.Mul64(nextEq.Mag.Lo, prevSize).Cmp(types_v2.Mul64(prevEq.Mag.Lo, nextSize)) > 0
}

func liquidationCloseFeeUSD(pos *types.Position, cfg types.MarketConfig, closeNotional uint64, preFeePnL types_v2.I128) (uint64, bool) {
	flatFee, ok := fp.MulDiv64Ceil(closeNotional, cfg.TakerFeeBps, fp.BpsScale)
	if !ok {
		return 0, false
	}
	if types.EffectiveFeeMode(pos.FeeMode) == types.FeeModePnLShare {
		shareBps := pos.PnLShareBps
		if shareBps == 0 {
			shareBps = cfg.PnLShareBps
		}
		shareFee, sOk := math.ComputePnLShareCloseFee(closeNotional, preFeePnL, 0, cfg.TakerFeeBps, shareBps, 0)
		if !sOk {
			return 0, false
		}
		if shareFee > flatFee {
			return shareFee, true
		}
	}
	return flatFee, true
}

func trySoftPartialLiquidate(
	cur realm,
	rec *marketRecord,
	pos *types.Position,
	eval math.PositionEval,
	keeper address,
	feedPD types_v2.PriceData,
	gnotPriceUSD uint64,
	ugnotFactorBps uint64,
	now int64,
	height int64,
) bool {
	closeUSD, closeBase, escalate := math.ComputeSoftLiqSlice(
		pos.SizeUSD,
		pos.SizeBase,
		rec.cfg.SoftLiqCloseBps,
		rec.cfg.MinOrderSizeUSD,
	)
	if escalate {
		return false
	}

	sliceGrossPnL, ok := math.PositionPnLUSD(pos.Side, closeUSD, closeBase, feedPD.Price)
	if !ok {
		return false
	}
	sliceFundOwed, sliceBorrowOwed, aOk := computeSliceAccrual(rec, pos, closeUSD, closeBase)
	if !aOk {
		return false
	}
	sliceNotional, ok := fp.MulDiv64Ceil(closeBase, feedPD.Price, fp.PriceScale)
	if !ok {
		return false
	}
	pnlExclFee, ok := sliceGrossPnL.Sub(sliceFundOwed)
	if !ok {
		return false
	}
	preFeePnL, ok := pnlExclFee.Sub(types_v2.I128FromUint64(sliceBorrowOwed))
	if !ok {
		return false
	}
	sliceCloseFeeUSD, ok := liquidationCloseFeeUSD(pos, rec.cfg, sliceNotional, preFeePnL)
	if !ok {
		return false
	}
	totalSliceFeeUSD, ok := addU64(sliceBorrowOwed, sliceCloseFeeUSD)
	if !ok {
		return false
	}
	sliceNetPnL, ok := preFeePnL.Sub(types_v2.I128FromUint64(sliceCloseFeeUSD))
	if !ok || !sliceNetPnL.IsNeg() {
		return false
	}
	bonusUSD, ok := fp.MulDiv64Ceil(closeUSD, rec.cfg.SoftLiqBonusBps, fp.BpsScale)
	if !ok {
		return false
	}

	var lossTokens, bonusTokens uint64
	if sliceNetPnL.Mag.Hi != 0 {
		return false
	}
	if pos.CollateralDenom == types.CollateralAUSDC {
		bonusTokens, ok = fp.Usd8ToTokens6Ceil(bonusUSD)
		if !ok {
			return false
		}
		lossTokens, ok = fp.Usd8ToTokens6Ceil(sliceNetPnL.Mag.Lo)
		if !ok {
			return false
		}
	} else {
		bonusTokens, ok = math.UsdToCollateralCeil(types.CollateralUGNOT, bonusUSD, gnotPriceUSD)
		if !ok {
			return false
		}
		lossTokens, ok = math.UsdToCollateralCeil(types.CollateralUGNOT, sliceNetPnL.Mag.Lo, gnotPriceUSD)
		if !ok {
			return false
		}
	}
	if lossTokens > ^uint64(0)-bonusTokens {
		return false
	}
	totalDebit := lossTokens + bonusTokens
	if totalDebit >= pos.CollateralAmt {
		return false
	}

	remPos := *pos
	remPos.CollateralAmt = pos.CollateralAmt - totalDebit
	remPos.SizeUSD = pos.SizeUSD - closeUSD
	remPos.SizeBase = pos.SizeBase - closeBase
	if pos.SizeUSD > 0 {
		if feeDrop, fOk := fp.MulDiv64Ceil(pos.OpenFeesPaidUSD, closeUSD, pos.SizeUSD); fOk {
			remPos.OpenFeesPaidUSD = subSat64(pos.OpenFeesPaidUSD, feeDrop)
		} else {
			remPos.OpenFeesPaidUSD = 0
		}
		if rebDrop, rOk := fp.MulDiv64Floor(pos.MakerRebatesUSD, closeUSD, pos.SizeUSD); rOk {
			remPos.MakerRebatesUSD = subSat64(pos.MakerRebatesUSD, rebDrop)
		}
	}
	remPos.LastUpdatedTime = now
	remPos.LastUpdatedBlock = height

	remEval, ok := math.EvaluatePosition(remPos, rec.state, rec.cfg, feedPD.Price, gnotPriceUSD, ugnotFactorBps)
	if !ok || remEval.Liquidatable || !equityRatioStrictlyImproved(eval.EquityUSD, remEval.EquityUSD, pos.SizeUSD, remPos.SizeUSD) {
		return false
	}

	if pos.CollateralDenom == types.CollateralAUSDC {
		lp_vault.SettlePnLAusdcWithFee(cross(cur), pos.Trader, totalDebit, pnlExclFee, totalSliceFeeUSD, true, bonusTokens, keeper)
	} else {
		lp_vault.SettlePnLUgnotWithFee(cross(cur), pos.Trader, totalDebit, pnlExclFee, totalSliceFeeUSD, gnotPriceUSD, true, bonusTokens, keeper)
	}

	*pos = remPos
	subMarketOI(rec, pos.Side == types.SideLong, pos.CollateralDenom, closeUSD, closeBase)
	rec.state.TotalSoftLiqCount = satAdd64(rec.state.TotalSoftLiqCount, 1)
	rec.state.TotalSoftLiqClosedUSD = satAdd64(rec.state.TotalSoftLiqClosedUSD, closeUSD)

	pushTrade(types.TradeRecord{
		OrderID:     0,
		Trader:      pos.Trader,
		MarketID:    pos.MarketID,
		Side:        pos.Side,
		OrderType:   "SOFT_LIQ",
		ReduceOnly:  true,
		SizeUSD:     closeUSD,
		ExecPrice:   feedPD.Price,
		FeeUSD:      satAdd64(sliceCloseFeeUSD, bonusUSD),
		FeeMode:     types.EffectiveFeeMode(pos.FeeMode),
		RealizedPnL: sliceNetPnL,
		Timestamp:   now,
		BlockHeight: height,
	})
	chain.Emit(
		"PositionSoftLiquidated",
		"trader", pos.Trader.String(),
		"market_id", pos.MarketID,
		"side", pos.Side,
		"liquidator", keeper.String(),
		"closed_usd", strconv.FormatUint(closeUSD, 10),
		"remaining_usd", strconv.FormatUint(remPos.SizeUSD, 10),
		"remaining_collateral", strconv.FormatUint(remPos.CollateralAmt, 10),
		"bonus_usd", strconv.FormatUint(bonusUSD, 10),
		"mark_price", strconv.FormatUint(feedPD.Price, 10),
		"realized_pnl", sliceNetPnL.String(),
	)
	return true
}
