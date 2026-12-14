package bank

// The user entry points. Each one takes an explicit caller check, then the
// guards that belong to it; all arithmetic is cdpmath's.
//
// Gate map (spec section 8):
//   - Mint, RemoveCollateral: fresh price and not paused.
//   - RepayWithGNOT: fresh price; allowed while paused (an exit).
//   - Repay: always open, price-free.
//   - AddCollateral: always open, price-free, allowed while paused.
//
// Every call takes exactly one coin type or none. A mistaken attachment
// reverts instead of becoming an orphaned donation.

import (
	"strconv"

	"chain"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/cdpmath/v0"
)

// requireUserCall returns the signing user or refuses. A realm must never be
// able to pass its own user's identity along (confused deputy).
func requireUserCall(cur realm, op string) address {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("bank v2: " + op + " requires a direct user call")
	}
	return caller.Address()
}

// reduceDebt applies a repayment to the position, fee first, then principal.
// Full repayment zeroes both. The caller owns the global counters.
func reduceDebt(p *position, amount int64) {
	if amount >= p.debt() {
		p.debtFeeMicroWUSD = 0
		p.debtPrincipalMicroWUSD = 0
		return
	}
	if amount <= p.debtFeeMicroWUSD {
		p.debtFeeMicroWUSD -= amount
		return
	}
	rest := amount - p.debtFeeMicroWUSD
	p.debtFeeMicroWUSD = 0
	p.debtPrincipalMicroWUSD -= rest
}

// Mint locks the attached GNOT and mints WUSD against it.
//
// The 1 percent fee is part of the debt from the start and is minted to the
// savings pool and reserve by the split. The position must stay at or above
// 200 percent after the fee, inside the per-position cap and inside the
// system debt ceiling. Requires a fresh price and an unpaused bank.
func Mint(cur realm, amountMicroWUSD int64) {
	who := requireUserCall(cur, "Mint")
	if pausedFlag {
		panic("bank v2: Mint refused while the bank is paused")
	}
	cdpmath.MustValidAmount(amountMicroWUSD)
	sent := sentUGNOT()
	mustFeedAnswering("mint")
	price := gnotPrice()

	existingDebt := int64(0)
	existingCollateral := int64(0)
	if p := getPosition(who); p != nil {
		existingDebt = p.debt()
		existingCollateral = p.collateralUgnot
	}

	newCollateral := existingCollateral + sent
	cdpmath.MustValidCollateral(newCollateral)

	fee := cdpmath.MintingFeeMicroWUSD(amountMicroWUSD)
	addedDebt := amountMicroWUSD + fee
	newDebt := existingDebt + addedDebt
	if newDebt > cdpmath.PerUserDebtCapMicroWUSD {
		panic("bank v2: per-position cap - total debt would be " +
			strconv.FormatInt(newDebt, 10) + " micro-WUSD, cap is " +
			strconv.FormatInt(cdpmath.PerUserDebtCapMicroWUSD, 10))
	}
	// Only this call's principal plus fee is new system debt. existingDebt is
	// already included in totalDebtMicroWUSD and must not be counted twice.
	if totalDebtMicroWUSD > cdpmath.DebtCeilingMicroWUSD-addedDebt {
		panic("bank v2: system debt ceiling reached (" +
			strconv.FormatInt(cdpmath.DebtCeilingMicroWUSD, 10) + " micro-WUSD)")
	}

	maxMint := cdpmath.MaxMintMicroWUSD(newCollateral, price, existingDebt)
	if amountMicroWUSD > maxMint {
		panic("bank v2: mint refused - the position would fall below 200 percent (at most " +
			strconv.FormatInt(maxMint, 10) + " micro-WUSD here)")
	}

	// The attached GNOT is already in custody; book it.
	p := mustPosition(who)
	p.collateralUgnot = newCollateral
	p.debtPrincipalMicroWUSD += amountMicroWUSD
	p.debtFeeMicroWUSD += fee
	setPosition(who, p)

	poolCut, reserveCut := cdpmath.SplitFeeMicroWUSD(fee, poolWusdMicro, totalShares)
	checkErr(ledger.Mint(who, amountMicroWUSD))
	checkErr(ledger.Mint(poolAddr, poolCut))
	checkErr(ledger.Mint(poolAddr, reserveCut))

	totalCollateralUgnot += sent
	totalDebtMicroWUSD += addedDebt
	poolWusdMicro += poolCut
	reserveWusdMicro += reserveCut

	chain.Emit(
		MintEvent,
		"minter", who.String(),
		"collateral_ugnot", strconv.FormatInt(sent, 10),
		"minted_micro_wusd", strconv.FormatInt(amountMicroWUSD, 10),
		"fee_micro_wusd", strconv.FormatInt(fee, 10),
		"debt_micro_wusd", strconv.FormatInt(p.debt(), 10),
		"price_micro_usd", strconv.FormatInt(price, 10),
	)
}

// Repay burns the caller's WUSD against their debt. It is always open: it
// needs no price, and an exit that only reduces risk must never wait.
// An overpayment is never taken: the call repays exactly the debt.
func Repay(cur realm, amountMicroWUSD int64) {
	who := requireUserCall(cur, "Repay")
	refuseSentCoins("Repay")
	if amountMicroWUSD <= 0 {
		panic("bank v2: Repay amount must be positive")
	}
	p := getPosition(who)
	if p == nil || p.debt() == 0 {
		panic("bank v2: nothing to repay")
	}
	repaid := amountMicroWUSD
	if repaid > p.debt() {
		repaid = p.debt()
	}
	checkErr(ledger.Burn(who, repaid))
	reduceDebt(p, repaid)
	totalDebtMicroWUSD -= repaid
	setPosition(who, p)

	chain.Emit(
		RepayEvent,
		"borrower", who.String(),
		"repaid_micro_wusd", strconv.FormatInt(repaid, 10),
		"remaining_debt_micro_wusd", strconv.FormatInt(p.debt(), 10),
		"total_debt_micro_wusd", strconv.FormatInt(totalDebtMicroWUSD, 10),
	)
}

// AddCollateral locks the attached GNOT on an existing or new position. It is
// always open: it adds no risk, so neither the pause nor the feed can block it.
func AddCollateral(cur realm) {
	who := requireUserCall(cur, "AddCollateral")
	sent := sentUGNOT()

	existing := int64(0)
	if p := getPosition(who); p != nil {
		existing = p.collateralUgnot
	}
	newCollateral := existing + sent
	cdpmath.MustValidCollateral(newCollateral)

	p := mustPosition(who)
	p.collateralUgnot = newCollateral
	setPosition(who, p)
	totalCollateralUgnot += sent

	chain.Emit(
		CollateralAddedEvent,
		"owner", who.String(),
		"added_ugnot", strconv.FormatInt(sent, 10),
		"collateral_ugnot", strconv.FormatInt(newCollateral, 10),
	)
}

// RemoveCollateral returns GNOT to the caller only if the position stays at
// or above 200 percent. Refused while paused and while the feed is frozen:
// it changes the risk of a position, so it needs a price the bank trusts.
func RemoveCollateral(cur realm, amountUgnot int64) {
	who := requireUserCall(cur, "RemoveCollateral")
	refuseSentCoins("RemoveCollateral")
	if pausedFlag {
		panic("bank v2: RemoveCollateral refused while the bank is paused")
	}
	if amountUgnot <= 0 {
		panic("bank v2: RemoveCollateral amount must be positive")
	}
	p := getPosition(who)
	if p == nil || p.collateralUgnot == 0 {
		panic("bank v2: no collateral to remove")
	}
	if amountUgnot > p.collateralUgnot {
		panic("bank v2: cannot remove more collateral than the position holds")
	}
	mustFeedAnswering("collateral removal")
	price := gnotPrice()

	remaining := p.collateralUgnot - amountUgnot
	cdpmath.MustValidCollateral(remaining)
	if debt := p.debt(); debt > 0 {
		limitDebt := cdpmath.CollateralValueMicroUSD(remaining, price) / 2
		if debt > limitDebt {
			panic("bank v2: removal refused - the position would fall below 200 percent")
		}
	}

	p.collateralUgnot = remaining
	setPosition(who, p)
	totalCollateralUgnot -= amountUgnot
	sendGNOT(cur, who, amountUgnot)

	chain.Emit(
		CollateralRemovedEvent,
		"owner", who.String(),
		"removed_ugnot", strconv.FormatInt(amountUgnot, 10),
		"collateral_ugnot", strconv.FormatInt(remaining, 10),
	)
}

// RepayWithGNOT repays debt with attached GNOT. The GNOT is valued at a fresh
// price, capped at the debt, and kept by the reserve; the matching WUSD is
// burned from the reserve. Any GNOT above the value of the full debt is
// refunded. This is the liquidity path: it needs a price, so it refuses while
// the feed is frozen, though WUSD repay stays open.
func RepayWithGNOT(cur realm) {
	who := requireUserCall(cur, "RepayWithGNOT")
	sent := sentUGNOT()
	mustFeedAnswering("GNOT repayment")
	price := gnotPrice()

	p := getPosition(who)
	if p == nil || p.debt() == 0 {
		panic("bank v2: nothing to repay")
	}
	debt := p.debt()
	value := cdpmath.CollateralValueMicroUSD(sent, price)

	repaid := value
	var refund int64
	if value >= debt {
		repaid = debt
		need := cdpmath.GnotForWusdCeil(debt, price)
		if need < sent {
			refund = sent - need
		}
	}
	if repaid <= 0 {
		panic("bank v2: the attached GNOT is worth less than 1 micro-WUSD")
	}
	if repaid > reserveWusdMicro {
		panic("bank v2: the reserve holds " + strconv.FormatInt(reserveWusdMicro, 10) +
			" micro-WUSD, this repayment needs " + strconv.FormatInt(repaid, 10) +
			" - repay with WUSD instead")
	}

	checkErr(ledger.Burn(poolAddr, repaid))
	reserveWusdMicro -= repaid
	reduceDebt(p, repaid)
	totalDebtMicroWUSD -= repaid
	reserveGnotUgnot += sent - refund
	setPosition(who, p)
	if refund > 0 {
		sendGNOT(cur, who, refund)
	}

	chain.Emit(
		RepayGnotEvent,
		"borrower", who.String(),
		"sent_ugnot", strconv.FormatInt(sent, 10),
		"value_micro_usd", strconv.FormatInt(value, 10),
		"repaid_micro_wusd", strconv.FormatInt(repaid, 10),
		"refund_ugnot", strconv.FormatInt(refund, 10),
		"remaining_debt_micro_wusd", strconv.FormatInt(p.debt(), 10),
	)
}
