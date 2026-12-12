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

type rejectedBatchOrder struct {
	ord    *types.Order
	reason string
}

type batchEntry struct {
	ord       *types.Order
	isLong    bool
	isBuy     bool
	effSize   uint64
	closeInfo closeSlice
}

func satAdd64(a, b uint64) uint64 {
	if a > ^uint64(0)-b {
		return ^uint64(0)
	}
	return a + b
}

func addU64(a, b uint64) (uint64, bool) {
	if a > ^uint64(0)-b {
		return 0, false
	}
	return a + b, true
}

func subSat64(a, b uint64) uint64 {
	if b >= a {
		return 0
	}
	return a - b
}

func minU64(a, b uint64) uint64 {
	if a < b {
		return a
	}
	return b
}

func maxU64(a, b uint64) uint64 {
	if a > b {
		return a
	}
	return b
}

func isCowFeeDiscountEligible(ord *types.Order) bool {
	return ord.ReduceOnly || types.EffectiveFeeMode(ord.FeeMode) != types.FeeModePnLShare
}

func rejectOrCondSkip(ord *types.Order, reason string) string {
	if ord.OrderType == types.OrderMarket {
		return reason
	}
	return "cond_skip"
}

func clearMarketBatch(
	cur realm,
	rec *marketRecord,
	candidates []*types.Order,
	keeper address,
	feedPD types_v2.PriceData,
	gnotPriceUSD uint64,
	now int64,
	height int64,
) (executed, skipped int) {
	if len(candidates) == 0 {
		return 0, 0
	}

	accrueMarket(rec, now)

	ugnotFactorBps := lp_vault.UgnotFactorBps()
	active := make([]batchEntry, 0, len(candidates))
	deferred := make([]*types.Order, 0)
	rejected := make([]rejectedBatchOrder, 0)
	seenPos := make(map[string]bool)

	for _, ord := range candidates {
		posKey := types.PositionKey(ord.Trader, ord.MarketID, ord.Side)
		if seenPos[posKey] {
			deferred = append(deferred, ord)
			continue
		}
		seenPos[posKey] = true

		if !ord.ReduceOnly && (closeOnly || rec.cfg.ReduceOnly || lp_vault.IsCloseOnly()) {
			if ord.OrderType == types.OrderMarket {
				rejected = append(rejected, rejectedBatchOrder{ord: ord, reason: "close_only"})
			} else {
				skipped++
			}
			continue
		}

		isLong := ord.Side == types.SideLong
		if ord.ReduceOnly {
			pRaw := positions.Get(posKey)
			if pRaw == nil {
				rejected = append(rejected, rejectedBatchOrder{ord: ord, reason: "position_missing"})
				continue
			}
			pos := pRaw.(*types.Position)
			if pos.CollateralDenom != ord.CollateralDenom {
				rejected = append(rejected, rejectedBatchOrder{ord: ord, reason: "collateral_denom_mismatch"})
				continue
			}
			cs := computeCloseSlice(pos, ord.SizeDeltaUSD, rec.state, rec.cfg, feedPD.Price, gnotPriceUSD, ugnotFactorBps)
			active = append(active, batchEntry{
				ord:       ord,
				isLong:    isLong,
				isBuy:     !isLong,
				effSize:   cs.closeUSD,
				closeInfo: cs,
			})
		} else {
			active = append(active, batchEntry{
				ord:     ord,
				isLong:  isLong,
				isBuy:   isLong,
				effSize: ord.SizeDeltaUSD,
			})
		}
	}

	basePoolAusdc := lp_vault.LPPoolAusdc()
	baseOpenPoolEqUSD := conservativeOpenPoolEquityUSD(rec, feedPD.Price)
	maxUtilBps := lp_vault.MaxUtilizationBps()
	baseGrossOI, baseNetOI, resBaseOk := totalOIExposureAcrossMarkets()
	baseTotalUgnotOI, ugnotBaseOk := totalUgnotGrossOI()
	if !resBaseOk || !ugnotBaseOk {
		panic(ErrMathOverflow)
	}

	var finalPlan math.BatchClearingPlan
	var finalFeeTotalBuy, finalFeeTotalSell, finalFeeMatched uint64
	var finalFeeCapByID map[uint64]uint64
	for pass := 0; pass <= len(candidates) && len(active) > 0; pass++ {
		var totalBuy, totalSell uint64
		traderBuy := make(map[string]uint64)
		traderSell := make(map[string]uint64)
		overflowIdx := -1
		for i, e := range active {
			trKey := e.ord.Trader.String()
			if e.isBuy {
				next, ok := addU64(totalBuy, e.effSize)
				if !ok {
					overflowIdx = i
					break
				}
				trNext, trOk := addU64(traderBuy[trKey], e.effSize)
				if !trOk {
					overflowIdx = i
					break
				}
				totalBuy = next
				traderBuy[trKey] = trNext
			} else {
				next, ok := addU64(totalSell, e.effSize)
				if !ok {
					overflowIdx = i
					break
				}
				trNext, trOk := addU64(traderSell[trKey], e.effSize)
				if !trOk {
					overflowIdx = i
					break
				}
				totalSell = next
				traderSell[trKey] = trNext
			}
		}
		if overflowIdx >= 0 {
			deferred = append(deferred, active[overflowIdx].ord)
			active = append(active[:overflowIdx], active[overflowIdx+1:]...)
			continue
		}

		// Compute CoW fee-discount matching supply excluding zero-upfront PNL_SHARE opens,
		// netting opposing per-trader flow on the same market, and enforcing P2 anti-wash guards.
		var feeTotalBuy, feeTotalSell uint64
		feeCapByID := make(map[uint64]uint64, len(active))
		batchAlloc := make(map[string]uint64)
		eligBuyTraders := make(map[string]bool)
		eligSellTraders := make(map[string]bool)
		for _, e := range active {
			if !isCowFeeDiscountEligible(e.ord) {
				feeCapByID[e.ord.OrderID] = 0
				continue
			}
			trKey := e.ord.Trader.String()
			var rawCap uint64
			if e.isBuy {
				netBuy := subSat64(traderBuy[trKey], traderSell[trKey])
				rawCap = minU64(e.effSize, netBuy)
			} else {
				netSell := subSat64(traderSell[trKey], traderBuy[trKey])
				rawCap = minU64(e.effSize, netSell)
			}
			capUSD := cowRemainingDiscountCap(rec.cfg, e.ord.Trader, e.isBuy, rawCap, batchAlloc[trKey], now)
			batchAlloc[trKey] = satAdd64(batchAlloc[trKey], capUSD)
			feeCapByID[e.ord.OrderID] = capUSD
			if capUSD > 0 {
				if e.isBuy {
					feeTotalBuy += capUSD
					eligBuyTraders[trKey] = true
				} else {
					feeTotalSell += capUSD
					eligSellTraders[trKey] = true
				}
			}
		}
		feeMatched := minU64(feeTotalBuy, feeTotalSell)
		if feeMatched > 0 && rec.cfg.CowPairCooldownSec > 0 && len(eligBuyTraders) == 1 && len(eligSellTraders) == 1 {
			var bKey, sKey string
			for k := range eligBuyTraders {
				bKey = k
			}
			for k := range eligSellTraders {
				sKey = k
			}
			if isCowPairInCooldown(rec.cfg.MarketID, canonicalPairKey(bKey, sKey), rec.cfg.CowPairCooldownSec, now) {
				feeMatched = 0
			}
		}

		plan, ok := math.ComputeBatchClearing(
			feedPD.Price,
			rec.state.LongSizeUSD,
			rec.state.ShortSizeUSD,
			totalBuy,
			totalSell,
			rec.cfg.SkewScaleUSD,
		)
		if !ok {
			for _, e := range active {
				deferred = append(deferred, e.ord)
			}
			active = nil
			break
		}

		projLong := rec.state.LongSizeUSD
		projShort := rec.state.ShortSizeUSD
		projUgnotLong := rec.state.LongUgnotSizeUSD
		projUgnotShort := rec.state.ShortUgnotSizeUSD
		projTotalUgnotOI := baseTotalUgnotOI
		projGrossOI := baseGrossOI
		projOtherNetOI := subSat64(baseNetOI, marketNetSkew(rec.state.LongSizeUSD, rec.state.ShortSizeUSD))
		projPoolAusdc := basePoolAusdc
		hardDrop := make(map[int]string)
		slipDrops := make(map[int]bool)

		// Pass A: Validate closes first (close-before-open frees OI & reserves conservatively).
		for i, e := range active {
			if !e.ord.ReduceOnly {
				continue
			}
			execPrice := plan.SellExecPrice
			sideTotal := plan.TotalSellUSD
			if e.isBuy {
				execPrice = plan.BuyExecPrice
				sideTotal = plan.TotalBuyUSD
			}

			hasSlip := (e.isLong && execPrice < e.ord.AcceptablePrice) || (!e.isLong && execPrice > e.ord.AcceptablePrice)
			if hasSlip {
				slipDrops[i] = true
			}

			pRaw := positions.Get(types.PositionKey(e.ord.Trader, e.ord.MarketID, e.ord.Side))
			if pRaw == nil {
				hardDrop[i] = "position_missing"
				continue
			}
			pos := pRaw.(*types.Position)
			if pos.CollateralDenom != e.ord.CollateralDenom {
				hardDrop[i] = "collateral_denom_mismatch"
				continue
			}

			grossPnL, gOk := math.PositionPnLUSD(pos.Side, e.closeInfo.closeUSD, e.closeInfo.closeBase, execPrice)
			fundOwed, borrowOwed, aOk := computeSliceAccrual(rec, pos, e.closeInfo.closeUSD, e.closeInfo.closeBase)
			closeNotional, nOk := fp.MulDiv64Ceil(e.closeInfo.closeBase, execPrice, fp.PriceScale)
			if !gOk || !aOk || !nOk {
				hardDrop[i] = "defer"
				continue
			}
			pnlExclFee, s1 := grossPnL.Sub(fundOwed)
			preFeePnL, s2 := pnlExclFee.Sub(types_v2.I128FromUint64(borrowOwed))
			if !s1 || !s2 {
				hardDrop[i] = "defer"
				continue
			}
			feeSideTotal := feeTotalSell
			if e.isBuy {
				feeSideTotal = feeTotalBuy
			}
			ov := batchExecOverride{
				active:            true,
				execPrice:         execPrice,
				sideTotalUSD:      sideTotal,
				matchedUSD:        plan.MatchedUSD,
				cowFeeDiscountBps: rec.cfg.CowFeeDiscountBps,
				feeCapActive:      true,
				feeSideTotalUSD:   feeSideTotal,
				feeMatchedUSD:     feeMatched,
				feeOrderCapUSD:    feeCapByID[e.ord.OrderID],
			}
			rawCloseFeeUSD, _, _, fOk := computeCloseFee(rec, pos, closeNotional, e.closeInfo.closeUSD, preFeePnL, now, ov)
			netPnL, s3 := preFeePnL.Sub(types_v2.I128FromUint64(rawCloseFeeUSD))
			if !fOk || !s3 {
				hardDrop[i] = "defer"
				continue
			}

			if !hasSlip {
				if !netPnL.IsNeg() && pnlExclFee.IsPos() {
					var pnlTokens uint64
					if pnlExclFee.Mag.Hi != 0 {
						pnlTokens = projPoolAusdc
					} else {
						pt, tokOk := fp.Usd8ToTokens6Ceil(pnlExclFee.Mag.Lo)
						if !tokOk {
							pnlTokens = projPoolAusdc
						} else {
							pnlTokens = pt
						}
					}
					projPoolAusdc = subSat64(projPoolAusdc, pnlTokens)
				}
				if pos.CollateralDenom == types.CollateralAUSDC {
					var projBadDebt uint64
					if netPnL.IsNeg() {
						if netPnL.Mag.Hi != 0 {
							projBadDebt = 1
						} else if lossTok, lOk := fp.Usd8ToTokens6Ceil(netPnL.Mag.Lo); !lOk || lossTok > e.closeInfo.marginToRelease {
							projBadDebt = 1
						}
					}
					divertTok := calcDivertFundingAusdc(rec.cfg, projLong, projShort, pos.CollateralDenom, projBadDebt, fundOwed)
					projPoolAusdc = subSat64(projPoolAusdc, divertTok)
				}
				if e.isLong && projLong >= e.effSize {
					projLong -= e.effSize
				} else if !e.isLong && projShort >= e.effSize {
					projShort -= e.effSize
				}
				if pos.CollateralDenom == types.CollateralUGNOT {
					if e.isLong {
						projUgnotLong = subSat64(projUgnotLong, e.effSize)
					} else {
						projUgnotShort = subSat64(projUgnotShort, e.effSize)
					}
					projTotalUgnotOI = subSat64(projTotalUgnotOI, e.effSize)
				}
				projGrossOI = subSat64(projGrossOI, e.effSize)
			}
		}

		// Pass B: Validate opens against updated projections (hard rejections precede slippage pruning).
		for i, e := range active {
			if e.ord.ReduceOnly {
				continue
			}
			execPrice := plan.SellExecPrice
			sideTotal := plan.TotalSellUSD
			if e.isBuy {
				execPrice = plan.BuyExecPrice
				sideTotal = plan.TotalBuyUSD
			}
			hasSlip := (e.isLong && execPrice > e.ord.AcceptablePrice) || (!e.isLong && execPrice < e.ord.AcceptablePrice)
			if hasSlip {
				slipDrops[i] = true
			}

			ordFeeMode := types.EffectiveFeeMode(e.ord.FeeMode)
			var existingPos *types.Position
			var accruedDebtUSD uint64
			var fundingCreditUSD uint64
			if pRaw := positions.Get(types.PositionKey(e.ord.Trader, e.ord.MarketID, e.ord.Side)); pRaw != nil {
				existingPos = pRaw.(*types.Position)
				if existingPos.CollateralDenom != e.ord.CollateralDenom {
					hardDrop[i] = rejectOrCondSkip(e.ord, "collateral_denom_mismatch")
					continue
				}
				if types.EffectiveFeeMode(existingPos.FeeMode) != ordFeeMode {
					hardDrop[i] = rejectOrCondSkip(e.ord, "fee_mode_mismatch")
					continue
				}
				fundOwed, borrowOwed, aOk := computePositionAccrual(rec, existingPos)
				if !aOk {
					hardDrop[i] = "defer"
					continue
				}
				accruedDebtUSD = borrowOwed
				if fundOwed.IsPos() {
					nextDebt, dOk := addU64(accruedDebtUSD, fundOwed.Mag.Lo)
					if fundOwed.Mag.Hi != 0 || !dOk {
						hardDrop[i] = "defer"
						continue
					}
					accruedDebtUSD = nextDebt
				} else if fundOwed.IsNeg() {
					if fundOwed.Mag.Hi != 0 {
						hardDrop[i] = "defer"
						continue
					}
					fundingCreditUSD = fundOwed.Mag.Lo
				}
			}
			if ordFeeMode == types.FeeModePnLShare {
				if rec.cfg.PnLShareBps == 0 {
					hardDrop[i] = rejectOrCondSkip(e.ord, "pnl_share_disabled")
					continue
				}
				if pnlShareSkewCapExceeded(rec.cfg, projLong, projShort, e.isLong, e.ord.SizeDeltaUSD) {
					hardDrop[i] = rejectOrCondSkip(e.ord, "pnl_share_skew_cap")
					continue
				}
			}

			deltaBase, ok := sizeToBase(e.isLong, e.ord.SizeDeltaUSD, execPrice)
			if !ok || deltaBase == 0 {
				hardDrop[i] = "defer"
				continue
			}
			feeSideTotal := feeTotalSell
			if e.isBuy {
				feeSideTotal = feeTotalBuy
			}
			ov := batchExecOverride{
				active:            true,
				execPrice:         execPrice,
				sideTotalUSD:      sideTotal,
				matchedUSD:        plan.MatchedUSD,
				cowFeeDiscountBps: rec.cfg.CowFeeDiscountBps,
				feeCapActive:      true,
				feeSideTotalUSD:   feeSideTotal,
				feeMatchedUSD:     feeMatched,
				feeOrderCapUSD:    feeCapByID[e.ord.OrderID],
			}
			rawOpenFeeUSD, baseOpenFeeUSD, cowMatchedUSD, ok := computeOpenFee(rec, ordFeeMode, e.ord.SizeDeltaUSD, ov)
			skewMatchedUSD := maxU64(cowMatchedUSD, rawBatchMatchedPortion(e.ord.SizeDeltaUSD, ov))
			skewRes, sOk := applySkewFeeAdjustment(
				rec.cfg,
				ordFeeMode,
				e.ord.SizeDeltaUSD,
				e.ord.SizeDeltaUSD,
				projLong,
				projShort,
				e.isLong,
				true,
				rawOpenFeeUSD,
				baseOpenFeeUSD,
				skewMatchedUSD,
			)
			if !ok || !sOk {
				hardDrop[i] = "defer"
				continue
			}
			openFeeUSD := skewRes.feeUSD
			totalFeeUSD, tfOk := addU64(openFeeUSD, accruedDebtUSD)
			if !tfOk {
				hardDrop[i] = "defer"
				continue
			}
			feeTokens, ok := math.UsdToCollateralCeil(e.ord.CollateralDenom, totalFeeUSD, gnotPriceUSD)
			if !ok {
				hardDrop[i] = "defer"
				continue
			}

			var prevColl uint64
			if existingPos != nil {
				prevColl = existingPos.CollateralAmt
			}
			grossColl, gcOk := addU64(prevColl, e.ord.CollateralDelta)
			if !gcOk {
				hardDrop[i] = "defer"
				continue
			}
			if grossColl <= feeTokens {
				hardDrop[i] = rejectOrCondSkip(e.ord, "insufficient_margin")
				continue
			}
			newColl := grossColl - feeTokens

			var newSizeUSD, newSizeBase uint64
			if existingPos != nil {
				var szOk, bOk bool
				newSizeUSD, szOk = addU64(existingPos.SizeUSD, e.ord.SizeDeltaUSD)
				newSizeBase, bOk = addU64(existingPos.SizeBase, deltaBase)
				if !szOk || !bOk {
					hardDrop[i] = "defer"
					continue
				}
			} else {
				newSizeUSD = e.ord.SizeDeltaUSD
				newSizeBase = deltaBase
			}
			newEntryPrice, ok := fp.MulDiv64Floor(newSizeUSD, fp.PriceScale, newSizeBase)
			if !ok || newEntryPrice == 0 {
				hardDrop[i] = "defer"
				continue
			}

			collUSD, ok := math.CollateralValueUSD(e.ord.CollateralDenom, newColl, gnotPriceUSD, ugnotFactorBps)
			if !ok {
				hardDrop[i] = "defer"
				continue
			}
			initMargin, ok := fp.MulDiv64Ceil(newSizeUSD, fp.BpsScale, rec.cfg.MaxLeverageBps)
			if !ok {
				hardDrop[i] = "defer"
				continue
			}
			if collUSD < initMargin {
				hardDrop[i] = rejectOrCondSkip(e.ord, "max_leverage")
				continue
			}

			var posShareBps uint64
			if ordFeeMode == types.FeeModePnLShare {
				posShareBps = effectiveLockedPnLShareBps(existingPos, rec.cfg.PnLShareBps)
			}

			var candidatePos types.Position
			if e.isLong {
				candidatePos = types.Position{
					Trader:           e.ord.Trader,
					MarketID:         e.ord.MarketID,
					Side:             e.ord.Side,
					CollateralDenom:  e.ord.CollateralDenom,
					CollateralAmt:    newColl,
					SizeUSD:          newSizeUSD,
					SizeBase:         newSizeBase,
					EntryPrice:       newEntryPrice,
					EntryFundingCum:  rec.state.CumFundingLong,
					EntryBorrowCum:   rec.state.CumBorrowLong,
					FeeMode:          ordFeeMode,
					PnLShareBps:      posShareBps,
					OpenedAtTime:     now,
					LastUpdatedTime:  now,
					LastUpdatedBlock: height,
				}
			} else {
				candidatePos = types.Position{
					Trader:           e.ord.Trader,
					MarketID:         e.ord.MarketID,
					Side:             e.ord.Side,
					CollateralDenom:  e.ord.CollateralDenom,
					CollateralAmt:    newColl,
					SizeUSD:          newSizeUSD,
					SizeBase:         newSizeBase,
					EntryPrice:       newEntryPrice,
					EntryFundingCum:  rec.state.CumFundingShort,
					EntryBorrowCum:   rec.state.CumBorrowShort,
					FeeMode:          ordFeeMode,
					PnLShareBps:      posShareBps,
					OpenedAtTime:     now,
					LastUpdatedTime:  now,
					LastUpdatedBlock: height,
				}
			}
			eval, ok := math.EvaluatePosition(candidatePos, rec.state, rec.cfg, feedPD.Price, gnotPriceUSD, ugnotFactorBps)
			if !ok || eval.Liquidatable || eval.SoftLiquidatable {
				hardDrop[i] = rejectOrCondSkip(e.ord, "unhealthy_post_open")
				continue
			}

			nextLong, longOk := addU64(projLong, e.ord.SizeDeltaUSD)
			if e.isLong && (!longOk || (rec.cfg.MaxLongOIUSD > 0 && nextLong > rec.cfg.MaxLongOIUSD)) {
				hardDrop[i] = rejectOrCondSkip(e.ord, "max_oi")
				continue
			}
			nextShort, shortOk := addU64(projShort, e.ord.SizeDeltaUSD)
			if !e.isLong && (!shortOk || (rec.cfg.MaxShortOIUSD > 0 && nextShort > rec.cfg.MaxShortOIUSD)) {
				hardDrop[i] = rejectOrCondSkip(e.ord, "max_oi")
				continue
			}

			poolDropUSD, _ := fp.Tokens6ToUsd8(subSat64(basePoolAusdc, projPoolAusdc))
			projPoolEqUSD := subSat64(baseOpenPoolEqUSD, poolDropUSD)
			candLong, candShort := projLong, projShort
			if e.isLong {
				candLong = nextLong
			} else {
				candShort = nextShort
			}
			nextGrossOI, resOk := addU64(projGrossOI, e.ord.SizeDeltaUSD)
			nextNetOI, netOk := addU64(projOtherNetOI, marketNetSkew(candLong, candShort))
			if !resOk || !netOk || utilizationExceeded(projPoolEqUSD, maxUtilBps, nextGrossOI, nextNetOI) {
				hardDrop[i] = rejectOrCondSkip(e.ord, "max_utilization")
				continue
			}
			if ugnotOpenCapExceeded(rec.cfg, projUgnotLong, projUgnotShort, projTotalUgnotOI, projPoolEqUSD, e.isLong, e.ord.CollateralDenom, e.ord.SizeDeltaUSD) {
				hardDrop[i] = rejectOrCondSkip(e.ord, "ugnot_oi_cap")
				continue
			}

			if !hasSlip {
				if e.isLong {
					projLong = nextLong
				} else {
					projShort = nextShort
				}
				if e.ord.CollateralDenom == types.CollateralUGNOT {
					if e.isLong {
						projUgnotLong = satAdd64(projUgnotLong, e.ord.SizeDeltaUSD)
					} else {
						projUgnotShort = satAdd64(projUgnotShort, e.ord.SizeDeltaUSD)
					}
					projTotalUgnotOI = satAdd64(projTotalUgnotOI, e.ord.SizeDeltaUSD)
				}
				projGrossOI = nextGrossOI
				if fundingCreditUSD > 0 {
					projPoolAusdc = subSat64(projPoolAusdc, fp.Usd8ToTokens6Floor(fundingCreditUSD))
				}
			}
		}

		if len(hardDrop) > 0 {
			nextActive := make([]batchEntry, 0, len(active)-len(hardDrop))
			for i, e := range active {
				reason, dropped := hardDrop[i]
				if !dropped {
					nextActive = append(nextActive, e)
					continue
				}
				if reason == "defer" {
					deferred = append(deferred, e.ord)
				} else if reason == "cond_skip" {
					skipped++
				} else {
					rejected = append(rejected, rejectedBatchOrder{ord: e.ord, reason: reason})
				}
			}
			active = nextActive
			continue
		}

		if len(slipDrops) > 0 {
			nextActive := make([]batchEntry, 0, len(active)-len(slipDrops))
			for i, e := range active {
				if !slipDrops[i] {
					nextActive = append(nextActive, e)
					continue
				}
				if e.ord.OrderType == types.OrderMarket {
					rejected = append(rejected, rejectedBatchOrder{ord: e.ord, reason: "slippage"})
				} else {
					skipped++
				}
			}
			active = nextActive
			continue
		}

		finalPlan = plan
		finalFeeTotalBuy = feeTotalBuy
		finalFeeTotalSell = feeTotalSell
		finalFeeMatched = feeMatched
		finalFeeCapByID = feeCapByID
		break
	}

	for _, r := range rejected {
		if orders.Has(types.OrderKey(r.ord.OrderID)) {
			autoCancelOrder(cur, r.ord, keeper, r.reason)
			skipped++
		}
	}

	closes := make([]batchEntry, 0, len(active))
	opens := make([]batchEntry, 0, len(active))
	for _, e := range active {
		if e.ord.ReduceOnly {
			closes = append(closes, e)
		} else {
			opens = append(opens, e)
		}
	}

	batchExec := 0
	var execBuyUSD, execSellUSD, batchFeeSavedUSD uint64
	execBuyTraders := make(map[string]bool)
	execSellTraders := make(map[string]bool)

	runEntry := func(e batchEntry) {
		if !orders.Has(types.OrderKey(e.ord.OrderID)) {
			return
		}
		ov := batchExecOverride{
			active:            true,
			execPrice:         finalPlan.SellExecPrice,
			sideTotalUSD:      finalPlan.TotalSellUSD,
			matchedUSD:        finalPlan.MatchedUSD,
			cowFeeDiscountBps: rec.cfg.CowFeeDiscountBps,
			feeCapActive:      true,
			feeSideTotalUSD:   finalFeeTotalSell,
			feeMatchedUSD:     finalFeeMatched,
			feeOrderCapUSD:    finalFeeCapByID[e.ord.OrderID],
		}
		if e.isBuy {
			ov.execPrice = finalPlan.BuyExecPrice
			ov.sideTotalUSD = finalPlan.TotalBuyUSD
			ov.feeSideTotalUSD = finalFeeTotalBuy
		}
		ok, saved := settleOrderWithOverride(cur, e.ord, keeper, feedPD, gnotPriceUSD, now, height, ov, false)
		if ok {
			executed++
			batchExec++
			batchFeeSavedUSD = satAdd64(batchFeeSavedUSD, saved)
			if e.isBuy {
				execBuyUSD = satAdd64(execBuyUSD, e.effSize)
			} else {
				execSellUSD = satAdd64(execSellUSD, e.effSize)
			}
			if saved > 0 && finalFeeMatched > 0 && ov.feeSideTotalUSD > 0 && ov.feeOrderCapUSD > 0 {
				discMatched, mOk := fp.MulDiv64Ceil(finalFeeMatched, ov.feeOrderCapUSD, ov.feeSideTotalUSD)
				if !mOk || discMatched > ov.feeOrderCapUSD {
					discMatched = ov.feeOrderCapUSD
				}
				recordCowTraderDiscount(rec.cfg, e.ord.Trader, e.isBuy, discMatched, now)
				if e.isBuy {
					execBuyTraders[e.ord.Trader.String()] = true
				} else {
					execSellTraders[e.ord.Trader.String()] = true
				}
			}
		} else {
			skipped++
		}
	}

	for _, e := range closes {
		runEntry(e)
	}
	for _, e := range opens {
		runEntry(e)
	}

	if rec.cfg.CowPairCooldownSec > 0 && batchFeeSavedUSD > 0 && len(execBuyTraders) == 1 && len(execSellTraders) == 1 {
		var bKey, sKey string
		for k := range execBuyTraders {
			bKey = k
		}
		for k := range execSellTraders {
			sKey = k
		}
		recordCowPairDiscount(rec.cfg.MarketID, canonicalPairKey(bKey, sKey), now)
	}

	actualMatched := execBuyUSD
	if execSellUSD < actualMatched {
		actualMatched = execSellUSD
	}
	if actualMatched > 0 {
		rec.state.TotalCowMatchedUSD = satAdd64(rec.state.TotalCowMatchedUSD, actualMatched)
		rec.state.TotalCowFeeSavedUSD = satAdd64(rec.state.TotalCowFeeSavedUSD, batchFeeSavedUSD)
		rec.state.TotalCowBatches = satAdd64(rec.state.TotalCowBatches, 1)
	}
	if batchExec > 0 {
		chain.Emit(
			"BatchCleared",
			"market_id", rec.cfg.MarketID,
			"feed_id", rec.cfg.FeedID,
			"order_count", strconv.Itoa(batchExec),
			"total_buy_usd", strconv.FormatUint(execBuyUSD, 10),
			"total_sell_usd", strconv.FormatUint(execSellUSD, 10),
			"matched_usd", strconv.FormatUint(actualMatched, 10),
			"buy_exec_price", strconv.FormatUint(finalPlan.BuyExecPrice, 10),
			"sell_exec_price", strconv.FormatUint(finalPlan.SellExecPrice, 10),
			"impact_bps", strconv.FormatInt(finalPlan.ImpactBps, 10),
			"fee_saved_usd", strconv.FormatUint(batchFeeSavedUSD, 10),
		)
	}

	for _, ord := range deferred {
		if !orders.Has(types.OrderKey(ord.OrderID)) {
			continue
		}
		ok, _ := settleOrderWithOverride(cur, ord, keeper, feedPD, gnotPriceUSD, now, height, batchExecOverride{}, false)
		if ok {
			executed++
		} else {
			skipped++
		}
	}

	return executed, skipped
}
