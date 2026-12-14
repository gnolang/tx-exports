package bank

// Liquidation: anyone may repay part of an underwater position and receive
// GNOT worth the repayment plus the 10 percent bonus.
//
// Refused while paused and while the feed is frozen, in both directions of
// fairness: seizing collateral at a guessed price could rob a solvent
// borrower, and paying a bonus off a rotten median could rob the pool.
//
// One call repays at most the close factor (50 percent of the debt) and at
// most the amount whose bonus the collateral covers. If the seizure leaves
// less than the 1 GNOT minimum position, that dust goes to the reserve and
// the position is closed. Any debt left with no collateral is written off as
// bad debt, and the reserve burns what WUSD it holds to absorb it; whatever
// remains stays disclosed in badDebt.
//
// Self-liquidation is allowed on purpose: the borrower bears the loss either
// way, and the pool's result is identical.

import (
	"strconv"

	"chain"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/cdpmath/v0"
)

// Liquidate repays part of `borrower`'s debt and sends the liquidator GNOT.
func Liquidate(cur realm, borrower address, repayMicroWUSD int64) {
	who := requireUserCall(cur, "Liquidate")
	refuseSentCoins("Liquidate")
	if pausedFlag {
		panic("bank v2: Liquidate refused while the bank is paused")
	}
	if repayMicroWUSD <= 0 {
		panic("bank v2: Liquidate amount must be positive")
	}
	mustFeedAnswering("liquidation")
	price := gnotPrice()

	p := getPosition(borrower)
	if p == nil || p.debt() == 0 {
		panic("bank v2: that address has no open debt")
	}
	debt := p.debt()
	if !cdpmath.IsLiquidatable(p.collateralUgnot, price, debt) {
		panic("bank v2: position is healthy - liquidation refused (the bank does not seize solvent collateral)")
	}

	maxRepay := cdpmath.MaxRepayableMicroWUSD(debt)
	if capCollateral := cdpmath.MaxRepayForCollateralMicroWUSD(p.collateralUgnot, price); capCollateral < maxRepay {
		maxRepay = capCollateral
	}
	if repayMicroWUSD > maxRepay {
		panic("bank v2: liquidation cap - one call repays at most " +
			strconv.FormatInt(maxRepay, 10) + " micro-WUSD here")
	}

	seize := cdpmath.SeizeUgnotForRepayMicroWUSD(repayMicroWUSD, price)
	if seize <= 0 {
		panic("bank v2: repayment too small to seize any collateral")
	}
	if seize > p.collateralUgnot {
		seize = p.collateralUgnot
	}

	// A position below 1 GNOT is not a legal position. Send the dust to the
	// reserve rather than to the liquidator, so the payout stays exact.
	remaining := p.collateralUgnot - seize
	var dustToReserve int64
	if remaining > 0 && remaining < cdpmath.MinCollateralUgnot {
		dustToReserve = remaining
		remaining = 0
	}

	checkErr(ledger.Burn(who, repayMicroWUSD))
	reduceDebt(p, repayMicroWUSD)
	p.collateralUgnot = remaining
	totalDebtMicroWUSD -= repayMicroWUSD
	totalCollateralUgnot -= seize + dustToReserve
	reserveGnotUgnot += dustToReserve
	sendGNOT(cur, who, seize)

	// No collateral left and debt remains: the rest is uncollectible.
	var writtenOff, absorbed int64
	if p.collateralUgnot == 0 && p.debt() > 0 {
		writtenOff = p.debt()
		totalDebtMicroWUSD -= writtenOff
		badDebtMicroWUSD += writtenOff
		p.debtPrincipalMicroWUSD = 0
		p.debtFeeMicroWUSD = 0

		if reserveWusdMicro > 0 {
			absorbed = reserveWusdMicro
			if absorbed > badDebtMicroWUSD {
				absorbed = badDebtMicroWUSD
			}
			checkErr(ledger.Burn(poolAddr, absorbed))
			reserveWusdMicro -= absorbed
			badDebtMicroWUSD -= absorbed
		}

		chain.Emit(
			BadDebtEvent,
			"borrower", borrower.String(),
			"written_off_micro_wusd", strconv.FormatInt(writtenOff, 10),
			"absorbed_from_reserve_micro_wusd", strconv.FormatInt(absorbed, 10),
			"uncovered_micro_wusd", strconv.FormatInt(badDebtMicroWUSD, 10),
		)
	}
	setPosition(borrower, p)

	chain.Emit(
		LiquidateEvent,
		"liquidator", who.String(),
		"borrower", borrower.String(),
		"repaid_micro_wusd", strconv.FormatInt(repayMicroWUSD, 10),
		"seized_ugnot", strconv.FormatInt(seize, 10),
		"dust_to_reserve_ugnot", strconv.FormatInt(dustToReserve, 10),
		"price_micro_usd", strconv.FormatInt(price, 10),
		"remaining_debt_micro_wusd", strconv.FormatInt(p.debt(), 10),
		"remaining_collateral_ugnot", strconv.FormatInt(p.collateralUgnot, 10),
	)
}
