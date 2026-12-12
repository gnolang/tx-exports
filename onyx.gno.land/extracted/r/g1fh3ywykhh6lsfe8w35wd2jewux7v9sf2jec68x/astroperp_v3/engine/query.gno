package engine

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/lp_vault"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/oracle_adapter"
)

func Admin() address               { return admin }
func SelfAddress() address         { return selfAddr }
func PendingAdmin() address        { return pendingAdmin }
func Guardian() address            { return guardian }
func VaultAddress() address        { return vaultAddr }
func IsPaused() bool               { return paused }
func IsCloseOnly() bool            { return closeOnly }
func MinExecFeeUgnot() uint64      { return minExecFeeUgnot }
func PendingExecFeesUgnot() uint64 { return pendingExecFeesUgnot }
func PendingOrderCount() int       { return orders.Size() }
func OpenPositionCount() int       { return positions.Size() }
func MarketCount() int             { return len(marketIDs) }

func GetMarket(marketID string) (types.MarketConfig, types.MarketState, bool) {
	rec, ok := getMarket(marketID)
	if !ok {
		return types.MarketConfig{}, types.MarketState{}, false
	}
	return rec.cfg, rec.state, true
}

func GetPosition(trader address, marketID, side string) (types.Position, bool) {
	normSide := types.NormalizeSide(side)
	if !trader.IsValid() || normSide == "" {
		return types.Position{}, false
	}
	v := positions.Get(types.PositionKey(trader, marketID, normSide))
	if v == nil {
		return types.Position{}, false
	}
	return *v.(*types.Position), true
}

func GetOrder(orderID uint64) (types.Order, bool) {
	v := orders.Get(types.OrderKey(orderID))
	if v == nil {
		return types.Order{}, false
	}
	return *v.(*types.Order), true
}

func recentTradesList(limit int) []types.TradeRecord {
	if limit <= 0 || limit > tradeCount {
		limit = tradeCount
	}
	if limit == 0 {
		return nil
	}
	out := make([]types.TradeRecord, limit)
	for i := 0; i < limit; i++ {
		idx := (tradeHead - 1 - i + types.MaxRecentTrades) % types.MaxRecentTrades
		out[i] = recentTrades[idx]
	}
	return out
}

func ExportStateJSON() string {
	var totalCowMatched, totalCowSaved, totalCowBatches, totalPnLShareFees uint64
	var totalSkewFeeWaived, totalMakerRebates, totalLossRebates uint64
	var totalSoftLiqCount, totalSoftLiqClosed uint64
	for _, id := range marketIDs {
		rec, ok := getMarket(id)
		if !ok {
			continue
		}
		totalCowMatched = satAdd64(totalCowMatched, rec.state.TotalCowMatchedUSD)
		totalCowSaved = satAdd64(totalCowSaved, rec.state.TotalCowFeeSavedUSD)
		totalCowBatches = satAdd64(totalCowBatches, rec.state.TotalCowBatches)
		totalPnLShareFees = satAdd64(totalPnLShareFees, rec.state.TotalPnLShareFeesUSD)
		totalSkewFeeWaived = satAdd64(totalSkewFeeWaived, rec.state.TotalSkewFeeWaivedUSD)
		totalMakerRebates = satAdd64(totalMakerRebates, rec.state.TotalMakerRebatesUSD)
		totalLossRebates = satAdd64(totalLossRebates, rec.state.TotalLossRebatesUSD)
		totalSoftLiqCount = satAdd64(totalSoftLiqCount, rec.state.TotalSoftLiqCount)
		totalSoftLiqClosed = satAdd64(totalSoftLiqClosed, rec.state.TotalSoftLiqClosedUSD)
	}

	var b strings.Builder
	b.WriteString(`{"chain_id":"`)
	b.WriteString(types_v2.EscapeJSON(runtime.ChainID()))
	b.WriteString(`","block_height":`)
	b.WriteString(strconv.FormatInt(runtime.ChainHeight(), 10))
	b.WriteString(`,"block_time":`)
	b.WriteString(strconv.FormatInt(time.Now().Unix(), 10))
	b.WriteString(`,"paused":`)
	b.WriteString(strconv.FormatBool(paused))
	b.WriteString(`,"close_only":`)
	b.WriteString(strconv.FormatBool(closeOnly))
	b.WriteString(`,"admin":"`)
	b.WriteString(types_v2.EscapeJSON(admin.String()))
	b.WriteString(`","pending_admin":"`)
	b.WriteString(types_v2.EscapeJSON(pendingAdmin.String()))
	b.WriteString(`","guardian":"`)
	b.WriteString(types_v2.EscapeJSON(guardian.String()))
	b.WriteString(`","vault":"`)
	b.WriteString(types_v2.EscapeJSON(vaultAddr.String()))
	b.WriteString(`","self_address":"`)
	b.WriteString(types_v2.EscapeJSON(selfAddr.String()))
	b.WriteString(`","min_exec_fee_ugnot":`)
	b.WriteString(strconv.FormatUint(minExecFeeUgnot, 10))
	b.WriteString(`,"pending_exec_fees_ugnot":`)
	b.WriteString(strconv.FormatUint(pendingExecFeesUgnot, 10))
	b.WriteString(`,"market_count":`)
	b.WriteString(strconv.Itoa(len(marketIDs)))
	b.WriteString(`,"pending_order_count":`)
	b.WriteString(strconv.Itoa(orders.Size()))
	b.WriteString(`,"open_position_count":`)
	b.WriteString(strconv.Itoa(positions.Size()))
	b.WriteString(`,"next_order_id":`)
	b.WriteString(strconv.FormatUint(nextOrderID, 10))
	b.WriteString(`,"lp_pool_ausdc":`)
	b.WriteString(strconv.FormatUint(lp_vault.LPPoolAusdc(), 10))
	b.WriteString(`,"senior_pool_ausdc":`)
	b.WriteString(strconv.FormatUint(lp_vault.SeniorPoolAusdc(), 10))
	b.WriteString(`,"junior_pool_ausdc":`)
	b.WriteString(strconv.FormatUint(lp_vault.JuniorPoolAusdc(), 10))
	b.WriteString(`,"senior_fee_share_bps":`)
	b.WriteString(strconv.FormatUint(lp_vault.SeniorFeeShareBps(), 10))
	b.WriteString(`,"senior_pnl_gain_share_bps":`)
	b.WriteString(strconv.FormatUint(lp_vault.SeniorPnLGainShareBps(), 10))
	b.WriteString(`,"min_junior_ratio_bps":`)
	b.WriteString(strconv.FormatUint(lp_vault.MinJuniorRatioBps(), 10))
	b.WriteString(`,"insurance_ausdc":`)
	b.WriteString(strconv.FormatUint(lp_vault.InsuranceAusdc(), 10))
	b.WriteString(`,"loss_rebate_ausdc":`)
	b.WriteString(strconv.FormatUint(lp_vault.LossRebateAusdc(), 10))
	b.WriteString(`,"treasury_ugnot":`)
	b.WriteString(strconv.FormatUint(lp_vault.TreasuryUgnot(), 10))
	b.WriteString(`,"total_cow_matched_usd":`)
	b.WriteString(strconv.FormatUint(totalCowMatched, 10))
	b.WriteString(`,"total_cow_fee_saved_usd":`)
	b.WriteString(strconv.FormatUint(totalCowSaved, 10))
	b.WriteString(`,"total_cow_batches":`)
	b.WriteString(strconv.FormatUint(totalCowBatches, 10))
	b.WriteString(`,"total_pnl_share_fees_usd":`)
	b.WriteString(strconv.FormatUint(totalPnLShareFees, 10))
	b.WriteString(`,"total_skew_fee_waived_usd":`)
	b.WriteString(strconv.FormatUint(totalSkewFeeWaived, 10))
	b.WriteString(`,"total_maker_rebates_usd":`)
	b.WriteString(strconv.FormatUint(totalMakerRebates, 10))
	b.WriteString(`,"total_loss_rebates_usd":`)
	b.WriteString(strconv.FormatUint(totalLossRebates, 10))
	b.WriteString(`,"total_soft_liq_count":`)
	b.WriteString(strconv.FormatUint(totalSoftLiqCount, 10))
	b.WriteString(`,"total_soft_liq_closed_usd":`)
	b.WriteString(strconv.FormatUint(totalSoftLiqClosed, 10))
	totalUgnotOI, _ := totalUgnotGrossOI()
	b.WriteString(`,"total_ugnot_oi_usd":`)
	b.WriteString(strconv.FormatUint(totalUgnotOI, 10))
	b.WriteString(`,"ugnot_reserve_ausdc":`)
	b.WriteString(strconv.FormatUint(lp_vault.UgnotReserveAusdc(), 10))
	b.WriteString(`,"ugnot_reserve_target_ausdc":`)
	b.WriteString(strconv.FormatUint(lp_vault.UgnotReserveTargetAusdc(), 10))
	b.WriteString(`,"max_ugnot_oi_bps":`)
	b.WriteString(strconv.FormatUint(lp_vault.MaxUgnotOIBps(), 10))
	b.WriteString(`,"max_treasury_ugnot":`)
	b.WriteString(strconv.FormatUint(lp_vault.MaxTreasuryUgnot(), 10))
	b.WriteString(`,"lp_commit_required":`)
	b.WriteString(strconv.FormatBool(lpCommitRequired))
	b.WriteString(`,"lp_min_delay_blocks":`)
	b.WriteString(strconv.FormatInt(lpMinDelayBlocks, 10))
	b.WriteString(`,"lp_max_tick_offset_sec":`)
	b.WriteString(strconv.FormatInt(lpMaxTickOffsetSec, 10))
	b.WriteString(`,"lp_max_settle_window_sec":`)
	b.WriteString(strconv.FormatInt(lpMaxSettleWindowSec, 10))
	b.WriteString(`,"pending_lp_request_count":`)
	b.WriteString(strconv.Itoa(lpRequests.Size()))
	b.WriteString(`,"rfq_enabled":`)
	b.WriteString(strconv.FormatBool(rfqEnabled))
	b.WriteString(`,"rfq_taker_fee_bps":`)
	b.WriteString(strconv.FormatUint(rfqTakerFeeBps, 10))
	b.WriteString(`,"rfq_maker_fee_bps":`)
	b.WriteString(strconv.FormatUint(rfqMakerFeeBps, 10))
	b.WriteString(`,"rfq_max_oracle_dev_bps":`)
	b.WriteString(strconv.FormatUint(rfqMaxOracleDevBps, 10))
	var totalRfqVol, totalRfqCnt uint64
	for _, id := range marketIDs {
		rec, ok := getMarket(id)
		if !ok {
			continue
		}
		totalRfqVol = satAdd64(totalRfqVol, rec.state.TotalRfqVolumeUSD)
		totalRfqCnt = satAdd64(totalRfqCnt, rec.state.TotalRfqCount)
	}
	b.WriteString(`,"total_rfq_volume_usd":`)
	b.WriteString(strconv.FormatUint(totalRfqVol, 10))
	b.WriteString(`,"total_rfq_count":`)
	b.WriteString(strconv.FormatUint(totalRfqCnt, 10))
	b.WriteByte('}')
	return b.String()
}

func ExportMarketsJSON() string {
	var b strings.Builder
	b.WriteString(`{"markets":[`)
	for i, id := range marketIDs {
		if i > 0 {
			b.WriteByte(',')
		}
		rec, ok := getMarket(id)
		if !ok {
			continue
		}
		types.WriteMarketJSON(&b, rec.cfg, rec.state)
	}
	b.WriteString(`]}`)
	return b.String()
}

func ExportPositionsJSON(traderStr string) string {
	var b strings.Builder
	b.WriteString(`{"positions":[`)
	first := true
	prefix := strings.TrimSpace(traderStr)
	if prefix != "" {
		prefix = prefix + "|"
		positions.Iterate(prefix, prefix+"~", func(_ string, v any) bool {
			if !first {
				b.WriteByte(',')
			}
			first = false
			types.WritePositionJSON(&b, *v.(*types.Position))
			return false
		})
	}
	b.WriteString(`]}`)
	return b.String()
}

func ExportAllOpenPositionsJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 200 {
		limit = 100
	}
	var b strings.Builder
	b.WriteString(`{"total":`)
	b.WriteString(strconv.Itoa(positions.Size()))
	b.WriteString(`,"positions":[`)
	first := true
	positions.IterateByOffset(offset, limit, func(_ string, v any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		types.WritePositionJSON(&b, *v.(*types.Position))
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

func ExportPendingOrdersJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 200 {
		limit = 100
	}
	var b strings.Builder
	b.WriteString(`{"total":`)
	b.WriteString(strconv.Itoa(orders.Size()))
	b.WriteString(`,"orders":[`)
	first := true
	orders.IterateByOffset(offset, limit, func(_ string, v any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		types.WriteOrderJSON(&b, *v.(*types.Order))
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

func ExportRecentTradesJSON(limit int) string {
	list := recentTradesList(limit)
	var b strings.Builder
	b.WriteString(`{"trades":[`)
	for i, tr := range list {
		if i > 0 {
			b.WriteByte(',')
		}
		types.WriteTradeJSON(&b, tr)
	}
	b.WriteString(`]}`)
	return b.String()
}

// ExportSolvencyStatelessJSON evaluates live vault solvency for vm/qeval callers using stateless verification.
func ExportSolvencyStatelessJSON(packedBatchObs string) string {
	batchMap := parseBatchMap(packedBatchObs)
	verifiedFeeds := make(map[string]types_v2.PriceData)
	var netUPnL types_v2.I128

	for _, id := range marketIDs {
		rec, ok := getMarket(id)
		if !ok {
			continue
		}
		if rec.state.LongSizeUSD == 0 && rec.state.ShortSizeUSD == 0 {
			continue
		}
		basePD := resolveFeedFromBatchStateless(rec.cfg.FeedID, batchMap, verifiedFeeds)
		var quotePD types_v2.PriceData
		if rec.cfg.IsRatio() {
			quotePD = resolveFeedFromBatchStateless(rec.cfg.QuoteFeedID, batchMap, verifiedFeeds)
		}
		pd := computeSyntheticMarketPrice(rec.cfg, basePD, quotePD)
		mktUPnL, ok := math.MarketNetTraderUPnLUSD(rec.state, pd.Price)
		if !ok {
			panic(ErrMathOverflow)
		}
		netUPnL, ok = netUPnL.Add(mktUPnL)
		if !ok {
			panic(ErrMathOverflow)
		}
	}

	var gnotPrice uint64
	if packed, ok := batchMap["GNOT/USD"]; ok && packed != "" {
		gnotPrice = oracle_adapter.VerifyStateless("GNOT/USD", packed, 0, 0, 0).Price
	} else if latest, ok := oracle_adapter.ReadLatestBestEffort("GNOT/USD"); ok && latest.Price > 0 {
		gnotPrice = latest.Price
	}

	snap := lp_vault.GetSolvencySnapshot(netUPnL, gnotPrice)
	var b strings.Builder
	types.WriteSolvencyJSON(&b, snap)
	return b.String()
}
