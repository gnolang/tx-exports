// Package markets is Deloan's lending realm: a set of isolated markets,
// each lending one GRC20 token against another, priced by a GnoSwap TWAP.
//
// Using a market: approve this realm's address on the token you are moving
// (the token realm's Approve), then call Supply, SupplyCollateral, Borrow,
// Repay, Withdraw or WithdrawCollateral. Liquidate is open to anyone.
//
// All accounting lives in p/deloan/market; this realm moves tokens, reads
// the oracle and holds the admin controls (admin.gno).
package markets

import (
	"strconv"
	"time"

	"chain"

	u256 "gno.land/p/onbloc/uint256/v0"

	"gno.land/p/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/market"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/nt/grc20reg/v0"
)

type entry struct {
	ID              uint64
	LoanToken       string // grc20reg key
	CollateralToken string // grc20reg key
	Oracle          OracleConfig
	M               *market.Market

	// Tokens this market holds. Markets can share a token (Phase 0: GNS is
	// market 1's loan and market 2's collateral) and the realm has one
	// balance per token, so each market keeps its own count and can never
	// pay out another market's tokens, even if its engine were wrong.
	LoanCash       int64
	CollateralCash int64

	// LiquidationsFrom holds liquidations off until this time after an
	// unpause (at most LiquidationGrace), so borrowers get to act first.
	// Withdrawals of supplied tokens wait with them: suppliers watching the
	// chain could otherwise leave with the liquidity while the positions that
	// could cost them cannot be liquidated (fourth pass D1).
	LiquidationsFrom int64

	// PausedAt is when the current or latest pause began, UnpausedAt when
	// the latest pause ended. The grace after an unpause lasts no longer
	// than the pause did, and a risk change queued before an unpause waits
	// one full delay after it, so users can always leave first.
	PausedAt   int64
	UnpausedAt int64
}

// liquidationsOpen reports whether liquidations may run in e at time t.
func (e *entry) liquidationsOpen(t int64) bool { return !e.M.Paused && t >= e.LiquidationsFrom }

// pause pauses e, recording when the pause began (once, if already paused).
func (e *entry) pause(t int64) {
	if !e.M.Paused {
		e.PausedAt = t
	}
	e.M.Paused = true
}

var (
	marketsByID        = avl.NewTree() // padded id -> *entry
	nextID      uint64 = 1
)

func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func mustGet(id uint64) *entry {
	v := marketsByID.Get(key(id))
	if v == nil {
		panic("markets: unknown market " + strconv.FormatUint(id, 10))
	}
	return v.(*entry)
}

func now() int64 { return time.Now().Unix() }

func fmtInt(v int64) string { return strconv.FormatInt(v, 10) }

// pull moves amount of token from `from` into this realm and credits it to
// the market's count. `from` must have approved this realm's address.
func pull(cur realm, token string, from address, amount int64, cash *int64) {
	grc20reg.TransferFrom(0, cur, token, from, cur.Address(), amount)
	*cash += amount
}

// push sends amount of token to `to` out of the market's own count.
func push(cur realm, token string, to address, amount int64, cash *int64) {
	if amount > *cash {
		panic("markets: payout exceeds this market's own tokens")
	}
	*cash -= amount
	grc20reg.Transfer(0, cur, token, to, amount)
}

// ---- supply side ----

// Supply lends `amount` of the market's loan token. Requires an allowance
// for this realm on the loan token.
func Supply(cur realm, marketID uint64, amount int64) {
	e := mustGet(marketID)
	caller := cur.Previous().Address()
	shares := e.M.Supply(now(), caller, amount)
	pull(cur, e.LoanToken, caller, amount, &e.LoanCash)
	chain.Emit("Supply", "market", key(marketID), "user", caller.String(),
		"assets", fmtInt(amount), "shares", shares.Dec())
}

// Withdraw redeems up to `amount` of the caller's supplied loan tokens.
// Pass a very large amount to withdraw everything available to you. After an
// unpause, withdrawals reopen together with liquidations (fourth pass D1).
func Withdraw(cur realm, marketID uint64, amount int64) {
	e := mustGet(marketID)
	if !e.M.Paused && now() < e.LiquidationsFrom {
		panic(errWithdrawGrace)
	}
	caller := cur.Previous().Address()
	out := e.M.Withdraw(now(), caller, amount)
	if out > 0 {
		push(cur, e.LoanToken, caller, out, &e.LoanCash)
	}
	chain.Emit("Withdraw", "market", key(marketID), "user", caller.String(), "assets", fmtInt(out))
}

// ---- collateral ----

// SupplyCollateral deposits `amount` of the collateral token. Requires an
// allowance for this realm on the collateral token.
func SupplyCollateral(cur realm, marketID uint64, amount int64) {
	e := mustGet(marketID)
	caller := cur.Previous().Address()
	e.M.SupplyCollateral(caller, amount)
	pull(cur, e.CollateralToken, caller, amount, &e.CollateralCash)
	chain.Emit("SupplyCollateral", "market", key(marketID), "user", caller.String(), "amount", fmtInt(amount))
}

// WithdrawCollateral returns collateral if the position stays within the
// market's borrow limit.
func WithdrawCollateral(cur realm, marketID uint64, amount int64) {
	e := mustGet(marketID)
	caller := cur.Previous().Address()
	var price *u256.Uint
	if !e.M.Position(caller).BorrowShares.IsZero() {
		price = e.Oracle.priceForNewRisk()
	}
	out := e.M.WithdrawCollateral(now(), caller, amount, price)
	push(cur, e.CollateralToken, caller, out, &e.CollateralCash)
	chain.Emit("WithdrawCollateral", "market", key(marketID), "user", caller.String(), "amount", fmtInt(out))
}

// ---- borrow side ----

// Borrow lends `amount` of the loan token against the caller's collateral.
func Borrow(cur realm, marketID uint64, amount int64) {
	e := mustGet(marketID)
	caller := cur.Previous().Address()
	shares := e.M.Borrow(now(), caller, amount, e.Oracle.priceForNewRisk())
	push(cur, e.LoanToken, caller, amount, &e.LoanCash)
	chain.Emit("Borrow", "market", key(marketID), "user", caller.String(),
		"assets", fmtInt(amount), "shares", shares.Dec())
}

// Repay pays down the caller's own debt. Offering more than is owed repays
// in full and pulls only what is owed.
func Repay(cur realm, marketID uint64, amount int64) {
	repay(cur, marketID, cur.Previous().Address(), amount)
}

// RepayFor pays down someone else's debt with the caller's tokens.
func RepayFor(cur realm, marketID uint64, borrower address, amount int64) {
	repay(cur, marketID, borrower, amount)
}

func repay(cur realm, marketID uint64, borrower address, amount int64) {
	e := mustGet(marketID)
	payer := cur.Previous().Address()
	paid := e.M.Repay(now(), borrower, amount)
	pull(cur, e.LoanToken, payer, paid, &e.LoanCash)
	chain.Emit("Repay", "market", key(marketID), "borrower", borrower.String(),
		"payer", payer.String(), "assets", fmtInt(paid))
}

// ---- liquidation ----

// Liquidate repays up to `amount` of an unhealthy borrower's debt with the
// caller's loan tokens and sends the caller the seized collateral, including
// the liquidation bonus. Anyone may call it; it fails on healthy positions.
func Liquidate(cur realm, marketID uint64, borrower address, amount int64) {
	e := mustGet(marketID)
	if now() < e.LiquidationsFrom {
		panic(errLiquidationGrace)
	}
	liquidator := cur.Previous().Address()
	res := e.M.Liquidate(now(), borrower, amount, e.Oracle.priceForLiquidation())
	pull(cur, e.LoanToken, liquidator, res.Repaid, &e.LoanCash)
	push(cur, e.CollateralToken, liquidator, res.Seized, &e.CollateralCash)
	chain.Emit("Liquidate", "market", key(marketID), "borrower", borrower.String(),
		"liquidator", liquidator.String(), "repaid", fmtInt(res.Repaid),
		"seized", fmtInt(res.Seized), "bad_debt", fmtInt(res.BadDebt))
}

// Accrue brings a market's fees up to date. Anyone may call it; every
// other action accrues on its own, so this only matters for fresh views.
func Accrue(cur realm, marketID uint64) {
	mustGet(marketID).M.Accrue(now())
}
