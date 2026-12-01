package bank

// The borrowing side: GNOT in as collateral, WUSD out as debt, and the
// permissionless liquidation engine that keeps the pool solvent.
//
// Frozen-feed split (ledger O25, generalizing demo/vault v1):
//   - Borrow, RemoveCollateral, Liquidate PRICE the collateral, so they
//     refuse while the feed is frozen (mustFeedAnswering, check-then-call).
//   - Repay and AddCollateral never price anything: repaying debt and adding
//     collateral both REDUCE risk, so they stay open in every state. The
//     feed is never a hostage-taker.
//
// Debt accounting uses a global index (totalBorrowed / totalBorrowShares),
// the pattern ale_lend runs live on Onyx: interest accrued into
// totalBorrowed grows every borrower's debt proportionally with no per-user
// loop. Burns are two-step (amount -> whole shares -> exact debt) so the
// index never drifts: what the pool receives always equals what the debt
// drops by, to the unit.

import (
	"strconv"

	"chain"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/lendmath/v0"
)

// AddCollateral locks the ugnot attached to the call (-send) into the
// caller's vault. The sent coins are the ONLY input (ale_lend's proven
// pattern): no amount parameter to disagree with the send, no mismatch
// reverts burning fees. Adding collateral can never make a position less
// safe, so this stays open while the feed is frozen.
func AddCollateral(cur realm) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("bank: AddCollateral requires a direct user call")
	}
	amount := sentUGNOT()
	accrue()

	who := caller.Address()
	v := mustVault(who)
	newCollateral := v.collateralUgnot + amount
	lendmath.MustValidCollateral(newCollateral)
	if totalCollateralUgnot+amount > lendmath.MaxTotalCollateralUgnot {
		panic("bank: the system-wide GNOT collateral cap is reached")
	}

	v.collateralUgnot = newCollateral
	totalCollateralUgnot += amount

	chain.Emit(
		CollateralAddedEvent,
		"who", who.String(),
		"added_ugnot", strconv.FormatInt(amount, 10),
		"vault_ugnot", strconv.FormatInt(newCollateral, 10),
		"total_ugnot", strconv.FormatInt(totalCollateralUgnot, 10),
	)
}

// RemoveCollateral unlocks GNOT back to the caller. REFUSES while the feed
// is frozen: it prices the remaining collateral, and a withdrawal that
// cannot be priced is a withdrawal that could empty the backing of a live
// debt. With debt outstanding, the position must stay within the 70% LTV
// limit AFTER removal - not merely above the liquidation line - so a
// removal can never walk a position to the edge on purpose.
//
// The LTV check reuses lendmath.MaxAdditionalBorrowMicroWUSD with zero
// existing debt: that returns exactly the 70%-of-value limit (clamped to
// MaxPoolTotalMicro, which cannot misjudge because a real debt is itself a
// validated total <= the same clamp).
func RemoveCollateral(cur realm, amountUgnot int64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("bank: RemoveCollateral requires a direct user call")
	}
	if amountUgnot <= 0 {
		panic("bank: removal amount must be positive")
	}
	refuseSentCoins("RemoveCollateral")
	mustFeedAnswering("collateral removal")
	accrue()
	price := gnotPrice()

	who := caller.Address()
	v := getVault(who)
	if v == nil || amountUgnot > v.collateralUgnot {
		held := int64(0)
		if v != nil {
			held = v.collateralUgnot
		}
		panic("bank: not enough locked collateral (vault holds " +
			strconv.FormatInt(held, 10) + " ugnot)")
	}

	remaining := v.collateralUgnot - amountUgnot
	if debt := debtOf(who); debt > 0 {
		limit := lendmath.MaxAdditionalBorrowMicroWUSD(remaining, price, 0)
		if debt > limit {
			panic("bank: removal would push the position over the 70% borrow limit - repay some debt first")
		}
	}

	v.collateralUgnot = remaining
	totalCollateralUgnot -= amountUgnot
	sendGnot(cur, who, amountUgnot)

	chain.Emit(
		CollateralPulledEvent,
		"who", who.String(),
		"removed_ugnot", strconv.FormatInt(amountUgnot, 10),
		"vault_ugnot", strconv.FormatInt(remaining, 10),
		"total_ugnot", strconv.FormatInt(totalCollateralUgnot, 10),
	)
}

// Borrow draws WUSD out of the supplied pool against the caller's GNOT
// collateral, at the live oracle median. REFUSES while the feed is frozen:
// no price, no dollars - this is the entry point the whole oracle exists to
// guard. Three independent ceilings must all pass: the vault's 70% LTV
// headroom (lendmath), the pool's physical WUSD liquidity (poolCash - the
// bank lends only dollars savers actually supplied, O26), and the
// system-wide debt cap (lendmath.MustValidTotal).
func Borrow(cur realm, amountMicroWUSD int64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("bank: Borrow requires a direct user call")
	}
	refuseSentCoins("Borrow")
	lendmath.MustValidAmount(amountMicroWUSD)
	mustFeedAnswering("borrowing")
	accrue()
	price := gnotPrice()

	who := caller.Address()
	v := getVault(who)
	if v == nil || v.collateralUgnot <= 0 {
		panic("bank: no collateral - lock GNOT with AddCollateral first")
	}
	debt := debtOf(who)
	headroom := lendmath.MaxAdditionalBorrowMicroWUSD(v.collateralUgnot, price, debt)
	if amountMicroWUSD > headroom {
		panic("bank: borrow exceeds the 70% LTV limit (headroom right now: " +
			strconv.FormatInt(headroom, 10) + " micro-WUSD)")
	}
	if amountMicroWUSD > poolCash() {
		panic("bank: the pool holds " + strconv.FormatInt(poolCash(), 10) +
			" micro-WUSD of liquidity - borrow less, or wait for deposits/repayments")
	}
	newTotalBorrowed := totalBorrowed + amountMicroWUSD
	lendmath.MustValidTotal(newTotalBorrowed)

	// Debt-index shares. Genesis (no debt outstanding) mints 1:1; after
	// that a borrow buys shares at the current index price, so the new
	// debt is exactly the drawn amount. Overflow: amount*totalBorrowShares
	// <= 1e9 * 2e9 = 2e18 < 9.22e18.
	newShares := amountMicroWUSD
	if totalBorrowShares > 0 {
		newShares = amountMicroWUSD * totalBorrowShares / totalBorrowed
	}
	if newShares <= 0 {
		panic("bank: borrow is too small to register any debt shares")
	}

	totalBorrowed = newTotalBorrowed
	totalBorrowShares += newShares
	v.borrowShares += newShares
	moveWUSD(poolAddr, who, amountMicroWUSD)

	chain.Emit(
		BorrowEvent,
		"borrower", who.String(),
		"amount_micro_wusd", strconv.FormatInt(amountMicroWUSD, 10),
		"debt_shares", strconv.FormatInt(newShares, 10),
		"price_micro_usd", strconv.FormatInt(price, 10),
		"total_borrowed", strconv.FormatInt(totalBorrowed, 10),
	)
}

// Repay moves WUSD from the caller back into the pool and burns debt-index
// shares. ALWAYS open - repaying is an exit, and an exit that only reduces
// risk needs no price. Overpayment is never taken: the full-repay branch
// moves exactly the owed debt (not the requested amount), and the partial
// branch moves exactly the debt the burned shares extinguish - the caller
// keeps every unit of difference, so no refund dance and no rounding dust
// exists on this path.
func Repay(cur realm, amountMicroWUSD int64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("bank: Repay requires a direct user call")
	}
	refuseSentCoins("Repay")
	lendmath.MustValidAmount(amountMicroWUSD)
	accrue()

	who := caller.Address()
	v := getVault(who)
	debt := debtOf(who)
	if v == nil || debt == 0 {
		panic("bank: nothing to repay")
	}

	var repaid int64
	if amountMicroWUSD >= debt {
		// Full repayment: burn every share, extinguish the exact debt.
		repaid = debt
		requireBalance(who, repaid)
		moveWUSD(who, poolAddr, repaid)
		totalBorrowed -= repaid
		totalBorrowShares -= v.borrowShares
		v.borrowShares = 0
	} else {
		// Partial: two-step through whole shares so the index never
		// drifts. debtReduced <= amountMicroWUSD by construction
		// (both steps floor).
		sharesBurned := amountMicroWUSD * totalBorrowShares / totalBorrowed
		if sharesBurned <= 0 {
			panic("bank: repayment too small to burn a whole debt share - repay at least " +
				strconv.FormatInt(totalBorrowed/totalBorrowShares+1, 10) + " micro-WUSD")
		}
		repaid = sharesBurned * totalBorrowed / totalBorrowShares
		requireBalance(who, repaid)
		moveWUSD(who, poolAddr, repaid)
		totalBorrowed -= repaid
		totalBorrowShares -= sharesBurned
		v.borrowShares -= sharesBurned
	}

	chain.Emit(
		RepayEvent,
		"borrower", who.String(),
		"repaid_micro_wusd", strconv.FormatInt(repaid, 10),
		"remaining_debt", strconv.FormatInt(debtOf(who), 10),
		"total_borrowed", strconv.FormatInt(totalBorrowed, 10),
	)
}

// requireBalance gives the honest error before the ledger move, so a failed
// repay says "faucet" instead of a bare transfer error.
func requireBalance(who address, amount int64) {
	if Token.BalanceOf(who) < amount {
		panic("bank: insufficient WUSD balance (" +
			strconv.FormatInt(Token.BalanceOf(who), 10) + " < " +
			strconv.FormatInt(amount, 10) + ") - the faucet mints test dollars")
	}
}

// Liquidate is the permissionless enforcement layer: anyone may repay part
// of an UNDERWATER position's debt and seize collateral worth the repayment
// plus the 10% bonus (O27), valued at the live oracle median.
//
// REFUSES while the feed is frozen, in both directions of fairness: seizing
// collateral at a guessed price could rob a solvent borrower, and paying a
// bonus off a rotten median could rob the pool. The close factor caps one
// call at 50% of the debt. The seize math (lendmath's only ceiling) is
// CLAMPED HERE to the vault's remaining collateral - at extreme prices the
// raw seize can exceed what the vault holds, and the realm, not the math,
// knows the balance. If that clamp ever bites, the pool eats the shortfall
// as disclosed bad debt rather than seizing from anyone else.
//
// Self-liquidation is allowed on purpose: a borrower who repays their own
// underwater debt through this door gets exactly what any liquidator gets,
// and the pool's position is identical. One fewer special case, one fewer
// way to be wrong.
func Liquidate(cur realm, borrower address, repayMicroWUSD int64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("bank: Liquidate requires a direct user call")
	}
	refuseSentCoins("Liquidate")
	lendmath.MustValidAmount(repayMicroWUSD)
	mustFeedAnswering("liquidation")
	accrue()
	price := gnotPrice()

	liquidator := caller.Address()
	v := getVault(borrower)
	debt := debtOf(borrower)
	if v == nil || debt == 0 {
		panic("bank: that address has no open debt")
	}
	if !lendmath.IsLiquidatable(v.collateralUgnot, price, debt) {
		panic("bank: position is healthy - liquidation refused (the bank does not seize solvent collateral)")
	}
	maxRepay := lendmath.MaxRepayableMicroWUSD(debt)
	if repayMicroWUSD > maxRepay {
		panic("bank: close factor - one liquidation repays at most 50% of the debt (" +
			strconv.FormatInt(maxRepay, 10) + " micro-WUSD here)")
	}

	// Two-step burn, same as Repay's partial branch. The defensive clamp
	// cannot trigger while repay <= debt/2, but a liquidation must never
	// burn shares the vault does not have even if everything above held.
	sharesBurned := repayMicroWUSD * totalBorrowShares / totalBorrowed
	if sharesBurned <= 0 {
		panic("bank: repayment too small to burn a whole debt share")
	}
	if sharesBurned > v.borrowShares {
		sharesBurned = v.borrowShares
	}
	debtReduced := sharesBurned * totalBorrowed / totalBorrowShares
	if debtReduced <= 0 {
		panic("bank: repayment extinguishes no debt - repay more")
	}
	requireBalance(liquidator, debtReduced)

	// Seize is computed on the debt ACTUALLY extinguished, then clamped to
	// what the vault actually holds.
	seize := lendmath.SeizeUgnotForRepayMicroWUSD(debtReduced, price)
	if seize > v.collateralUgnot {
		seize = v.collateralUgnot
	}
	if seize <= 0 {
		panic("bank: the vault has no collateral left to seize - repaying it now would be a donation, not a liquidation")
	}

	// Money moves only after every number is final: WUSD in from the
	// liquidator, debt index down, GNOT out to the liquidator.
	moveWUSD(liquidator, poolAddr, debtReduced)
	totalBorrowed -= debtReduced
	totalBorrowShares -= sharesBurned
	v.borrowShares -= sharesBurned

	v.collateralUgnot -= seize
	totalCollateralUgnot -= seize
	sendGnot(cur, liquidator, seize)

	chain.Emit(
		LiquidateEvent,
		"liquidator", liquidator.String(),
		"borrower", borrower.String(),
		"repaid_micro_wusd", strconv.FormatInt(debtReduced, 10),
		"seized_ugnot", strconv.FormatInt(seize, 10),
		"price_micro_usd", strconv.FormatInt(price, 10),
		"remaining_debt", strconv.FormatInt(debtOf(borrower), 10),
		"remaining_collateral", strconv.FormatInt(v.collateralUgnot, 10),
	)
}
