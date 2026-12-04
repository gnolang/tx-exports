package cribb

import (
	pcribb "gno.land/p/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"
)

// MILESTONE 02 - UNAUDITED. NOT PRODUCTION READY.
//
// Execution pattern for every state-changing operation:
//   1. take the reentrancy lock;
//   2. validate inputs and load state (copies);
//   3. accrue interest and compute ALL new values on copies;
//   4. check invariants and native/token backing;
//   5. INCOMING external calls (TransferFrom) happen before any credit;
//      OUTGOING external calls happen after the state is committed, and a
//      failure restores the pre-call snapshot explicitly.
// Entry points panic on any error so the VM also reverts attached coins.

// ---------------------------------------------------------------------------
// Market creation and administration
// ---------------------------------------------------------------------------

func (e *Engine) createMarket(env Env, path string, cfg pcribb.RiskConfig, quorum uint64) (uint64, error) {
	if err := e.enter(); err != nil {
		return 0, err
	}
	defer e.exit()
	if err := pcribb.ValidateRiskConfig(cfg); err != nil {
		return 0, err
	}
	if quorum == 0 || quorum > MaxReporters {
		return 0, ErrInvalidQuorum
	}
	if path == "" {
		return 0, ErrTokenNotRegistered
	}
	if _, dup := avlGet(e.tokenIndex, path); dup {
		return 0, ErrDuplicateMarket
	}
	tok, err := env.resolver().Resolve(path)
	if err != nil {
		return 0, err
	}
	if tok == nil {
		return 0, ErrTokenNotRegistered
	}
	if tok.Decimals() != cfg.CollateralDecimals {
		return 0, ErrTokenDecimals
	}
	id := e.nextMarketID
	ms := MarketState{
		ID:            id,
		TokenPath:     path,
		Creator:       env.Caller,
		CreatedHeight: env.Height,
		InitialConfig: cfg,
		M:             pcribb.Market{Config: cfg, LastAccrualHeight: env.Height},
		MinQuorum:     quorum,
	}
	e.setMarket(ms)
	e.tokenIndex.Set(path, id)
	e.nextMarketID = id + 1
	return id, nil
}

func (e *Engine) setPaused(env Env, id uint64, paused bool) error {
	if err := e.requireAdmin(env); err != nil {
		return err
	}
	ms, err := e.loadMarket(id)
	if err != nil {
		return err
	}
	ms.Paused = paused
	e.setMarket(ms)
	if paused {
		e.record(env, "PauseMarket", id, "", "")
	} else {
		e.record(env, "UnpauseMarket", id, "", "")
	}
	return nil
}

func (e *Engine) proposeAdmin(env Env, next address) error {
	if err := e.requireAdmin(env); err != nil {
		return err
	}
	if next == "" {
		return ErrBadAmount
	}
	e.pendingAdmin = next
	e.record(env, "ProposeAdmin", 0, next, "")
	return nil
}

func (e *Engine) acceptAdmin(env Env) error {
	if e.pendingAdmin == "" || env.Caller != e.pendingAdmin {
		return ErrNotPendingAdmin
	}
	old := e.admin
	e.admin = env.Caller
	e.pendingAdmin = ""
	e.record(env, "AcceptAdmin", 0, old, "")
	return nil
}

func (e *Engine) token(env Env, ms MarketState) (CollateralToken, error) {
	tok, err := env.resolver().Resolve(ms.TokenPath)
	if err != nil {
		return nil, err
	}
	if tok == nil {
		return nil, ErrTokenNotRegistered
	}
	if tok.Decimals() != ms.InitialConfig.CollateralDecimals {
		return nil, ErrTokenDecimals
	}
	return tok, nil
}

// ---------------------------------------------------------------------------
// Lender operations
// ---------------------------------------------------------------------------

// supply credits `attached` ugnot (already received by the realm) as a lender
// deposit. Returns shares minted.
func (e *Engine) supply(env Env, id, attached, minShares uint64) (uint64, error) {
	if err := e.enter(); err != nil {
		return 0, err
	}
	defer e.exit()
	if attached == 0 {
		return 0, ErrZeroAmount
	}
	ms, err := e.loadMarket(id)
	if err != nil {
		return 0, err
	}
	if ms.Paused {
		return 0, ErrMarketPaused
	}
	if ms.BadDebtAssets > 0 {
		return 0, ErrMarketImpaired
	}
	pos := e.getPos(id, env.Caller)
	if err := e.accrue(&ms, env.Height); err != nil {
		return 0, err
	}
	shares, err := pcribb.SharesForSupplyDeposit(ms.M, attached)
	if err != nil {
		return 0, err
	}
	if shares < minShares {
		return 0, ErrSlippage
	}
	newTotal, err := pcribb.SafeAdd(e.totalCash, attached)
	if err != nil {
		return 0, err
	}
	ms.M.TotalSupplyAssets += attached // overflow excluded by SharesForSupplyDeposit
	ms.M.TotalSupplyShares += shares
	ms.Cash += attached
	pos.SupplyShares += shares
	if err := checkMarket(ms); err != nil {
		return 0, err
	}
	if err := e.checkNativeBacking(env, newTotal, 0); err != nil {
		return 0, err
	}
	e.setMarket(ms)
	e.setPos(id, env.Caller, pos)
	e.totalCash = newTotal
	return shares, nil
}

// withdraw pays `assets` ugnot to the caller, burning supply shares.
func (e *Engine) withdraw(env Env, id, assets, maxShares uint64) (uint64, error) {
	if err := e.enter(); err != nil {
		return 0, err
	}
	defer e.exit()
	if assets == 0 {
		return 0, ErrZeroAmount
	}
	ms, err := e.loadMarket(id)
	if err != nil {
		return 0, err
	}
	pos := e.getPos(id, env.Caller)
	s := e.snap(ms, env.Caller, pos)
	if err := e.accrue(&ms, env.Height); err != nil {
		return 0, err
	}
	if assets > pcribb.AvailableLiquidity(ms.M) || assets > ms.Cash {
		return 0, ErrInsufficientLiquidity
	}
	shares, err := pcribb.SharesForSupplyWithdraw(ms.M, assets)
	if err != nil {
		return 0, err
	}
	if shares > maxShares {
		return 0, ErrSlippage
	}
	if shares > pos.SupplyShares {
		return 0, ErrInsufficientShares
	}
	ms.M.TotalSupplyAssets -= assets // assets <= liquidity <= supply
	ms.M.TotalSupplyShares -= shares // shares <= pos <= total
	ms.Cash -= assets
	pos.SupplyShares -= shares
	newTotal := e.totalCash - assets // assets <= Cash <= totalCash
	if err := checkMarket(ms); err != nil {
		return 0, err
	}
	if err := e.checkNativeBacking(env, newTotal, assets); err != nil {
		return 0, err
	}
	e.setMarket(ms)
	e.setPos(id, env.Caller, pos)
	e.totalCash = newTotal
	if err := env.Bank.Send(env.Caller, assets); err != nil {
		e.restore(s)
		return 0, ErrNativeSendFailed
	}
	return shares, nil
}

// ---------------------------------------------------------------------------
// Collateral operations
// ---------------------------------------------------------------------------

func (e *Engine) depositCollateral(env Env, id, amount uint64) error {
	if err := e.enter(); err != nil {
		return err
	}
	defer e.exit()
	if amount == 0 {
		return ErrZeroAmount
	}
	ms, err := e.loadMarket(id)
	if err != nil {
		return err
	}
	if ms.Paused {
		return ErrMarketPaused
	}
	if ms.BadDebtAssets > 0 {
		return ErrMarketImpaired
	}
	tok, err := e.token(env, ms)
	if err != nil {
		return err
	}
	pos := e.getPos(id, env.Caller)
	newTotalColl, err := pcribb.SafeAdd(ms.TotalCollateral, amount)
	if err != nil {
		return err
	}
	newPosColl, err := pcribb.SafeAdd(pos.CollateralAmount, amount)
	if err != nil {
		return err
	}
	before := tok.BalanceOf(env.Self)
	if err := tok.TransferFrom(env.Caller, env.Self, amount); err != nil {
		return ErrTokenTransferFailed
	}
	after := tok.BalanceOf(env.Self)
	if after < before || after-before != amount {
		// Fee-on-transfer / rebasing / misreporting token. The entry point
		// panics, which also reverts the token movement.
		return ErrTokenDeltaMismatch
	}
	if after < newTotalColl {
		return ErrCollateralInsolvent
	}
	// Credit only after verified receipt.
	ms.TotalCollateral = newTotalColl
	pos.CollateralAmount = newPosColl
	e.setMarket(ms)
	e.setPos(id, env.Caller, pos)
	return nil
}

func (e *Engine) withdrawCollateral(env Env, id, amount uint64) error {
	if err := e.enter(); err != nil {
		return err
	}
	defer e.exit()
	if amount == 0 {
		return ErrZeroAmount
	}
	ms, err := e.loadMarket(id)
	if err != nil {
		return err
	}
	if ms.Paused {
		return ErrMarketPaused
	}
	price, err := e.oraclePrice(ms, env.Height)
	if err != nil {
		return err
	}
	tok, err := e.token(env, ms)
	if err != nil {
		return err
	}
	pos := e.getPos(id, env.Caller)
	s := e.snap(ms, env.Caller, pos)
	if err := e.accrue(&ms, env.Height); err != nil {
		return err
	}
	if amount > pos.CollateralAmount {
		return ErrInsufficientCollateral
	}
	debt, err := positionDebt(ms.M, pos.BorrowShares)
	if err != nil {
		return err
	}
	remaining := pos.CollateralAmount - amount
	if debt > 0 {
		hf, err := pcribb.HealthFactor(ms.M.Config, remaining, debt, price)
		if err != nil {
			return err
		}
		if hf < pcribb.WadScale {
			return ErrUnhealthyAfterWithdraw
		}
	}
	bal := tok.BalanceOf(env.Self)
	if bal < ms.TotalCollateral {
		return ErrCollateralInsolvent
	}
	ms.TotalCollateral -= amount
	pos.CollateralAmount = remaining
	if err := checkMarket(ms); err != nil {
		return err
	}
	e.setMarket(ms)
	e.setPos(id, env.Caller, pos)
	if err := e.sendCollateral(tok, env, env.Caller, amount); err != nil {
		e.restore(s)
		return err
	}
	return nil
}

// sendCollateral performs an OUTGOING token transfer and verifies the realm's
// balance dropped by exactly `amount`.
func (e *Engine) sendCollateral(tok CollateralToken, env Env, to address, amount uint64) error {
	before := tok.BalanceOf(env.Self)
	if err := tok.Transfer(to, amount); err != nil {
		return ErrTokenTransferFailed
	}
	after := tok.BalanceOf(env.Self)
	if after > before || before-after != amount {
		return ErrTokenDeltaMismatch
	}
	return nil
}

// ---------------------------------------------------------------------------
// Borrower operations
// ---------------------------------------------------------------------------

func (e *Engine) borrow(env Env, id, amount, maxDebtShares uint64) (uint64, error) {
	if err := e.enter(); err != nil {
		return 0, err
	}
	defer e.exit()
	if amount == 0 {
		return 0, ErrZeroAmount
	}
	ms, err := e.loadMarket(id)
	if err != nil {
		return 0, err
	}
	if ms.Paused {
		return 0, ErrMarketPaused
	}
	if ms.BadDebtAssets > 0 {
		return 0, ErrMarketImpaired
	}
	price, err := e.oraclePrice(ms, env.Height)
	if err != nil {
		return 0, err
	}
	pos := e.getPos(id, env.Caller)
	s := e.snap(ms, env.Caller, pos)
	if err := e.accrue(&ms, env.Height); err != nil {
		return 0, err
	}
	if amount > pcribb.AvailableLiquidity(ms.M) || amount > ms.Cash {
		return 0, ErrInsufficientLiquidity
	}
	shares, err := pcribb.SharesForBorrow(ms.M, amount)
	if err != nil {
		return 0, err
	}
	if shares > maxDebtShares {
		return 0, ErrSlippage
	}
	ms.M.TotalBorrowAssets += amount // checked by SharesForBorrow
	ms.M.TotalBorrowShares += shares
	pos.BorrowShares += shares
	newDebt, err := positionDebt(ms.M, pos.BorrowShares)
	if err != nil {
		return 0, err
	}
	maxBorrow, err := pcribb.MaxBorrowAssets(ms.M.Config, pos.CollateralAmount, price)
	if err != nil {
		return 0, err
	}
	if newDebt > maxBorrow {
		return 0, ErrExceedsBorrowCapacity
	}
	if newDebt < ms.M.Config.MinDebtAssets {
		return 0, ErrDebtBelowMin
	}
	ms.Cash -= amount
	newTotal := e.totalCash - amount
	if err := checkMarket(ms); err != nil {
		return 0, err
	}
	if err := e.checkNativeBacking(env, newTotal, amount); err != nil {
		return 0, err
	}
	e.setMarket(ms)
	e.setPos(id, env.Caller, pos)
	e.totalCash = newTotal
	if err := env.Bank.Send(env.Caller, amount); err != nil {
		e.restore(s)
		return 0, ErrNativeSendFailed
	}
	return shares, nil
}

// repay applies up to the caller's debt from `attached` ugnot and refunds the
// rest. Allowed in paused and impaired markets. Returns ugnot applied.
func (e *Engine) repay(env Env, id, attached uint64) (uint64, error) {
	if err := e.enter(); err != nil {
		return 0, err
	}
	defer e.exit()
	if attached == 0 {
		return 0, ErrZeroAmount
	}
	ms, err := e.loadMarket(id)
	if err != nil {
		return 0, err
	}
	pos := e.getPos(id, env.Caller)
	s := e.snap(ms, env.Caller, pos)
	if err := e.accrue(&ms, env.Height); err != nil {
		return 0, err
	}
	debt, err := positionDebt(ms.M, pos.BorrowShares)
	if err != nil {
		return 0, err
	}
	if debt == 0 {
		return 0, ErrNoDebt
	}
	applied := attached
	if applied > debt {
		applied = debt
	}
	var burn uint64
	if applied == debt {
		burn = pos.BorrowShares
	} else {
		burn, err = pcribb.SharesForRepay(ms.M, applied)
		if err != nil {
			return 0, err
		}
		if burn >= pos.BorrowShares {
			return 0, ErrInvariant
		}
	}
	ms.M.TotalBorrowAssets -= applied // applied <= debt <= TotalBorrowAssets
	ms.M.TotalBorrowShares -= burn
	pos.BorrowShares -= burn
	if pos.BorrowShares > 0 {
		rem, err := positionDebt(ms.M, pos.BorrowShares)
		if err != nil {
			return 0, err
		}
		if rem < ms.M.Config.MinDebtAssets {
			return 0, ErrDebtDust
		}
	}
	newTotal, err := pcribb.SafeAdd(e.totalCash, applied)
	if err != nil {
		return 0, err
	}
	ms.Cash += applied
	refund := attached - applied
	if err := checkMarket(ms); err != nil {
		return 0, err
	}
	if err := e.checkNativeBacking(env, newTotal, refund); err != nil {
		return 0, err
	}
	e.setMarket(ms)
	e.setPos(id, env.Caller, pos)
	e.totalCash = newTotal
	if refund > 0 {
		if err := env.Bank.Send(env.Caller, refund); err != nil {
			e.restore(s)
			return 0, ErrNativeSendFailed
		}
	}
	return applied, nil
}

// ---------------------------------------------------------------------------
// Liquidation and bad debt
// ---------------------------------------------------------------------------

// liquidate lets the caller repay part of an unhealthy borrower's debt with
// `attached` ugnot and receive collateral plus the configured bonus. Allowed
// while paused (it protects solvency) but only with a valid oracle.
func (e *Engine) liquidate(env Env, id uint64, borrower address, attached, minOut uint64) (uint64, uint64, error) {
	if err := e.enter(); err != nil {
		return 0, 0, err
	}
	defer e.exit()
	if attached == 0 {
		return 0, 0, ErrZeroAmount
	}
	ms, err := e.loadMarket(id)
	if err != nil {
		return 0, 0, err
	}
	price, err := e.oraclePrice(ms, env.Height)
	if err != nil {
		return 0, 0, err
	}
	tok, err := e.token(env, ms)
	if err != nil {
		return 0, 0, err
	}
	pos := e.getPos(id, borrower)
	s := e.snap(ms, borrower, pos)
	if err := e.accrue(&ms, env.Height); err != nil {
		return 0, 0, err
	}
	debt, err := positionDebt(ms.M, pos.BorrowShares)
	if err != nil {
		return 0, 0, err
	}
	res, err := pcribb.CalcLiquidation(ms.M.Config, pos.CollateralAmount, debt, price, attached)
	if err != nil {
		return 0, 0, err
	}
	if res.SeizeCollateral < minOut {
		return 0, 0, ErrSlippage
	}
	var burn uint64
	if res.RepayAssets == debt {
		burn = pos.BorrowShares
	} else {
		burn, err = pcribb.SharesForRepay(ms.M, res.RepayAssets)
		if err != nil {
			return 0, 0, err
		}
		if burn >= pos.BorrowShares {
			return 0, 0, ErrInvariant
		}
	}
	bal := tok.BalanceOf(env.Self)
	if bal < ms.TotalCollateral {
		return 0, 0, ErrCollateralInsolvent
	}
	ms.M.TotalBorrowAssets -= res.RepayAssets // RepayAssets <= debt <= TotalBorrowAssets
	ms.M.TotalBorrowShares -= burn
	pos.BorrowShares -= burn
	pos.CollateralAmount -= res.SeizeCollateral
	ms.TotalCollateral -= res.SeizeCollateral
	newTotal, err := pcribb.SafeAdd(e.totalCash, res.RepayAssets)
	if err != nil {
		return 0, 0, err
	}
	ms.Cash += res.RepayAssets

	// Collateral exhausted but debt remains: write the remainder off.
	if pos.CollateralAmount == 0 && pos.BorrowShares > 0 {
		rest, err := positionDebt(ms.M, pos.BorrowShares)
		if err != nil {
			return 0, 0, err
		}
		if err := writeOff(&ms, rest, pos.BorrowShares); err != nil {
			return 0, 0, err
		}
		pos.BorrowShares = 0
	}
	refund := attached - res.RepayAssets
	if err := checkMarket(ms); err != nil {
		return 0, 0, err
	}
	if err := e.checkNativeBacking(env, newTotal, refund); err != nil {
		return 0, 0, err
	}
	e.setMarket(ms)
	e.setPos(id, borrower, pos)
	e.totalCash = newTotal

	// Outgoing calls: token first (the likelier failure), native refund last.
	if err := e.sendCollateral(tok, env, env.Caller, res.SeizeCollateral); err != nil {
		e.restore(s)
		return 0, 0, err
	}
	if refund > 0 {
		if err := env.Bank.Send(env.Caller, refund); err != nil {
			e.restore(s)
			return 0, 0, ErrNativeSendFailed
		}
	}
	return res.RepayAssets, res.SeizeCollateral, nil
}

// writeOff removes `rest` ugnot of uncollectable debt (owed by a position
// holding `shares` borrow shares) from the market:
//  1. reserves absorb as much as they can (borrow and reserves both shrink;
//     cash is unchanged);
//  2. the unabsorbed remainder u is recorded in BadDebtAssets and removed from
//     BOTH TotalBorrowAssets and TotalSupplyAssets, i.e. lenders' claims fall
//     by u (cash is unchanged, no phantom yield, no unbacked claim).
// Borrow shares of the position are burned.
func writeOff(ms *MarketState, rest, shares uint64) error {
	if rest > ms.M.TotalBorrowAssets || shares > ms.M.TotalBorrowShares {
		return ErrInvariant
	}
	absorbed := rest
	if absorbed > ms.M.TotalReserves {
		absorbed = ms.M.TotalReserves
	}
	ms.M.TotalReserves -= absorbed
	ms.M.TotalBorrowAssets -= absorbed
	ms.ReserveAbsorbed += absorbed
	u := rest - absorbed
	if u > 0 {
		if u > ms.M.TotalSupplyAssets {
			return ErrInvariant
		}
		ms.M.TotalBorrowAssets -= u
		ms.M.TotalSupplyAssets -= u
		ms.BadDebtAssets += u
	}
	ms.M.TotalBorrowShares -= shares
	return nil
}
