package engine

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-astro000/astrooracle/types_v2"
	"gno.land/p/nym-astro000/astroperp_v2/math"
	"gno.land/p/nym-astro000/astroperp_v2/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/nym-astro000/astroperp_v3/lp_vault"
	"gno.land/r/nym-astro000/astroperp_v2/oracle_adapter"
)

var (
	lpCommitRequired       bool
	lpMinDelayBlocks       = int64(1)
	lpMaxTickOffsetSec     = MaxMarketTickOffsetSec
	lpMaxSettleWindowSec   = int64(60)
	lpMaxCrossFeedSkewSec  = int64(5)
	lpRequests             avl.Tree // LPRequestKey -> *types.LPRequest
	nextLPRequestID        uint64
)

func SetLPQueueConfig(cur realm, required bool, minDelayBlocks, maxTickOffsetSec, maxSettleWindowSec int64) {
	assertAdmin(cur)
	if minDelayBlocks < 1 || minDelayBlocks > 100 ||
		maxTickOffsetSec < 1 || maxTickOffsetSec > MaxMarketTickOffsetSec ||
		maxSettleWindowSec < 10 || maxSettleWindowSec > 600 {
		panic(ErrInvalidConfig)
	}
	lpCommitRequired = required
	lpMinDelayBlocks = minDelayBlocks
	lpMaxTickOffsetSec = maxTickOffsetSec
	lpMaxSettleWindowSec = maxSettleWindowSec
	chain.Emit(
		"LPQueueConfigUpdated",
		"required", strconv.FormatBool(required),
		"min_delay_blocks", strconv.FormatInt(minDelayBlocks, 10),
		"max_tick_offset_sec", strconv.FormatInt(maxTickOffsetSec, 10),
		"max_settle_window_sec", strconv.FormatInt(maxSettleWindowSec, 10),
	)
}

func LPCommitRequired() bool       { return lpCommitRequired }
func LPMinDelayBlocks() int64      { return lpMinDelayBlocks }
func LPMaxTickOffsetSec() int64    { return lpMaxTickOffsetSec }
func LPMaxSettleWindowSec() int64  { return lpMaxSettleWindowSec }
func PendingLPRequestCount() int   { return lpRequests.Size() }

func GetLPRequest(requestID uint64) (types.LPRequest, bool) {
	v := lpRequests.Get(types.LPRequestKey(requestID))
	if v == nil {
		return types.LPRequest{}, false
	}
	return *v.(*types.LPRequest), true
}

func ExportPendingLPRequestsJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 200 {
		limit = 100
	}
	var b strings.Builder
	b.WriteString(`{"total":`)
	b.WriteString(strconv.Itoa(lpRequests.Size()))
	b.WriteString(`,"requests":[`)
	first := true
	lpRequests.IterateByOffset(offset, limit, func(_ string, v any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		types.WriteLPRequestJSON(&b, *v.(*types.LPRequest))
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

func resolveFeedFromBatchWindow(
	cur realm,
	feedID string,
	batchMap map[string]string,
	cache map[string]types_v2.PriceData,
	minTs int64,
	maxTs int64,
) types_v2.PriceData {
	if pd, ok := cache[feedID]; ok {
		return pd
	}
	packed, found := batchMap[feedID]
	if !found || packed == "" {
		panic(ErrMissingPriceFeed)
	}
	pd := oracle_adapter.VerifyAndFetch(cross(cur), feedID, packed, minTs, maxTs, 0)
	cache[feedID] = pd
	return pd
}

func computeAggregatePoolMetricsWindow(
	cur realm,
	packedBatchObs string,
	minTs int64,
	maxTs int64,
	now int64,
) (netUPnL types_v2.I128, totalReserved uint64) {
	batchMap := parseBatchMap(packedBatchObs)
	verifiedFeeds := make(map[string]types_v2.PriceData)
	var totalGross, totalNet uint64

	for _, id := range marketIDs {
		rec, ok := getMarket(id)
		if !ok || (rec.state.LongSizeUSD == 0 && rec.state.ShortSizeUSD == 0) {
			continue
		}
		accrueMarket(rec, now)
		mktGross, oiOk := addU64(rec.state.LongSizeUSD, rec.state.ShortSizeUSD)
		if !oiOk {
			panic(ErrMathOverflow)
		}
		var gOk, nOk bool
		totalGross, gOk = addU64(totalGross, mktGross)
		totalNet, nOk = addU64(totalNet, marketNetSkew(rec.state.LongSizeUSD, rec.state.ShortSizeUSD))
		if !gOk || !nOk {
			panic(ErrMathOverflow)
		}

		basePD := resolveFeedFromBatchWindow(cur, rec.cfg.FeedID, batchMap, verifiedFeeds, minTs, maxTs)
		var quotePD types_v2.PriceData
		if rec.cfg.IsRatio() {
			quotePD = resolveFeedFromBatchWindow(cur, rec.cfg.QuoteFeedID, batchMap, verifiedFeeds, minTs, maxTs)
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
	if len(verifiedFeeds) > 1 && lpMaxCrossFeedSkewSec > 0 {
		var minFeedTs, maxFeedTs int64
		first := true
		for _, pd := range verifiedFeeds {
			if first {
				minFeedTs, maxFeedTs = pd.Timestamp, pd.Timestamp
				first = false
			} else {
				if pd.Timestamp < minFeedTs {
					minFeedTs = pd.Timestamp
				}
				if pd.Timestamp > maxFeedTs {
					maxFeedTs = pd.Timestamp
				}
			}
		}
		if maxFeedTs-minFeedTs > lpMaxCrossFeedSkewSec {
			panic(ErrRatioLegSkew)
		}
	}
	return netUPnL, effectiveReservedOI(totalGross, totalNet)
}

func RequestLPDeposit(cur realm, tranche string, amountAusdc, minSharesOut uint64) uint64 {
	runtime.AssertOriginCall()
	if paused {
		panic(ErrPaused)
	}
	if closeOnly || lp_vault.IsCloseOnly() {
		panic(ErrCloseOnly)
	}
	normTranche := types.NormalizeTranche(tranche)
	if normTranche == "" {
		panic(lp_vault.ErrInvalidTranche)
	}
	if amountAusdc == 0 {
		panic(lp_vault.ErrInvalidAmount)
	}

	sentUgnot := unsafe.OriginSend().AmountOf("ugnot")
	if sentUgnot < 0 || uint64(sentUgnot) < minExecFeeUgnot {
		panic(ErrInsufficientFee)
	}
	execFeeUgnot := uint64(sentUgnot)
	nextPendingFees, feeOk := addU64(pendingExecFeesUgnot, execFeeUgnot)
	if !feeOk {
		panic(ErrMathOverflow)
	}

	provider := cur.Previous().Address()
	lp_vault.LockPendingLPDeposit(cross(cur), provider, amountAusdc)

	pendingExecFeesUgnot = nextPendingFees
	nextLPRequestID++
	reqID := nextLPRequestID
	now := time.Now().Unix()
	height := runtime.ChainHeight()
	req := &types.LPRequest{
		RequestID:    reqID,
		Provider:     provider,
		Action:       types.LPActionDeposit,
		Tranche:      normTranche,
		Amount:       amountAusdc,
		MinOut:       minSharesOut,
		ExecFeeUgnot: execFeeUgnot,
		CommitHeight: height,
		CommitTime:   now,
		Status:       types.StatusPending,
	}
	lpRequests.Set(types.LPRequestKey(reqID), req)

	chain.Emit(
		"LPRequestCreated",
		"request_id", strconv.FormatUint(reqID, 10),
		"provider", provider.String(),
		"action", req.Action,
		"tranche", req.Tranche,
		"amount", strconv.FormatUint(req.Amount, 10),
		"min_out", strconv.FormatUint(req.MinOut, 10),
		"exec_fee_ugnot", strconv.FormatUint(req.ExecFeeUgnot, 10),
	)
	return reqID
}

func RequestLPWithdraw(cur realm, tranche string, shares, minOutAusdc uint64) uint64 {
	runtime.AssertOriginCall()
	if paused {
		panic(ErrPaused)
	}
	normTranche := types.NormalizeTranche(tranche)
	if normTranche == "" {
		panic(lp_vault.ErrInvalidTranche)
	}
	if shares == 0 {
		panic(lp_vault.ErrInvalidAmount)
	}

	sentUgnot := unsafe.OriginSend().AmountOf("ugnot")
	if sentUgnot < 0 || uint64(sentUgnot) < minExecFeeUgnot {
		panic(ErrInsufficientFee)
	}
	execFeeUgnot := uint64(sentUgnot)
	nextPendingFees, feeOk := addU64(pendingExecFeesUgnot, execFeeUgnot)
	if !feeOk {
		panic(ErrMathOverflow)
	}

	provider := cur.Previous().Address()
	totalRes, _ := totalReservedAcrossMarkets()
	lp_vault.LockPendingLPSharesChecked(cross(cur), provider, normTranche, shares, totalRes == 0)

	pendingExecFeesUgnot = nextPendingFees
	nextLPRequestID++
	reqID := nextLPRequestID
	now := time.Now().Unix()
	height := runtime.ChainHeight()
	req := &types.LPRequest{
		RequestID:    reqID,
		Provider:     provider,
		Action:       types.LPActionWithdraw,
		Tranche:      normTranche,
		Amount:       shares,
		MinOut:       minOutAusdc,
		ExecFeeUgnot: execFeeUgnot,
		CommitHeight: height,
		CommitTime:   now,
		Status:       types.StatusPending,
	}
	lpRequests.Set(types.LPRequestKey(reqID), req)

	chain.Emit(
		"LPRequestCreated",
		"request_id", strconv.FormatUint(reqID, 10),
		"provider", provider.String(),
		"action", req.Action,
		"tranche", req.Tranche,
		"amount", strconv.FormatUint(req.Amount, 10),
		"min_out", strconv.FormatUint(req.MinOut, 10),
		"exec_fee_ugnot", strconv.FormatUint(req.ExecFeeUgnot, 10),
	)
	return reqID
}

func ExecuteLPRequest(cur realm, requestID uint64, packedBatchObs string) bool {
	if paused || lp_vault.IsPaused() || oracle_adapter.IsPaused() {
		panic(ErrPaused)
	}
	v := lpRequests.Get(types.LPRequestKey(requestID))
	if v == nil {
		panic(ErrLPRequestNotFound)
	}
	req := v.(*types.LPRequest)
	now := time.Now().Unix()
	height := runtime.ChainHeight()
	keeper := cur.Previous().Address()

	if height < req.CommitHeight+lpMinDelayBlocks {
		panic(ErrTooEarly)
	}
	if now > req.CommitTime+lpMaxSettleWindowSec {
		panic(ErrOrderExpired)
	}

	// Verify fresh post-commit oracle ticks strictly OUTSIDE revive so bad oracle inputs revert without cancelling.
	netUPnL, totalReserved := computeAggregatePoolMetricsWindow(
		cur,
		packedBatchObs,
		req.CommitTime+1,
		req.CommitTime+lpMaxTickOffsetSec,
		now,
	)

	var outAmt uint64
	r := revive(func() {
		if req.Action == types.LPActionDeposit {
			if closeOnly || lp_vault.IsCloseOnly() {
				panic(ErrCloseOnly)
			}
			outAmt = lp_vault.MintFromPendingLPTranche(
				cross(cur),
				req.Provider,
				req.Tranche,
				req.Amount,
				req.MinOut,
				netUPnL,
			)
		} else {
			outAmt = lp_vault.BurnFromEscrowedLPTranche(
				cross(cur),
				req.Provider,
				req.Tranche,
				req.Amount,
				req.MinOut,
				netUPnL,
				totalReserved,
			)
		}
	})

	lpRequests.Remove(types.LPRequestKey(requestID))
	pendingExecFeesUgnot = subSat64(pendingExecFeesUgnot, req.ExecFeeUgnot)

	if r != nil {
		if req.Action == types.LPActionDeposit {
			lp_vault.ReleasePendingLPDeposit(cross(cur), req.Provider, req.Amount)
		} else {
			lp_vault.ReleasePendingLPShares(cross(cur), req.Provider, req.Tranche, req.Amount)
		}
		anyPaused := paused || lp_vault.IsPaused() || oracle_adapter.IsPaused()
		if anyPaused {
			sendUgnot(cur, req.Provider, req.ExecFeeUgnot)
		} else {
			sendUgnot(cur, keeper, req.ExecFeeUgnot)
		}
		reason := "lp_settlement_failed"
		if err, ok := r.(error); ok {
			reason = err.Error()
		} else if s, ok := r.(string); ok {
			reason = s
		}
		chain.Emit(
			"LPRequestCancelled",
			"request_id", strconv.FormatUint(requestID, 10),
			"provider", req.Provider.String(),
			"action", req.Action,
			"tranche", req.Tranche,
			"reason", reason,
		)
		return false
	}

	sendUgnot(cur, keeper, req.ExecFeeUgnot)
	chain.Emit(
		"LPRequestExecuted",
		"request_id", strconv.FormatUint(requestID, 10),
		"provider", req.Provider.String(),
		"action", req.Action,
		"tranche", req.Tranche,
		"amount", strconv.FormatUint(req.Amount, 10),
		"out_amount", strconv.FormatUint(outAmt, 10),
		"keeper", keeper.String(),
	)
	return true
}

func CancelExpiredLPRequest(cur realm, requestID uint64) {
	v := lpRequests.Get(types.LPRequestKey(requestID))
	if v == nil {
		panic(ErrLPRequestNotFound)
	}
	req := v.(*types.LPRequest)
	now := time.Now().Unix()
	caller := cur.Previous().Address()

	expired := now > req.CommitTime+lpMaxSettleWindowSec
	anyPaused := paused || lp_vault.IsPaused() || oracle_adapter.IsPaused()
	forceCloseOnly := req.Action == types.LPActionDeposit && (closeOnly || lp_vault.IsCloseOnly())
	if !expired && !anyPaused && !forceCloseOnly {
		panic(ErrFreeOptionCancel)
	}

	lpRequests.Remove(types.LPRequestKey(requestID))
	pendingExecFeesUgnot = subSat64(pendingExecFeesUgnot, req.ExecFeeUgnot)

	if req.Action == types.LPActionDeposit {
		lp_vault.ReleasePendingLPDeposit(cross(cur), req.Provider, req.Amount)
	} else {
		lp_vault.ReleasePendingLPShares(cross(cur), req.Provider, req.Tranche, req.Amount)
	}

	if expired && !anyPaused && caller != req.Provider {
		sendUgnot(cur, caller, req.ExecFeeUgnot)
	} else {
		sendUgnot(cur, req.Provider, req.ExecFeeUgnot)
	}

	reason := "expired"
	if anyPaused {
		reason = "paused"
	} else if forceCloseOnly {
		reason = "close_only"
	}
	chain.Emit(
		"LPRequestCancelled",
		"request_id", strconv.FormatUint(requestID, 10),
		"provider", req.Provider.String(),
		"action", req.Action,
		"tranche", req.Tranche,
		"reason", reason,
	)
}
