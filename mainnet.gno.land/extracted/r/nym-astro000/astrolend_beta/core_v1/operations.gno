package core_v1

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nym-astro000/astrolend_beta/fp"
	"gno.land/p/nym-astro000/astrolend_beta/interfaces"
	"gno.land/p/nym-astro000/astrolend_beta/math"
	"gno.land/p/nym-astro000/astrolend_beta/types"
	"gno.land/r/nt/grc20reg/v0"
)

func validateMarketParams(p types.MarketParams) {
	if !irms.Has(p.IRMID) || !oracles.Has(p.OracleID) {
		panic(types.ErrUnlistedModule)
	}
	if v := enabledLLTVs.Get(strconv.FormatUint(p.LLTVBps, 10)); v == nil || !v.(bool) {
		panic(types.ErrUnlistedModule)
	}
	validateAssetSpec(p.LoanKind, p.LoanTokenKey, p.LoanDecimals)
	validateAssetSpec(p.CollKind, p.CollTokenKey, p.CollDecimals)
	if (p.LoanKind == types.AssetNativeUgnot && p.CollKind == types.AssetNativeUgnot) ||
		(p.LoanKind == p.CollKind && p.LoanTokenKey == p.CollTokenKey) {
		// Prevent reflexive same-asset loop
		panic(types.ErrInvalidConfig)
	}
}

func validateAssetSpec(kind types.AssetKind, key string, dec uint8) {
	switch kind {
	case types.AssetNativeUgnot:
		if dec != 6 || key != "" {
			panic(types.ErrInvalidConfig)
		}
	case types.AssetGRC20:
		tok := grc20reg.Get(key)
		if tok == nil || uint8(tok.GetDecimals()) != dec {
			panic(types.ErrInvalidConfig)
		}
	case types.AssetCustomAdapter:
		adp := mustGetAssetAdapter(key)
		if adp.Decimals() != dec {
			panic(types.ErrInvalidConfig)
		}
	default:
		panic(types.ErrInvalidConfig)
	}
}

// CreateMarket creates a new isolated lending market using whitelisted modules and LLTV.
func CreateMarket(
	cur realm,
	p types.MarketParams,
	supplyCapAssets uint64,
	borrowCapAssets uint64,
	feeBps uint64,
) string {
	assertAdmin(cur)
	if feeBps > types.MaxFeeBps {
		panic(types.ErrInvalidConfig)
	}
	validateMarketParams(p)

	id := types.ComputeMarketID(p)
	p.ID = id
	idStr := string(id)
	if markets.Has(idStr) {
		panic(types.ErrMarketExists)
	}

	now := time.Now().Unix()
	rec := &marketRecord{
		Params: p,
		State: types.MarketState{
			SupplyCapAssets: supplyCapAssets,
			BorrowCapAssets: borrowCapAssets,
			FeeBps:          feeBps,
			LastUpdate:      now,
			CreatedAt:       now,
		},
	}
	markets.Set(idStr, rec)
	marketIDs = append(marketIDs, idStr)

	chain.Emit(
		"MarketCreated",
		"market_id", idStr,
		"loan", p.LoanAssetID,
		"coll", p.CollAssetID,
		"lltv_bps", strconv.FormatUint(p.LLTVBps, 10),
	)
	return idStr
}

// CreateMarketParams is a flat scalar wrapper over CreateMarket for gnokey maketx call CLI automation.
func CreateMarketParams(
	cur realm,
	loanKind uint8, loanAssetID, loanTokenKey string, loanDecimals uint8,
	collKind uint8, collAssetID, collTokenKey string, collDecimals uint8,
	oracleID, collFeedID, loanFeedID, collPoRReserveID, loanPoRReserveID, irmID string,
	lltvBps, supplyCapAssets, borrowCapAssets, feeBps uint64,
) string {
	p := types.MarketParams{
		LoanKind:         types.AssetKind(loanKind),
		LoanAssetID:      loanAssetID,
		LoanTokenKey:     loanTokenKey,
		LoanDecimals:     loanDecimals,
		CollKind:         types.AssetKind(collKind),
		CollAssetID:      collAssetID,
		CollTokenKey:     collTokenKey,
		CollDecimals:     collDecimals,
		OracleID:         oracleID,
		CollFeedID:       collFeedID,
		LoanFeedID:       loanFeedID,
		CollPoRReserveID: collPoRReserveID,
		LoanPoRReserveID: loanPoRReserveID,
		IRMID:            irmID,
		LLTVBps:          lltvBps,
	}
	return CreateMarket(cur, p, supplyCapAssets, borrowCapAssets, feeBps)
}

func SetMarketCaps(cur realm, marketID string, supplyCap, borrowCap uint64) {
	assertAdminOrGuardian(cur)
	rejectUnexpectedSend(cur)
	rec := mustGetMarket(marketID)
	caller := cur.Previous().Address()
	// Guardian may ONLY tighten caps downwards (0 strictly means zero allowed; MaxUint64 = unlimited).
	if caller != admin {
		if supplyCap > rec.State.SupplyCapAssets || borrowCap > rec.State.BorrowCapAssets {
			panic(types.ErrUnauthorized)
		}
	}
	rec.State.SupplyCapAssets = supplyCap
	rec.State.BorrowCapAssets = borrowCap
	chain.Emit("MarketCapsSet", "market_id", marketID, "supply_cap", strconv.FormatUint(supplyCap, 10), "borrow_cap", strconv.FormatUint(borrowCap, 10))
}

func SetMarketFee(cur realm, marketID string, feeBps uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if feeBps > types.MaxFeeBps {
		panic(types.ErrInvalidConfig)
	}
	rec := mustGetMarket(marketID)
	accrueInterestInternal(cur, rec, time.Now().Unix())
	rec.State.FeeBps = feeBps
	chain.Emit("MarketFeeSet", "market_id", marketID, "fee_bps", strconv.FormatUint(feeBps, 10))
}

func SetMarketPause(cur realm, marketID string, supplyPaused, borrowPaused bool) {
	assertAdminOrGuardian(cur)
	rejectUnexpectedSend(cur)
	rec := mustGetMarket(marketID)
	caller := cur.Previous().Address()
	// Guardian is strictly pause-only; only Admin may unpause supply or borrow.
	if caller != admin && ((!supplyPaused && rec.State.SupplyPaused) || (!borrowPaused && rec.State.BorrowPaused)) {
		panic(types.ErrUnauthorized)
	}
	rec.State.SupplyPaused = supplyPaused
	rec.State.BorrowPaused = borrowPaused
	chain.Emit("MarketPauseSet", "market_id", marketID, "supply_paused", strconv.FormatBool(supplyPaused), "borrow_paused", strconv.FormatBool(borrowPaused))
}

func SetMarketLiquidationPause(cur realm, marketID string, liqPaused bool) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	rec := mustGetMarket(marketID)
	rec.State.LiquidationPaused = liqPaused
	chain.Emit("MarketLiquidationPauseSet", "market_id", marketID, "liquidation_paused", strconv.FormatBool(liqPaused))
}

func SetAuthorization(cur realm, operator address, authorized bool) {
	rejectUnexpectedSend(cur)
	if !operator.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	owner := cur.Previous().Address()
	k := owner.String() + ":" + operator.String()
	if !authorized {
		authorizations.Remove(k)
	} else {
		authorizations.Set(k, true)
	}
	chain.Emit("AuthorizationSet", "owner", owner.String(), "operator", operator.String(), "authorized", strconv.FormatBool(authorized))
}

// ---------------------------------------------------------------- Interest Accrual

func AccrueInterest(cur realm, marketID string) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	rec := mustGetMarket(marketID)
	accrueInterestInternal(cur, rec, time.Now().Unix())
}

func accrueInterestInternal(cur realm, rec *marketRecord, nowUnix int64) {
	if nowUnix <= rec.State.LastUpdate {
		return
	}
	dt := uint64(nowUnix - rec.State.LastUpdate)
	irm := mustGetIRM(rec.Params.IRMID)
	// Always adapt IRM rateAtTarget when dt > 0 and advance LastUpdate unconditionally
	// so dt is never replayed (CORE-C1), preserving sub-unit interest in InterestRemainderWad.
	borrowRate := irm.BorrowRate(cross(cur), rec.Params, rec.State)
	if rec.State.TotalBorrowAssets == 0 || rec.State.TotalBorrowShares == 0 {
		rec.State.InterestRemainderWad = 0
		rec.State.LastUpdate = nowUnix
		return
	}

	interest, feeAssets, nextRemWad, ok := math.ComputeAccruedInterestWithRemainder(
		rec.State.TotalBorrowAssets, borrowRate, dt, rec.State.FeeBps, rec.State.InterestRemainderWad,
	)
	if !ok {
		panic(types.ErrInvalidAmount)
	}
	rec.State.InterestRemainderWad = nextRemWad
	rec.State.LastUpdate = nowUnix
	if interest == 0 {
		return
	}

	nextBorrow, ok1 := fp.AddU64(rec.State.TotalBorrowAssets, interest)
	nextSupply, ok2 := fp.AddU64(rec.State.TotalSupplyAssets, interest)
	if !ok1 || !ok2 {
		panic(types.ErrInvalidAmount)
	}
	rec.State.TotalBorrowAssets = nextBorrow
	rec.State.TotalSupplyAssets = nextSupply

	if feeAssets > 0 {
		// 50% of protocol fee cut strengthens market-local InsuranceReserve;
		// 50% mints Supply Shares directly to feeRecipient (zero share-inflation).
		reserveSlice, _ := fp.MulDivDown(feeAssets, 5_000, fp.BpsScale)
		treasurySlice := feeAssets - reserveSlice

		if reserveSlice > 0 {
			nextIns, okIns := fp.AddU64(rec.State.InsuranceReserve, reserveSlice)
			if !okIns {
				panic(types.ErrInvalidAmount)
			}
			// Deduct reserveSlice from TotalSupplyAssets so InsuranceReserve is physically backed in escrow
			rec.State.TotalSupplyAssets = fp.SatSubU64(rec.State.TotalSupplyAssets, reserveSlice)
			rec.State.InsuranceReserve = nextIns
		}

		if treasurySlice > 0 {
			// Mint shares to feeRecipient at post-interest share price (excluding treasurySlice dilution)
			feeShares, okFS := math.ToSharesDown(treasurySlice, rec.State.TotalSupplyAssets-treasurySlice, rec.State.TotalSupplyShares)
			if okFS && feeShares > 0 {
				nextTotS, okTS := fp.AddU64(rec.State.TotalSupplyShares, feeShares)
				if !okTS {
					panic(types.ErrInvalidAmount)
				}
				rec.State.TotalSupplyShares = nextTotS
				fpPos := getPosition(string(rec.Params.ID), feeRecipient)
				fpPos.SupplyShares += feeShares
				savePosition(string(rec.Params.ID), feeRecipient, fpPos)
			}
		}

		nextPF, okPF := fp.AddU64(rec.State.ProtocolFeeAssets, feeAssets)
		if okPF {
			rec.State.ProtocolFeeAssets = nextPF
		}
	}

	rec.State.LastUpdate = nowUnix
	chain.Emit(
		"InterestAccrued",
		"market_id", string(rec.Params.ID),
		"rate_wad", strconv.FormatUint(borrowRate, 10),
		"interest", strconv.FormatUint(interest, 10),
		"fee_assets", strconv.FormatUint(feeAssets, 10),
	)
}

// ---------------------------------------------------------------- Supply & Withdraw

func Supply(cur realm, marketID string, assets, minShares uint64, onBehalf address) (uint64, uint64) {
	enterNonReentrant()
	defer exitNonReentrant()

	if !onBehalf.IsValid() || assets == 0 {
		panic(types.ErrInvalidAmount)
	}
	rec := mustGetMarket(marketID)
	if rec.Params.LoanKind != types.AssetNativeUgnot {
		rejectUnexpectedSend(cur)
	}
	if rec.State.SupplyPaused {
		panic(types.ErrPaused)
	}
	accrueInterestInternal(cur, rec, time.Now().Unix())

	if rec.State.SupplyCapAssets < fp.MaxUint64 {
		nextSup, ok := fp.AddU64(rec.State.TotalSupplyAssets, assets)
		if !ok || nextSup > rec.State.SupplyCapAssets {
			panic(types.ErrSupplyCapExceeded)
		}
	}

	shares, ok := math.ToSharesDown(assets, rec.State.TotalSupplyAssets, rec.State.TotalSupplyShares)
	if !ok || shares == 0 {
		panic(types.ErrZeroShares)
	}
	if shares < minShares {
		panic(types.ErrSlippageExceeded)
	}

	nextSup, ok1 := fp.AddU64(rec.State.TotalSupplyAssets, assets)
	nextSh, ok2 := fp.AddU64(rec.State.TotalSupplyShares, shares)
	if !ok1 || !ok2 {
		panic(types.ErrInvalidAmount)
	}
	rec.State.TotalSupplyAssets = nextSup
	rec.State.TotalSupplyShares = nextSh

	pos := getPosition(marketID, onBehalf)
	pos.SupplyShares += shares
	savePosition(marketID, onBehalf, pos)

	caller := cur.Previous().Address()
	pullAsset(cur, rec.Params.LoanKind, rec.Params.LoanTokenKey, caller, assets, "")

	chain.Emit("Supply", "market_id", marketID, "caller", caller.String(), "on_behalf", onBehalf.String(), "assets", strconv.FormatUint(assets, 10), "shares", strconv.FormatUint(shares, 10))
	return assets, shares
}

func Withdraw(cur realm, marketID string, assets, shares uint64, onBehalf, receiver address) (uint64, uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)

	if (assets == 0) == (shares == 0) {
		panic(types.ErrInvalidAmount) // specify exactly one of assets or shares
	}
	if !onBehalf.IsValid() || !receiver.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	caller := cur.Previous().Address()
	if !isAuthorized(onBehalf, caller) {
		panic(types.ErrUnauthorized)
	}

	rec := mustGetMarket(marketID)
	accrueInterestInternal(cur, rec, time.Now().Unix())

	if assets > 0 {
		var ok bool
		shares, ok = math.ToSharesUp(assets, rec.State.TotalSupplyAssets, rec.State.TotalSupplyShares)
		if !ok || shares == 0 {
			panic(types.ErrZeroShares)
		}
		if rec.State.TotalSupplyShares > 0 {
			if prShares, okP := fp.MulDivUp(assets, rec.State.TotalSupplyShares, rec.State.TotalSupplyAssets); okP && prShares > shares {
				shares = prShares
			}
		}
	} else {
		var ok bool
		if shares == rec.State.TotalSupplyShares {
			assets, ok = rec.State.TotalSupplyAssets, rec.State.TotalSupplyAssets > 0
		} else {
			assets, ok = math.ToAssetsDown(shares, rec.State.TotalSupplyAssets, rec.State.TotalSupplyShares)
			if ok && rec.State.TotalSupplyShares > 0 {
				if prAssets, okP := fp.MulDivDown(shares, rec.State.TotalSupplyAssets, rec.State.TotalSupplyShares); okP && prAssets < assets {
					assets = prAssets
				}
			}
		}
		if !ok || assets == 0 {
			panic(types.ErrZeroAssets)
		}
	}

	pos := getPosition(marketID, onBehalf)
	if pos.SupplyShares < shares {
		panic(types.ErrInsufficientLiq)
	}
	available := fp.SatSubU64(rec.State.TotalSupplyAssets, rec.State.TotalBorrowAssets)
	if assets > available || assets > rec.State.TotalSupplyAssets {
		panic(types.ErrInsufficientLiq)
	}

	pos.SupplyShares -= shares
	savePosition(marketID, onBehalf, pos)

	rec.State.TotalSupplyShares -= shares
	rec.State.TotalSupplyAssets -= assets
	if rec.State.TotalSupplyShares == 0 && rec.State.TotalBorrowAssets == 0 && rec.State.TotalSupplyAssets > 0 {
		nextIns, okIns := fp.AddU64(rec.State.InsuranceReserve, rec.State.TotalSupplyAssets)
		if okIns {
			rec.State.InsuranceReserve = nextIns
			rec.State.TotalSupplyAssets = 0
		}
	}

	pushAsset(cur, rec.Params.LoanKind, rec.Params.LoanTokenKey, receiver, assets, "")
	chain.Emit("Withdraw", "market_id", marketID, "caller", caller.String(), "on_behalf", onBehalf.String(), "receiver", receiver.String(), "assets", strconv.FormatUint(assets, 10), "shares", strconv.FormatUint(shares, 10))
	return assets, shares
}

// ---------------------------------------------------------------- Collateral, Borrow, Repay

func SupplyCollateral(cur realm, marketID string, amount uint64, onBehalf address, auxData string) {
	enterNonReentrant()
	defer exitNonReentrant()

	if !onBehalf.IsValid() || amount == 0 {
		panic(types.ErrInvalidAmount)
	}
	rec := mustGetMarket(marketID)
	if rec.Params.CollKind != types.AssetNativeUgnot {
		rejectUnexpectedSend(cur)
	}
	pos := getPosition(marketID, onBehalf)
	nextColl, ok := fp.AddU64(pos.Collateral, amount)
	if !ok {
		panic(types.ErrInvalidAmount)
	}

	caller := cur.Previous().Address()
	pullAsset(cur, rec.Params.CollKind, rec.Params.CollTokenKey, caller, amount, auxData)
	pos.Collateral = nextColl
	savePosition(marketID, onBehalf, pos)
	chain.Emit("SupplyCollateral", "market_id", marketID, "caller", caller.String(), "on_behalf", onBehalf.String(), "amount", strconv.FormatUint(amount, 10))
}

func WithdrawCollateral(cur realm, marketID string, amount uint64, onBehalf, receiver address, packedObs string) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)

	if amount == 0 || !onBehalf.IsValid() || !receiver.IsValid() {
		panic(types.ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	if !isAuthorized(onBehalf, caller) {
		panic(types.ErrUnauthorized)
	}

	rec := mustGetMarket(marketID)
	accrueInterestInternal(cur, rec, time.Now().Unix())

	pos := getPosition(marketID, onBehalf)
	if pos.Collateral < amount {
		panic(types.ErrInsufficientHealth)
	}
	pos.Collateral -= amount

	if pos.BorrowShares > 0 {
		ora := mustGetOracle(rec.Params.OracleID)
		collUSD8, loanUSD8, ok := ora.GetPriceUSD8(cross(cur), rec.Params.CollFeedID, rec.Params.LoanFeedID, packedObs)
		if !ok || collUSD8 == 0 || loanUSD8 == 0 {
			panic(types.ErrStalePrice)
		}
		// Check SafeMode AFTER GetPriceUSD8 so valid fresh packedObs self-recovers stale feeds first.
		if ora.IsSafeMode(rec.Params.CollFeedID) || ora.IsSafeMode(rec.Params.LoanFeedID) {
			panic(types.ErrOracleSafeMode)
		}
		hf, _, _, hOk := math.HealthFactorWad(
			pos.Collateral, collUSD8, loanUSD8,
			rec.Params.CollDecimals, rec.Params.LoanDecimals,
			rec.Params.LLTVBps, rec.State.TotalBorrowAssets, rec.State.TotalBorrowShares, pos.BorrowShares,
		)
		if !hOk || hf < fp.WAD {
			panic(types.ErrInsufficientHealth)
		}
	}

	savePosition(marketID, onBehalf, pos)
	pushAsset(cur, rec.Params.CollKind, rec.Params.CollTokenKey, receiver, amount, "")
	chain.Emit("WithdrawCollateral", "market_id", marketID, "caller", caller.String(), "on_behalf", onBehalf.String(), "receiver", receiver.String(), "amount", strconv.FormatUint(amount, 10))
}

func Borrow(cur realm, marketID string, assets, maxShares uint64, onBehalf, receiver address, packedObs string) (uint64, uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)

	if assets == 0 || !onBehalf.IsValid() || !receiver.IsValid() {
		panic(types.ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	if !isAuthorized(onBehalf, caller) {
		panic(types.ErrUnauthorized)
	}

	rec := mustGetMarket(marketID)
	if rec.State.BorrowPaused {
		panic(types.ErrPaused)
	}
	accrueInterestInternal(cur, rec, time.Now().Unix())

	ora := mustGetOracle(rec.Params.OracleID)
	// Enforce PoR bridge solvency circuit breaker before expanding debt
	if rec.Params.CollPoRReserveID != "" {
		ora.AssertBridgeHealthy(rec.Params.CollPoRReserveID)
	}
	if rec.Params.LoanPoRReserveID != "" {
		ora.AssertBridgeHealthy(rec.Params.LoanPoRReserveID)
	}

	collUSD8, loanUSD8, pOk := ora.GetPriceUSD8(cross(cur), rec.Params.CollFeedID, rec.Params.LoanFeedID, packedObs)
	if !pOk || collUSD8 == 0 || loanUSD8 == 0 {
		panic(types.ErrStalePrice)
	}
	// Check SafeMode AFTER GetPriceUSD8 so valid fresh packedObs self-recovers stale feeds first.
	if ora.IsSafeMode(rec.Params.CollFeedID) || ora.IsSafeMode(rec.Params.LoanFeedID) {
		panic(types.ErrOracleSafeMode)
	}

	nextBorrow, ok1 := fp.AddU64(rec.State.TotalBorrowAssets, assets)
	if !ok1 || nextBorrow > rec.State.TotalSupplyAssets {
		panic(types.ErrInsufficientLiq)
	}
	// CORE-C2: enforce minimum market borrow floor to prevent dust share-inflation attacks.
	if nextBorrow < MinBorrowAssets {
		panic(types.ErrInvalidAmount)
	}
	if rec.State.BorrowCapAssets < fp.MaxUint64 && nextBorrow > rec.State.BorrowCapAssets {
		panic(types.ErrBorrowCapExceeded)
	}

	shares, ok2 := math.ToSharesUp(assets, rec.State.TotalBorrowAssets, rec.State.TotalBorrowShares)
	if !ok2 || shares == 0 {
		panic(types.ErrZeroShares)
	}
	if maxShares > 0 && shares > maxShares {
		panic(types.ErrSlippageExceeded)
	}

	nextBorrowShares, ok3 := fp.AddU64(rec.State.TotalBorrowShares, shares)
	if !ok3 {
		panic(types.ErrInvalidAmount)
	}

	pos := getPosition(marketID, onBehalf)
	candUserBorrowShares, ok4 := fp.AddU64(pos.BorrowShares, shares)
	if !ok4 {
		panic(types.ErrInvalidAmount)
	}
	// Ensure individual position debt is >= MinBorrowAssets to block multi-account dust inflation.
	candUserDebt, okDebt := math.ToAssetsUp(candUserBorrowShares, nextBorrow, nextBorrowShares)
	if !okDebt || candUserDebt < MinBorrowAssets {
		panic(types.ErrInvalidAmount)
	}

	hf, _, _, hOk := math.HealthFactorWad(
		pos.Collateral, collUSD8, loanUSD8,
		rec.Params.CollDecimals, rec.Params.LoanDecimals,
		rec.Params.LLTVBps, nextBorrow, nextBorrowShares, candUserBorrowShares,
	)
	if !hOk || hf < fp.WAD {
		panic(types.ErrInsufficientHealth)
	}

	rec.State.TotalBorrowAssets = nextBorrow
	rec.State.TotalBorrowShares = nextBorrowShares
	pos.BorrowShares = candUserBorrowShares
	savePosition(marketID, onBehalf, pos)
	pushAsset(cur, rec.Params.LoanKind, rec.Params.LoanTokenKey, receiver, assets, "")
	chain.Emit("Borrow", "market_id", marketID, "caller", caller.String(), "on_behalf", onBehalf.String(), "receiver", receiver.String(), "assets", strconv.FormatUint(assets, 10), "shares", strconv.FormatUint(shares, 10))
	return assets, shares
}

// Repay is ALWAYS open (even during BorrowPaused, Oracle Safe Mode, or PoR circuit breaker).
func Repay(cur realm, marketID string, assets, shares uint64, onBehalf address) (uint64, uint64) {
	enterNonReentrant()
	defer exitNonReentrant()

	if (assets == 0) == (shares == 0) {
		panic(types.ErrInvalidAmount)
	}
	if !onBehalf.IsValid() {
		panic(types.ErrInvalidConfig)
	}

	rec := mustGetMarket(marketID)
	if rec.Params.LoanKind != types.AssetNativeUgnot {
		rejectUnexpectedSend(cur)
	}
	accrueInterestInternal(cur, rec, time.Now().Unix())

	pos := getPosition(marketID, onBehalf)
	if assets > 0 {
		var ok bool
		shares, ok = math.ToSharesDown(assets, rec.State.TotalBorrowAssets, rec.State.TotalBorrowShares)
		if !ok || shares == 0 {
			panic(types.ErrZeroShares)
		}
		if shares > pos.BorrowShares {
			panic(types.ErrInvalidAmount)
		}
		if shares == rec.State.TotalBorrowShares {
			if assets >= rec.State.TotalBorrowAssets {
				assets = rec.State.TotalBorrowAssets
			} else if shares > 1 {
				shares--
			} else {
				panic(types.ErrInvalidAmount)
			}
		}
	} else {
		if shares > pos.BorrowShares {
			panic(types.ErrInvalidAmount)
		}
		if shares == rec.State.TotalBorrowShares {
			assets = rec.State.TotalBorrowAssets
		} else {
			var ok bool
			assets, ok = math.ToAssetsUp(shares, rec.State.TotalBorrowAssets, rec.State.TotalBorrowShares)
			if !ok || assets == 0 {
				panic(types.ErrZeroAssets)
			}
			// CORE-C2: partial repay MUST NOT zero TotalBorrowAssets while TotalBorrowShares > 0.
			if assets >= rec.State.TotalBorrowAssets {
				panic(types.ErrInvalidAmount)
			}
		}
	}
	remTotalShares := rec.State.TotalBorrowShares - shares
	remTotalAssets := fp.SatSubU64(rec.State.TotalBorrowAssets, assets)
	if remTotalShares > 0 && remTotalAssets < MinBorrowAssets {
		// Prevent shrinking active market debt below MinBorrowAssets unless closing 100% of market debt.
		panic(types.ErrInvalidAmount)
	}
	remUserShares := pos.BorrowShares - shares
	if remUserShares > 0 && remTotalShares > 0 {
		remUserDebt, okRem := math.ToAssetsUp(remUserShares, remTotalAssets, remTotalShares)
		if !okRem || remUserDebt < MinBorrowAssets {
			panic(types.ErrInvalidAmount)
		}
	}
	pos.BorrowShares = remUserShares
	savePosition(marketID, onBehalf, pos)

	rec.State.TotalBorrowShares = remTotalShares
	rec.State.TotalBorrowAssets = remTotalAssets

	caller := cur.Previous().Address()
	pullAsset(cur, rec.Params.LoanKind, rec.Params.LoanTokenKey, caller, assets, "")
	chain.Emit("Repay", "market_id", marketID, "caller", caller.String(), "on_behalf", onBehalf.String(), "assets", strconv.FormatUint(assets, 10), "shares", strconv.FormatUint(shares, 10))
	return assets, shares
}

// ---------------------------------------------------------------- Liquidation & 2-Step Bad Debt Absorption

// Liquidate seizes borrower's collateral in exchange for repaying bad debt.
// Provide EITHER seizedAssets > 0 OR repaidShares > 0 (not both).
// 20% of the LIF bonus feeds the market's isolated InsuranceReserve.
func Liquidate(
	cur realm,
	marketID string,
	borrower address,
	seizedAssets uint64,
	repaidShares uint64,
	receiver address,
	packedObs string,
) (uint64, uint64) {
	enterNonReentrant()
	defer exitNonReentrant()

	if (seizedAssets == 0) == (repaidShares == 0) {
		panic(types.ErrInvalidAmount)
	}
	if !borrower.IsValid() || !receiver.IsValid() {
		panic(types.ErrInvalidConfig)
	}

	rec := mustGetMarket(marketID)
	if rec.Params.LoanKind != types.AssetNativeUgnot {
		rejectUnexpectedSend(cur)
	}
	if rec.State.LiquidationPaused {
		panic(types.ErrPaused)
	}
	accrueInterestInternal(cur, rec, time.Now().Unix())

	ora := mustGetOracle(rec.Params.OracleID)
	collUSD8, loanUSD8, pOk := ora.GetPriceUSD8(cross(cur), rec.Params.CollFeedID, rec.Params.LoanFeedID, packedObs)
	if !pOk || collUSD8 == 0 || loanUSD8 == 0 {
		panic(types.ErrStalePrice)
	}

	pos := getPosition(marketID, borrower)
	hf, _, _, hOk := math.HealthFactorWad(
		pos.Collateral, collUSD8, loanUSD8,
		rec.Params.CollDecimals, rec.Params.LoanDecimals,
		rec.Params.LLTVBps, rec.State.TotalBorrowAssets, rec.State.TotalBorrowShares, pos.BorrowShares,
	)
	if !hOk || hf >= fp.WAD {
		panic(types.ErrPositionHealthy)
	}

	var repaidAssets uint64
	var clampedToCollateral bool
	if seizedAssets > 0 {
		if seizedAssets > pos.Collateral {
			seizedAssets = pos.Collateral
		}
		// Convert seizedAssets -> loan value rounding UP so Mode A never under-prices seized collateral
		seizedLoanVal, okV := math.CollateralValueInLoanUp(seizedAssets, collUSD8, loanUSD8, rec.Params.CollDecimals, rec.Params.LoanDecimals)
		if !okV || seizedLoanVal == 0 {
			panic(types.ErrInvalidAmount)
		}
		lifWad := math.LiquidationIncentiveWad(rec.Params.LLTVBps)
		var okR bool
		repaidAssets, okR = fp.MulDivUp(seizedLoanVal, fp.WAD, lifWad)
		if !okR || repaidAssets == 0 {
			panic(types.ErrInvalidAmount)
		}
		var okS bool
		repaidShares, okS = math.ToSharesDown(repaidAssets, rec.State.TotalBorrowAssets, rec.State.TotalBorrowShares)
		if !okS || repaidShares == 0 {
			panic(types.ErrZeroShares)
		}
		if repaidShares > pos.BorrowShares {
			repaidShares = pos.BorrowShares
			if repaidShares == rec.State.TotalBorrowShares {
				repaidAssets = rec.State.TotalBorrowAssets
			} else {
				var okA bool
				repaidAssets, okA = math.ToAssetsUp(repaidShares, rec.State.TotalBorrowAssets, rec.State.TotalBorrowShares)
				if !okA || repaidAssets == 0 {
					panic(types.ErrZeroAssets)
				}
			}
			// Proportionally reduce seizedAssets so liquidator cannot seize excess equity when debt is capped.
			qSeize, okQ := math.QuoteSeizeFromRepay(repaidAssets, collUSD8, loanUSD8, rec.Params.CollDecimals, rec.Params.LoanDecimals, rec.Params.LLTVBps)
			if !okQ || qSeize == 0 {
				panic(types.ErrInvalidAmount)
			}
			if qSeize >= pos.Collateral {
				seizedAssets = pos.Collateral
				clampedToCollateral = true
			} else {
				seizedAssets = qSeize
				clampedToCollateral = false
			}
		} else {
			clampedToCollateral = seizedAssets == pos.Collateral && pos.BorrowShares > repaidShares
			if repaidShares == rec.State.TotalBorrowShares && repaidAssets < rec.State.TotalBorrowAssets {
				if repaidShares > 1 {
					repaidShares--
				} else {
					repaidAssets = rec.State.TotalBorrowAssets
				}
			}
		}
	} else {
		if repaidShares > pos.BorrowShares {
			repaidShares = pos.BorrowShares
		}
		if repaidShares == rec.State.TotalBorrowShares {
			repaidAssets = rec.State.TotalBorrowAssets
		} else {
			var okA bool
			repaidAssets, okA = math.ToAssetsUp(repaidShares, rec.State.TotalBorrowAssets, rec.State.TotalBorrowShares)
			if !okA || repaidAssets == 0 {
				panic(types.ErrZeroAssets)
			}
		}
		var okQ bool
		seizedAssets, okQ = math.QuoteSeizeFromRepay(repaidAssets, collUSD8, loanUSD8, rec.Params.CollDecimals, rec.Params.LoanDecimals, rec.Params.LLTVBps)
		if !okQ || (seizedAssets == 0 && pos.Collateral > 0) {
			panic(types.ErrInvalidAmount)
		}
		if seizedAssets >= pos.Collateral {
			seizedAssets = pos.Collateral
			clampedToCollateral = pos.BorrowShares > repaidShares
		}
	}

	if rec.State.TotalBorrowShares > repaidShares && repaidAssets >= rec.State.TotalBorrowAssets {
		panic(types.ErrInvalidAmount)
	}

	pos.Collateral -= seizedAssets
	pos.BorrowShares -= repaidShares

	// Sweep worthless dust collateral (< 1 unit of loan value) BEFORE bad-debt & protocol-split calculation
	// so protocolSeize is strictly zero whenever dust-sweep bad debt is realized (LOW-01).
	dustSwept := false
	if pos.Collateral > 0 && pos.BorrowShares > 0 {
		remVal, remOk := math.CollateralValueInLoan(pos.Collateral, collUSD8, loanUSD8, rec.Params.CollDecimals, rec.Params.LoanDecimals)
		if remOk && remVal == 0 {
			seizedAssets += pos.Collateral
			pos.Collateral = 0
			dustSwept = true
		}
	}

	// Protocol split: 20% of the liquidation bonus goes to feeRecipient ONLY when fully solvent
	// (zero protocol fee when bad debt is realized or collateral is capped short of full LIF).
	willHaveBadDebt := pos.Collateral == 0 && pos.BorrowShares > 0
	var protocolSeize uint64
	lifWad := math.LiquidationIncentiveWad(rec.Params.LLTVBps)
	if !willHaveBadDebt && !clampedToCollateral && !dustSwept && lifWad > fp.WAD && seizedAssets > 0 {
		// bonus fraction of total seized = (LIF - 1) / LIF; protocol takes 20% of bonus portion
		bonusColl, okB := fp.MulDivDown(seizedAssets, lifWad-fp.WAD, lifWad)
		if okB {
			protocolSeize, _ = fp.MulDivDown(bonusColl, math.LiquidationProtocolBp, fp.BpsScale)
		}
	}
	keeperSeize := seizedAssets - protocolSeize

	rec.State.TotalBorrowShares -= repaidShares
	rec.State.TotalBorrowAssets = fp.SatSubU64(rec.State.TotalBorrowAssets, repaidAssets)

	// 2-Step Isolated Bad Debt Absorption if all borrower collateral is gone
	var badDebtAssets uint64
	if pos.Collateral == 0 && pos.BorrowShares > 0 {
		remShares := pos.BorrowShares
		if remShares == rec.State.TotalBorrowShares {
			badDebtAssets = rec.State.TotalBorrowAssets
		} else {
			badDebtAssets, _ = math.ToAssetsUp(remShares, rec.State.TotalBorrowAssets, rec.State.TotalBorrowShares)
			badDebtAssets = fp.MinU64(badDebtAssets, rec.State.TotalBorrowAssets)
		}
		pos.BorrowShares = 0
		rec.State.TotalBorrowShares -= remShares
		rec.State.TotalBorrowAssets = fp.SatSubU64(rec.State.TotalBorrowAssets, badDebtAssets)

		// Step 1: Absorb via market-local InsuranceReserve first
		covered := fp.MinU64(badDebtAssets, rec.State.InsuranceReserve)
		if covered > 0 {
			rec.State.InsuranceReserve -= covered
		}
		// Step 2: Socialize any remaining uncovered bad debt strictly inside THIS market
		uncovered := badDebtAssets - covered
		if uncovered > 0 {
			rec.State.TotalSupplyAssets = fp.SatSubU64(rec.State.TotalSupplyAssets, uncovered)
			if rec.State.TotalSupplyAssets == 0 && rec.State.TotalSupplyShares > 0 {
				rec.State.SupplyPaused = true
			}
		}
	}

	savePosition(marketID, borrower, pos)

	caller := cur.Previous().Address()
	pullAsset(cur, rec.Params.LoanKind, rec.Params.LoanTokenKey, caller, repaidAssets, "")
	if keeperSeize > 0 {
		pushAsset(cur, rec.Params.CollKind, rec.Params.CollTokenKey, receiver, keeperSeize, "")
	}
	if protocolSeize > 0 {
		pushAsset(cur, rec.Params.CollKind, rec.Params.CollTokenKey, feeRecipient, protocolSeize, "")
	}

	chain.Emit(
		"Liquidate",
		"market_id", marketID,
		"borrower", borrower.String(),
		"repaid_assets", strconv.FormatUint(repaidAssets, 10),
		"seized_coll", strconv.FormatUint(seizedAssets, 10),
		"protocol_seize", strconv.FormatUint(protocolSeize, 10),
		"bad_debt", strconv.FormatUint(badDebtAssets, 10),
	)
	return seizedAssets, repaidAssets
}

// ---------------------------------------------------------------- FlashLoan

// FlashLoan lends idle GRC-20 assets inside a single transaction with non-nested flash-loan
// guard and delta-escrow solvency verification (allowing atomic Leverage/Deleverage callbacks).
func FlashLoan(
	cur realm,
	tokenKey string,
	receiver interfaces.FlashLoanReceiver,
	amount uint64,
	data string,
) uint64 {
	if flashLoanActive || reentrancyDepth != 0 {
		panic(types.ErrReentrancy)
	}
	rejectUnexpectedSend(cur)
	key := "grc20:" + tokenKey
	flashLoanActive = true
	flashLoanAssetKey = key
	defer func() {
		flashLoanActive = false
		flashLoanAssetKey = ""
	}()

	if amount == 0 || receiver == nil {
		panic(types.ErrInvalidAmount)
	}
	tok := grc20reg.MustGet(tokenKey)
	fee, ok := fp.MulDivUp(amount, flashLoanFeeBps, fp.BpsScale)
	if !ok {
		panic(types.ErrInvalidAmount)
	}

	preSigned := tok.BalanceOf(selfAddr)
	amt64 := mustInt64(amount)
	if preSigned < amt64 {
		panic(types.ErrInsufficientLiq)
	}
	preBal := uint64(preSigned)
	preExpected := getTreeU64(&expectedEscrow, key)
	preSurplus := fp.SatSubU64(preBal, preExpected)

	caller := cur.Previous().Address()
	recvAddr := receiver.ReceiverAddress()
	if !recvAddr.IsValid() || recvAddr == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	grc20reg.Transfer(0, cur, tokenKey, recvAddr, amt64)
	if err := receiver.OnAstroFlashLoan(cross(cur), caller, tokenKey, amount, fee, data); err != nil {
		panic(err)
	}

	postSigned := tok.BalanceOf(selfAddr)
	if postSigned < 0 {
		panic(types.ErrInvalidFlashLoan)
	}
	postBal := uint64(postSigned)
	postExpected := getTreeU64(&expectedEscrow, key)
	baseReq, ok1 := fp.AddU64(postExpected, preSurplus)
	reqPost, ok2 := fp.AddU64(baseReq, fee)
	if !ok1 || !ok2 || postBal < reqPost {
		panic(types.ErrInvalidFlashLoan)
	}
	actualFee := postBal - baseReq
	addExpectedEscrow(key, actualFee)
	nextBucket, okB := fp.AddU64(getTreeU64(&flashFeeBuckets, key), actualFee)
	if !okB {
		panic(types.ErrInvalidAmount)
	}
	flashFeeBuckets.Set(key, nextBucket)

	chain.Emit("FlashLoan", "token", tokenKey, "amount", strconv.FormatUint(amount, 10), "fee", strconv.FormatUint(actualFee, 10))
	return actualFee
}
