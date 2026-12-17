package engine

import (
	"chain"
	"chain/runtime"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"time"

	"gno.land/p/nym-astro000/astrooracle/types_v2"
	"gno.land/p/nym-astro000/astroperp_v2/fp"
	"gno.land/p/nym-astro000/astroperp_v2/math"
	"gno.land/p/nym-astro000/astroperp_v2/types"
	"gno.land/p/nt/avl/v0"
	ausdc "gno.land/r/nym-astro000/astrousd_beta/ausd"
	"gno.land/r/nym-astro000/astroperp_v3/lp_vault"
)

const (
	RFQDomainV1        = "ASTROPERP_RFQ_V1"
	MaxRFQFeeBps       = uint64(100) // max 1.00% RFQ fee per side
	MaxRFQOracleDevBps = uint64(500) // max 5.00% deviation band vs fresh oracle
)

var (
	rfqEnabled         bool
	rfqTakerFeeBps     = uint64(2)
	rfqMakerFeeBps     = uint64(1)
	rfqMaxOracleDevBps = uint64(100)
	rfqMakerPubKeys    avl.Tree // makerAddr.String() -> []byte (32-byte Ed25519 pubkey)
	rfqMakerMinNonce   avl.Tree // makerAddr.String() -> uint64
	rfqUsedNonces      avl.Tree // makerAddr.String()+"|"+nonce -> bool
)

func rfqNonceKey(maker address, nonce uint64) string {
	return maker.String() + "|" + strconv.FormatUint(nonce, 10)
}

func SetRFQConfig(cur realm, enabled bool, takerFeeBps, makerFeeBps, maxOracleDevBps uint64) {
	assertAdmin(cur)
	if takerFeeBps > MaxRFQFeeBps || makerFeeBps > MaxRFQFeeBps ||
		maxOracleDevBps == 0 || maxOracleDevBps > MaxRFQOracleDevBps {
		panic(ErrInvalidConfig)
	}
	rfqEnabled = enabled
	rfqTakerFeeBps = takerFeeBps
	rfqMakerFeeBps = makerFeeBps
	rfqMaxOracleDevBps = maxOracleDevBps
	chain.Emit(
		"RFQConfigUpdated",
		"enabled", strconv.FormatBool(enabled),
		"taker_fee_bps", strconv.FormatUint(takerFeeBps, 10),
		"maker_fee_bps", strconv.FormatUint(makerFeeBps, 10),
		"max_oracle_dev_bps", strconv.FormatUint(maxOracleDevBps, 10),
	)
}

func RegisterRFQMaker(cur realm, pubKeyHex string) {
	runtime.AssertOriginCall()
	maker := cur.Previous().Address()
	if !maker.IsValid() {
		panic(ErrInvalidAddress)
	}
	norm := types_v2.NormalizeHex(pubKeyHex)
	pubBytes, err := hex.DecodeString(norm)
	if err != nil || len(pubBytes) != 32 {
		panic(ErrInvalidRFQSignature)
	}
	rfqMakerPubKeys.Set(maker.String(), pubBytes)
	chain.Emit("RFQMakerRegistered", "maker", maker.String(), "pubkey", norm)
}

func RevokeRFQMaker(cur realm) {
	runtime.AssertOriginCall()
	maker := cur.Previous().Address()
	rfqMakerPubKeys.Remove(maker.String())
	chain.Emit("RFQMakerRevoked", "maker", maker.String())
}

func CancelRFQQuote(cur realm, nonce uint64) {
	runtime.AssertOriginCall()
	maker := cur.Previous().Address()
	if !maker.IsValid() {
		panic(ErrInvalidAddress)
	}
	rfqUsedNonces.Set(rfqNonceKey(maker, nonce), true)
	chain.Emit("RFQQuoteCancelled", "maker", maker.String(), "nonce", strconv.FormatUint(nonce, 10))
}

func BumpRFQMinNonce(cur realm, newMinNonce uint64) {
	runtime.AssertOriginCall()
	maker := cur.Previous().Address()
	if !maker.IsValid() {
		panic(ErrInvalidAddress)
	}
	curMin := RFQMakerMinNonce(maker)
	if newMinNonce <= curMin {
		panic(ErrInvalidOrder)
	}
	rfqMakerMinNonce.Set(maker.String(), newMinNonce)
	chain.Emit("RFQMinNonceBumped", "maker", maker.String(), "min_nonce", strconv.FormatUint(newMinNonce, 10))
}

func RFQEnabled() bool { return rfqEnabled }

func RFQMakerPubKeyHex(maker address) string {
	if !maker.IsValid() {
		return ""
	}
	v := rfqMakerPubKeys.Get(maker.String())
	if v == nil {
		return ""
	}
	return hex.EncodeToString(v.([]byte))
}

func RFQMakerMinNonce(maker address) uint64 {
	if !maker.IsValid() {
		return 0
	}
	v := rfqMakerMinNonce.Get(maker.String())
	if v == nil {
		return 0
	}
	return v.(uint64)
}

func IsRFQNonceUsed(maker address, nonce uint64) bool {
	if !maker.IsValid() {
		return false
	}
	return rfqUsedNonces.Has(rfqNonceKey(maker, nonce))
}

func RFQQuoteDigest(
	chainID string,
	enginePkgPath string,
	marketID string,
	maker address,
	makerIsBuy bool,
	makerReduceOnly bool,
	makerCollateralBps uint64,
	quotePrice uint64,
	maxSizeUSD uint64,
	minSizeUSD uint64,
	nonce uint64,
	expiry int64,
	boundTaker address,
) []byte {
	sideStr := "SELL"
	if makerIsBuy {
		sideStr = "BUY"
	}
	msg := RFQDomainV1 + "|" +
		chainID + "|" +
		enginePkgPath + "|" +
		marketID + "|" +
		maker.String() + "|" +
		sideStr + "|" +
		strconv.FormatBool(makerReduceOnly) + "|" +
		strconv.FormatUint(makerCollateralBps, 10) + "|" +
		strconv.FormatUint(quotePrice, 10) + "|" +
		strconv.FormatUint(maxSizeUSD, 10) + "|" +
		strconv.FormatUint(minSizeUSD, 10) + "|" +
		strconv.FormatUint(nonce, 10) + "|" +
		strconv.FormatInt(expiry, 10) + "|" +
		boundTaker.String()
	sum := sha256.Sum256([]byte(msg))
	out := make([]byte, len(sum))
	copy(out, sum[:])
	return out
}

func RFQQuoteDigestHex(
	chainID string,
	enginePkgPath string,
	marketID string,
	maker address,
	makerIsBuy bool,
	makerReduceOnly bool,
	makerCollateralBps uint64,
	quotePrice uint64,
	maxSizeUSD uint64,
	minSizeUSD uint64,
	nonce uint64,
	expiry int64,
	boundTaker address,
) string {
	return hex.EncodeToString(RFQQuoteDigest(
		chainID,
		enginePkgPath,
		marketID,
		maker,
		makerIsBuy,
		makerReduceOnly,
		makerCollateralBps,
		quotePrice,
		maxSizeUSD,
		minSizeUSD,
		nonce,
		expiry,
		boundTaker,
	))
}

type preparedRFQOpen struct {
	trader           address
	isLong           bool
	side             string
	fillSizeUSD      uint64
	collDelta        uint64
	feeUSD           uint64
	feeTokens        uint64
	fundingFeeTokens uint64
	fundingOwedUSD   uint64
	fundingCreditUSD uint64
	deltaBase        uint64
	candidatePos     types.Position
}

type preparedRFQClose struct {
	posKey            string
	pos               *types.Position
	isLong            bool
	cs                closeSlice
	fundOwed          types_v2.I128
	borrowOwed        uint64
	pnlExclFee        types_v2.I128
	netPnL            types_v2.I128
	closeFeeUSD       uint64
	totalCloseFeeUSD  uint64
	sliceOpenFeesPaid uint64
	sliceMakerRebates uint64
}

func prepRFQOpenLeg(
	rec *marketRecord,
	trader address,
	isLong bool,
	collDelta uint64,
	fillSizeUSD uint64,
	quotePrice uint64,
	oraclePrice uint64,
	feeBps uint64,
	now int64,
	height int64,
) preparedRFQOpen {
	if collDelta == 0 || collDelta > uint64(1<<62) {
		panic(ErrInvalidOrder)
	}
	if ausdc.BalanceOf(trader) < int64(collDelta) || ausdc.Allowance(trader, vaultAddr) < int64(collDelta) {
		panic(ErrLeverageExceeded)
	}

	side := types.SideShort
	if isLong {
		side = types.SideLong
	}
	posKey := types.PositionKey(trader, rec.cfg.MarketID, side)
	var existingPos *types.Position
	var fundingOwedUSD, borrowOwedUSD, fundingCreditUSD uint64
	if pRaw := positions.Get(posKey); pRaw != nil {
		existingPos = pRaw.(*types.Position)
		if existingPos.CollateralDenom != types.CollateralAUSDC || types.EffectiveFeeMode(existingPos.FeeMode) != types.FeeModeFlat {
			panic(ErrInvalidOrder)
		}
		fundOwed, borrowOwed, aOk := computePositionAccrual(rec, existingPos)
		if !aOk {
			panic(ErrMathOverflow)
		}
		borrowOwedUSD = borrowOwed
		if fundOwed.IsPos() {
			if fundOwed.Mag.Hi != 0 {
				panic(ErrMathOverflow)
			}
			fundingOwedUSD = fundOwed.Mag.Lo
		} else if fundOwed.IsNeg() {
			if fundOwed.Mag.Hi != 0 {
				panic(ErrMathOverflow)
			}
			fundingCreditUSD = fundOwed.Mag.Lo
		}
	}

	deltaBase, ok := sizeToBase(isLong, fillSizeUSD, quotePrice)
	if !ok || deltaBase == 0 {
		panic(ErrMathOverflow)
	}
	openFeeUSD, ok := fp.MulDiv64Ceil(fillSizeUSD, feeBps, fp.BpsScale)
	if !ok {
		panic(ErrMathOverflow)
	}
	feePlusBorrow, ok := addU64(openFeeUSD, borrowOwedUSD)
	if !ok {
		panic(ErrMathOverflow)
	}
	totalFeeUSD, ok := addU64(feePlusBorrow, fundingOwedUSD)
	if !ok {
		panic(ErrMathOverflow)
	}
	feeTokens, ok := fp.Usd8ToTokens6Ceil(totalFeeUSD)
	if !ok {
		panic(ErrMathOverflow)
	}
	fundingFeeTokens := uint64(0)
	if fundingOwedUSD > 0 {
		fundingFeeTokens, ok = fp.Usd8ToTokens6Ceil(fundingOwedUSD)
		if !ok || fundingFeeTokens > feeTokens {
			fundingFeeTokens = feeTokens
		}
	}

	var prevColl uint64
	if existingPos != nil {
		prevColl = existingPos.CollateralAmt
	}
	grossColl, gcOk := addU64(prevColl, collDelta)
	if !gcOk || grossColl <= feeTokens {
		panic(ErrLeverageExceeded)
	}
	newColl := grossColl - feeTokens

	var newSizeUSD, newSizeBase uint64
	if existingPos != nil {
		var szOk, bOk bool
		newSizeUSD, szOk = addU64(existingPos.SizeUSD, fillSizeUSD)
		newSizeBase, bOk = addU64(existingPos.SizeBase, deltaBase)
		if !szOk || !bOk {
			panic(ErrMathOverflow)
		}
	} else {
		newSizeUSD = fillSizeUSD
		newSizeBase = deltaBase
	}
	newEntryPrice, ok := fp.MulDiv64Floor(newSizeUSD, fp.PriceScale, newSizeBase)
	if !ok || newEntryPrice == 0 {
		panic(ErrMathOverflow)
	}
	newEntryOraclePrice := oraclePrice
	if existingPos != nil {
		prevOracle := existingPos.EntryOraclePrice
		if prevOracle == 0 {
			prevOracle = existingPos.EntryPrice
		}
		t1 := types_v2.Mul64(existingPos.SizeUSD, prevOracle)
		t2 := types_v2.Mul64(fillSizeUSD, oraclePrice)
		sum, ovSum := t1.Add(t2)
		if !ovSum {
			var avg types_v2.U128
			var avgOk bool
			if isLong {
				avg, avgOk = fp.MulDivU128x64Floor(sum, 1, newSizeUSD)
			} else {
				avg, avgOk = fp.MulDivU128x64Ceil(sum, 1, newSizeUSD)
			}
			if avgOk && avg.Hi == 0 && avg.Lo > 0 {
				newEntryOraclePrice = avg.Lo
			}
		} else if (isLong && prevOracle < newEntryOraclePrice) || (!isLong && prevOracle > newEntryOraclePrice) {
			newEntryOraclePrice = prevOracle
		}
	}

	collUSD, ok := fp.Tokens6ToUsd8(newColl)
	if !ok {
		panic(ErrMathOverflow)
	}
	initMargin, ok := fp.MulDiv64Ceil(newSizeUSD, fp.BpsScale, rec.cfg.MaxLeverageBps)
	if !ok {
		panic(ErrMathOverflow)
	}
	if collUSD < initMargin {
		panic(ErrLeverageExceeded)
	}

	var prevOpenFees, prevMakerRebates uint64
	if existingPos != nil {
		prevOpenFees = existingPos.OpenFeesPaidUSD
		prevMakerRebates = existingPos.MakerRebatesUSD
	}
	entryFundingCum := rec.state.CumFundingShort
	entryBorrowCum := rec.state.CumBorrowShort
	if isLong {
		entryFundingCum = rec.state.CumFundingLong
		entryBorrowCum = rec.state.CumBorrowLong
	}

	candidatePos := types.Position{
		Trader:             trader,
		MarketID:           rec.cfg.MarketID,
		Side:               side,
		CollateralDenom:    types.CollateralAUSDC,
		CollateralAmt:      newColl,
		SizeUSD:            newSizeUSD,
		SizeBase:           newSizeBase,
		EntryPrice:         newEntryPrice,
		EntryOraclePrice:   newEntryOraclePrice,
		EntryFundingCum:    entryFundingCum,
		EntryBorrowCum:     entryBorrowCum,
		FeeMode:            types.FeeModeFlat,
		OpenedAtTime:       now,
		SkewRebateEligible: false,
		OpenFeesPaidUSD:    satAdd64(prevOpenFees, openFeeUSD),
		MakerRebatesUSD:    prevMakerRebates,
		LastUpdatedTime:    now,
		LastUpdatedBlock:   height,
	}
	eval, ok := math.EvaluatePosition(candidatePos, rec.state, rec.cfg, oraclePrice, 0, lp_vault.UgnotFactorBps())
	if !ok || eval.Liquidatable || eval.SoftLiquidatable {
		panic(ErrLeverageExceeded)
	}

	return preparedRFQOpen{
		trader:           trader,
		isLong:           isLong,
		side:             side,
		fillSizeUSD:      fillSizeUSD,
		collDelta:        collDelta,
		feeUSD:           openFeeUSD,
		feeTokens:        feeTokens,
		fundingFeeTokens: fundingFeeTokens,
		fundingOwedUSD:   fundingOwedUSD,
		fundingCreditUSD: fundingCreditUSD,
		deltaBase:        deltaBase,
		candidatePos:     candidatePos,
	}
}

func prepRFQCloseLeg(
	rec *marketRecord,
	trader address,
	isLong bool,
	fillSizeUSD uint64,
	quotePrice uint64,
	oraclePrice uint64,
	feeBps uint64,
) preparedRFQClose {
	side := types.SideShort
	if isLong {
		side = types.SideLong
	}
	posKey := types.PositionKey(trader, rec.cfg.MarketID, side)
	pRaw := positions.Get(posKey)
	if pRaw == nil {
		panic(ErrPositionNotFound)
	}
	pos := pRaw.(*types.Position)
	if pos.CollateralDenom != types.CollateralAUSDC || types.EffectiveFeeMode(pos.FeeMode) != types.FeeModeFlat {
		panic(ErrInvalidOrder)
	}
	if fillSizeUSD > pos.SizeUSD {
		panic(ErrInvalidOrder)
	}
	eval, evalOk := math.EvaluatePosition(*pos, rec.state, rec.cfg, oraclePrice, 0, lp_vault.UgnotFactorBps())
	if !evalOk || eval.Liquidatable {
		panic(ErrLeverageExceeded)
	}
	cs := computeCloseSlice(pos, fillSizeUSD, rec.state, rec.cfg, oraclePrice, 0, lp_vault.UgnotFactorBps())
	if cs.closeUSD != fillSizeUSD {
		panic(ErrInvalidOrder)
	}

	grossPnL, ok := math.PositionPnLUSD(pos.Side, cs.closeUSD, cs.closeBase, quotePrice)
	if !ok {
		panic(ErrMathOverflow)
	}
	fundOwed, borrowOwed, aOk := computeSliceAccrual(rec, pos, cs.closeUSD, cs.closeBase)
	if !aOk {
		panic(ErrMathOverflow)
	}
	closeNotional, ok := fp.MulDiv64Ceil(cs.closeBase, quotePrice, fp.PriceScale)
	if !ok {
		panic(ErrMathOverflow)
	}
	pnlExclFee, ok := grossPnL.Sub(fundOwed)
	if !ok {
		panic(ErrMathOverflow)
	}
	preFeePnL, ok := pnlExclFee.Sub(types_v2.I128FromUint64(borrowOwed))
	if !ok {
		panic(ErrMathOverflow)
	}
	closeFeeUSD, ok := fp.MulDiv64Ceil(closeNotional, feeBps, fp.BpsScale)
	if !ok {
		panic(ErrMathOverflow)
	}
	totalCloseFeeUSD, ok := addU64(borrowOwed, closeFeeUSD)
	if !ok {
		panic(ErrMathOverflow)
	}
	netPnL, ok := preFeePnL.Sub(types_v2.I128FromUint64(closeFeeUSD))
	if !ok {
		panic(ErrMathOverflow)
	}
	if netPnL.IsNeg() {
		if netPnL.Mag.Hi != 0 {
			panic(ErrLeverageExceeded)
		}
		lossAusdc, lOk := fp.Usd8ToTokens6Ceil(netPnL.Mag.Lo)
		if !lOk || lossAusdc > cs.marginToRelease {
			panic(ErrLeverageExceeded)
		}
	}

	sliceOpenFeesPaid := pos.OpenFeesPaidUSD
	sliceMakerRebates := pos.MakerRebatesUSD
	if !cs.isFullClose && pos.SizeUSD > 0 {
		if f, fOk := fp.MulDiv64Floor(pos.OpenFeesPaidUSD, cs.closeUSD, pos.SizeUSD); fOk {
			sliceOpenFeesPaid = minU64(f, pos.OpenFeesPaidUSD)
		} else {
			sliceOpenFeesPaid = 0
		}
		if r, rOk := fp.MulDiv64Ceil(pos.MakerRebatesUSD, cs.closeUSD, pos.SizeUSD); rOk {
			sliceMakerRebates = minU64(r, pos.MakerRebatesUSD)
		} else {
			sliceMakerRebates = 0
		}
	}

	return preparedRFQClose{
		posKey:            posKey,
		pos:               pos,
		isLong:            isLong,
		cs:                cs,
		fundOwed:          fundOwed,
		borrowOwed:        borrowOwed,
		pnlExclFee:        pnlExclFee,
		netPnL:            netPnL,
		closeFeeUSD:       closeFeeUSD,
		totalCloseFeeUSD:  totalCloseFeeUSD,
		sliceOpenFeesPaid: sliceOpenFeesPaid,
		sliceMakerRebates: sliceMakerRebates,
	}
}

func commitRFQCloseLeg(cur realm, rec *marketRecord, cl preparedRFQClose, quotePrice uint64, now, height int64) {
	pos := cl.pos
	if !cl.cs.isFullClose {
		pos.CollateralAmt = cl.cs.remColl
		pos.SizeUSD = cl.cs.remSize
		pos.SizeBase = cl.cs.remBase
		pos.OpenFeesPaidUSD -= cl.sliceOpenFeesPaid
		pos.MakerRebatesUSD -= cl.sliceMakerRebates
		pos.LastUpdatedTime = now
		pos.LastUpdatedBlock = height
	}

	badDebt, _ := lp_vault.SettlePnLAusdcWithFee(
		cross(cur),
		pos.Trader,
		cl.cs.marginToRelease,
		cl.pnlExclFee,
		cl.totalCloseFeeUSD,
		false,
		0,
		"",
	)
	if badDebt > 0 {
		panic(ErrLeverageExceeded)
	}
	divertCollectedFunding(cur, rec.cfg, rec.state.LongSizeUSD, rec.state.ShortSizeUSD, types.CollateralAUSDC, badDebt, cl.fundOwed)
	subMarketOI(rec, cl.isLong, types.CollateralAUSDC, cl.cs.closeUSD, cl.cs.closeBase)

	if cl.cs.isFullClose {
		positions.Remove(cl.posKey)
		chain.Emit("PositionClosed", "trader", pos.Trader.String(), "market_id", rec.cfg.MarketID, "side", pos.Side, "realized_pnl", cl.netPnL.String())
	} else {
		chain.Emit("PositionUpdated", "trader", pos.Trader.String(), "market_id", rec.cfg.MarketID, "side", pos.Side, "size_usd", strconv.FormatUint(pos.SizeUSD, 10))
	}

	pushTrade(types.TradeRecord{
		OrderID:     0,
		Trader:      pos.Trader,
		MarketID:    rec.cfg.MarketID,
		Side:        pos.Side,
		OrderType:   "RFQ",
		ReduceOnly:  true,
		SizeUSD:     cl.cs.closeUSD,
		ExecPrice:   quotePrice,
		FeeUSD:      cl.closeFeeUSD,
		FeeMode:     types.FeeModeFlat,
		RealizedPnL: cl.netPnL,
		Timestamp:   now,
		BlockHeight: height,
	})
}

func commitRFQOpenLeg(cur realm, rec *marketRecord, op preparedRFQOpen, quotePrice uint64, now, height int64) {
	lp_vault.AddMarginAusdc(cross(cur), op.trader, op.collDelta)
	if op.feeTokens > 0 {
		splitTokens := op.feeTokens - op.fundingFeeTokens
		if splitTokens > 0 {
			lp_vault.ChargeFeeAusdc(cross(cur), true, splitTokens)
		}
		if op.fundingFeeTokens > 0 {
			lp_vault.ChargeFundingAusdc(cross(cur), op.fundingFeeTokens)
			divertCollectedFunding(cur, rec.cfg, rec.state.LongSizeUSD, rec.state.ShortSizeUSD, types.CollateralAUSDC, 0, types_v2.I128FromUint64(op.fundingOwedUSD))
		}
	}
	if op.fundingCreditUSD > 0 {
		lp_vault.SettlePnLAusdc(cross(cur), op.trader, 0, types_v2.I128FromUint64(op.fundingCreditUSD), false, 0, "")
	}
	posKey := types.PositionKey(op.trader, rec.cfg.MarketID, op.side)
	positions.Set(posKey, &op.candidatePos)
	addMarketOI(rec, op.isLong, types.CollateralAUSDC, op.fillSizeUSD, op.deltaBase)
	chain.Emit("PositionUpdated", "trader", op.trader.String(), "market_id", rec.cfg.MarketID, "side", op.side, "size_usd", strconv.FormatUint(op.candidatePos.SizeUSD, 10))

	pushTrade(types.TradeRecord{
		OrderID:     0,
		Trader:      op.trader,
		MarketID:    rec.cfg.MarketID,
		Side:        op.side,
		OrderType:   "RFQ",
		ReduceOnly:  false,
		SizeUSD:     op.fillSizeUSD,
		ExecPrice:   quotePrice,
		FeeUSD:      op.feeUSD,
		FeeMode:     types.FeeModeFlat,
		RealizedPnL: types_v2.I128Zero(),
		Timestamp:   now,
		BlockHeight: height,
	})
}

func FillRFQQuote(
	cur realm,
	marketID string,
	maker address,
	makerIsBuy bool,
	makerReduceOnly bool,
	makerCollateralBps uint64,
	quotePrice uint64,
	maxSizeUSD uint64,
	minSizeUSD uint64,
	nonce uint64,
	expiry int64,
	boundTaker address,
	sigHex string,
	fillSizeUSD uint64,
	takerReduceOnly bool,
	takerCollateralDelta uint64,
	packedFeedObs string,
) {
	if paused {
		panic(ErrPaused)
	}
	if !rfqEnabled {
		panic(ErrRFQDisabled)
	}
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	if rec.cfg.Paused {
		panic(ErrPaused)
	}
	if (closeOnly || rec.cfg.ReduceOnly || lp_vault.IsCloseOnly()) && (!makerReduceOnly || !takerReduceOnly) {
		panic(ErrCloseOnly)
	}

	taker := cur.Previous().Address()
	if !maker.IsValid() || !taker.IsValid() {
		panic(ErrInvalidAddress)
	}
	if maker == taker {
		panic(ErrSelfTrade)
	}
	if boundTaker != "" {
		if !boundTaker.IsValid() || boundTaker != taker {
			panic(ErrUnauthorized)
		}
	}

	if quotePrice == 0 || maxSizeUSD == 0 || minSizeUSD > maxSizeUSD ||
		fillSizeUSD == 0 || fillSizeUSD < rec.cfg.MinOrderSizeUSD ||
		fillSizeUSD < minSizeUSD || fillSizeUSD > maxSizeUSD || fillSizeUSD > ^uint64(0)/2 {
		panic(ErrInvalidOrder)
	}
	if makerReduceOnly {
		if makerCollateralBps != 0 {
			panic(ErrInvalidOrder)
		}
	} else if makerCollateralBps == 0 || makerCollateralBps > fp.BpsScale {
		panic(ErrInvalidOrder)
	}
	if takerReduceOnly {
		if takerCollateralDelta != 0 {
			panic(ErrInvalidOrder)
		}
	} else if takerCollateralDelta == 0 {
		panic(ErrInvalidOrder)
	}

	now := time.Now().Unix()
	height := runtime.ChainHeight()
	if now > expiry {
		panic(ErrOrderExpired)
	}

	pubRaw := rfqMakerPubKeys.Get(maker.String())
	if pubRaw == nil {
		panic(ErrRFQMakerNotRegistered)
	}
	if nonce < RFQMakerMinNonce(maker) {
		panic(ErrQuoteCancelled)
	}
	nKey := rfqNonceKey(maker, nonce)
	if rfqUsedNonces.Has(nKey) {
		panic(ErrQuoteUsed)
	}

	sigBytes, err := hex.DecodeString(types_v2.NormalizeHex(sigHex))
	if err != nil || len(sigBytes) != 64 {
		panic(ErrInvalidRFQSignature)
	}
	digest := RFQQuoteDigest(
		runtime.ChainID(),
		selfPkgPath,
		marketID,
		maker,
		makerIsBuy,
		makerReduceOnly,
		makerCollateralBps,
		quotePrice,
		maxSizeUSD,
		minSizeUSD,
		nonce,
		expiry,
		boundTaker,
	)
	if !ed25519.Verify(pubRaw.([]byte), digest, sigBytes) {
		panic(ErrInvalidRFQSignature)
	}

	feedPD, _, _ := resolveMarketPrice(cur, rec.cfg, packedFeedObs, 0, 0, true)
	var priceDiff uint64
	if quotePrice >= feedPD.Price {
		priceDiff = quotePrice - feedPD.Price
	} else {
		priceDiff = feedPD.Price - quotePrice
	}
	if types_v2.Mul64(priceDiff, fp.BpsScale).Cmp(types_v2.Mul64(feedPD.Price, rfqMaxOracleDevBps)) > 0 {
		panic(ErrRFQPriceDeviation)
	}

	accrueMarket(rec, now)

	makerPosIsLong := makerIsBuy != makerReduceOnly
	takerIsBuy := !makerIsBuy
	takerPosIsLong := takerIsBuy != takerReduceOnly

	var makerClose, takerClose preparedRFQClose
	var makerOpen, takerOpen preparedRFQOpen

	if makerReduceOnly {
		makerClose = prepRFQCloseLeg(rec, maker, makerPosIsLong, fillSizeUSD, quotePrice, feedPD.Price, rfqMakerFeeBps)
	} else {
		makerCollUSD, ok1 := fp.MulDiv64Ceil(fillSizeUSD, makerCollateralBps, fp.BpsScale)
		if !ok1 {
			panic(ErrMathOverflow)
		}
		makerCollTokens, ok2 := fp.Usd8ToTokens6Ceil(makerCollUSD)
		if !ok2 || makerCollTokens == 0 {
			panic(ErrInvalidOrder)
		}
		makerOpen = prepRFQOpenLeg(rec, maker, makerPosIsLong, makerCollTokens, fillSizeUSD, quotePrice, feedPD.Price, rfqMakerFeeBps, now, height)
	}

	if takerReduceOnly {
		takerClose = prepRFQCloseLeg(rec, taker, takerPosIsLong, fillSizeUSD, quotePrice, feedPD.Price, rfqTakerFeeBps)
	} else {
		takerOpen = prepRFQOpenLeg(rec, taker, takerPosIsLong, takerCollateralDelta, fillSizeUSD, quotePrice, feedPD.Price, rfqTakerFeeBps, now, height)
	}

	if !makerReduceOnly || !takerReduceOnly {
		curGrossOI, curNetOI, curResOk := totalOIExposureAcrossMarkets()
		if !curResOk {
			panic(ErrMathOverflow)
		}
		curMktSkew := marketNetSkew(rec.state.LongSizeUSD, rec.state.ShortSizeUSD)
		projLong := rec.state.LongSizeUSD
		projShort := rec.state.ShortSizeUSD
		projLongBase := rec.state.LongSizeBase
		projShortBase := rec.state.ShortSizeBase
		projGrossOI := curGrossOI
		var releaseUSD uint64

		applyProjClose := func(cl preparedRFQClose) {
			if cl.isLong {
				projLong = subSat64(projLong, cl.cs.closeUSD)
				projLongBase = subSat64(projLongBase, cl.cs.closeBase)
			} else {
				projShort = subSat64(projShort, cl.cs.closeUSD)
				projShortBase = subSat64(projShortBase, cl.cs.closeBase)
			}
			projGrossOI = subSat64(projGrossOI, cl.cs.closeUSD)
			if !cl.netPnL.IsNeg() && cl.pnlExclFee.IsPos() {
				if cl.pnlExclFee.Mag.Hi != 0 {
					releaseUSD = ^uint64(0)
				} else {
					releaseUSD = satAdd64(releaseUSD, cl.pnlExclFee.Mag.Lo)
				}
			}
		}
		applyProjOpen := func(op preparedRFQOpen) {
			var oiOk, bOk bool
			if op.isLong {
				projLong, oiOk = addU64(projLong, op.fillSizeUSD)
				projLongBase, bOk = addU64(projLongBase, op.deltaBase)
				if !oiOk || !bOk || (rec.cfg.MaxLongOIUSD > 0 && projLong > rec.cfg.MaxLongOIUSD) {
					panic(ErrOICapExceeded)
				}
			} else {
				projShort, oiOk = addU64(projShort, op.fillSizeUSD)
				projShortBase, bOk = addU64(projShortBase, op.deltaBase)
				if !oiOk || !bOk || (rec.cfg.MaxShortOIUSD > 0 && projShort > rec.cfg.MaxShortOIUSD) {
					panic(ErrOICapExceeded)
				}
			}
			projGrossOI, oiOk = addU64(projGrossOI, op.fillSizeUSD)
			if !oiOk {
				panic(ErrOICapExceeded)
			}
			releaseUSD = satAdd64(releaseUSD, op.fundingCreditUSD)
		}

		if makerReduceOnly {
			applyProjClose(makerClose)
		}
		if takerReduceOnly {
			applyProjClose(takerClose)
		}
		if !makerReduceOnly {
			applyProjOpen(makerOpen)
		}
		if !takerReduceOnly {
			applyProjOpen(takerOpen)
		}

		projMktSkew := marketNetSkew(projLong, projShort)
		nextNetOI, netOk := addU64(subSat64(curNetOI, curMktSkew), projMktSkew)
		projEqUSD := subSat64(conservativeOpenPoolEquityUSD(rec, feedPD.Price), releaseUSD)
		if !netOk || utilizationExceeded(projEqUSD, lp_vault.MaxUtilizationBps(), projGrossOI, nextNetOI) {
			panic(ErrUtilCapExceeded)
		}
	}

	// All checks passed: mark nonce used and commit closes before opens.
	rfqUsedNonces.Set(nKey, true)

	if makerReduceOnly {
		commitRFQCloseLeg(cur, rec, makerClose, quotePrice, now, height)
	}
	if takerReduceOnly {
		commitRFQCloseLeg(cur, rec, takerClose, quotePrice, now, height)
	}
	if !makerReduceOnly {
		commitRFQOpenLeg(cur, rec, makerOpen, quotePrice, now, height)
	}
	if !takerReduceOnly {
		commitRFQOpenLeg(cur, rec, takerOpen, quotePrice, now, height)
	}

	rec.state.TotalRfqVolumeUSD = satAdd64(rec.state.TotalRfqVolumeUSD, fillSizeUSD)
	rec.state.TotalRfqCount = satAdd64(rec.state.TotalRfqCount, 1)

	chain.Emit(
		"RFQFilled",
		"market_id", marketID,
		"maker", maker.String(),
		"taker", taker.String(),
		"maker_is_buy", strconv.FormatBool(makerIsBuy),
		"maker_reduce_only", strconv.FormatBool(makerReduceOnly),
		"taker_reduce_only", strconv.FormatBool(takerReduceOnly),
		"quote_price", strconv.FormatUint(quotePrice, 10),
		"fill_size_usd", strconv.FormatUint(fillSizeUSD, 10),
		"nonce", strconv.FormatUint(nonce, 10),
	)
}
