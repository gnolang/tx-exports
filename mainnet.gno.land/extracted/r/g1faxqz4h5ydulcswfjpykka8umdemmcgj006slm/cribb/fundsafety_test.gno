package cribb

import (
	"testing"
)

const (
	modeStale = iota
	modeTripped
	modePaused
	modePausedAndStale
	modeQuorumLost
)

func breakMarket(t *testing.T, w *world, id uint64, mode int) {
	switch mode {
	case modeStale:
		w.height += 1001
	case modeTripped:
		// Two of three reporters (quorum 2) push a price far outside the 20% band.
		w.e.submitPrice(w.env(tR1), id, p0*3)
		w.e.submitPrice(w.env(tR2), id, p0*3)
		ms, _ := w.e.getMarket(id)
		wantTrue(t, "breaker tripped", ms.OracleTripped)
	case modePaused:
		wantOK(t, "pause", w.e.setPaused(w.env(tAdmin), id, true))
	case modePausedAndStale:
		wantOK(t, "pause", w.e.setPaused(w.env(tAdmin), id, true))
		w.height += 1001
	case modeQuorumLost:
		for _, r := range []address{tR1, tR2, tR3} {
			wantOK(t, "remove reporter", w.e.removeReporter(w.env(tAdmin), r))
		}
	}
}

func TestDebtFreeCollateralExitNeverNeedsOracleOrUnpausedMarket(t *testing.T) {
	modes := []int{modeStale, modeTripped, modePaused, modePausedAndStale, modeQuorumLost}
	// What a position that DOES carry debt must still hit in the same condition.
	debtorWant := []error{ErrOracleStale, ErrOracleUnavailable, ErrMarketPaused, ErrMarketPaused, ErrOracleQuorum}

	for i, mode := range modes {
		w, id := fullSetup()
		tok := w.toks[pathA]
		w.borrowMax(id) // tBorrow now owes 1.4e8 ugnot
		w.deposit(pathA, id, tBorrow2, 5_000_000) // tBorrow2 has collateral and NO debt
		breakMarket(t, w, id, mode)

		// The debtor is still gated by the price and the pause: unchanged safety.
		before := w.view(id, tBorrow, tBorrow2, tLiq)
		wantErr(t, "debtor stays gated", w.e.withdrawCollateral(w.env(tBorrow), id, 1), debtorWant[i])
		wantTrue(t, "gate changed nothing", w.view(id, tBorrow, tBorrow2, tLiq) == before)

		// The debt-free depositor can leave: partially, then completely.
		wantOK(t, "partial exit without debt", w.e.withdrawCollateral(w.env(tBorrow2), id, 2_000_000))
		wantU(t, "position after partial exit", w.e.getPos(id, tBorrow2).CollateralAmount, 3_000_000)
		wantOK(t, "full exit without debt", w.e.withdrawCollateral(w.env(tBorrow2), id, 3_000_000))
		wantU(t, "position removed", w.e.getPos(id, tBorrow2).CollateralAmount, 0)
		wantU(t, "all tokens returned", tok.bal[tBorrow2], 5_000_000)
		wantU(t, "market collateral is the debtor's only", w.e.getPos(id, tBorrow).CollateralAmount, 100_000_000)
		checkAll(t, w)
	}
}

func TestExitAfterRepayWhileMarketPausedAndOracleStale(t *testing.T) {
	w, id := fullSetup()
	tok := w.toks[pathA]
	w.borrowMax(id)
	breakMarket(t, w, id, modePausedAndStale)

	// Repay never needs the oracle or an unpaused market.
	_, err := w.repay(tBorrow, id, 140_000_000+50_000_000) // overpay; the surplus is refunded
	wantOK(t, "repay in a broken market", err)
	wantU(t, "debt cleared", w.e.getPos(id, tBorrow).BorrowShares, 0)

	// With the debt gone the borrower can take everything back.
	wantOK(t, "exit after repay", w.e.withdrawCollateral(w.env(tBorrow), id, 100_000_000))
	wantU(t, "collateral returned", tok.bal[tBorrow], 100_000_000)
	wantU(t, "realm holds no collateral", tok.bal[tSelf], 0)
	checkAll(t, w)
}

func TestDebtFreeExitInMarketThatNeverHadAPrice(t *testing.T) {
	w := newWorld()
	w.addReporters()
	id := w.newMarket(pathA, tCfg(), 2) // no price was ever submitted
	tok := w.toks[pathA]
	w.deposit(pathA, id, tBorrow, 1_000_000)
	_, err := w.e.borrow(w.env(tBorrow), id, 1_000, maxU64)
	wantErr(t, "borrowing needs a price", err, ErrOracleUnavailable)
	wantOK(t, "exit without any price", w.e.withdrawCollateral(w.env(tBorrow), id, 1_000_000))
	wantU(t, "tokens returned", tok.bal[tBorrow], 1_000_000)
	checkAll(t, w)
}

func TestFailedCollateralTransferDuringBadDebtLiquidationLeavesNoResidue(t *testing.T) {
	w, id := fullSetup()
	tok := w.toks[pathA]
	w.borrowMax(id)
	w.price(id, 1_600_000_000_000)
	w.price(id, 1_280_000_000_000)
	w.price(id, 1_024_000_000_000)
	_, _, err := w.liquidate(tLiq, id, tBorrow, 1_000_000_000, 0)
	wantOK(t, "first liquidation", err)

	// The second liquidation would seize ALL remaining collateral and write off the rest.
	before := w.view(id, tBorrow, tLender, tLiq)
	cashBefore := w.bank.balance
	ms, _ := w.e.getMarket(id)
	wantU(t, "no bad debt yet", ms.BadDebtAssets, 0)

	tok.failTransfer = true
	_, _, err = w.liquidate(tLiq, id, tBorrow, 1_000_000_000, 0)
	wantErr(t, "transfer fails", err, ErrTokenTransferFailed)
	wantTrue(t, "engine state identical to before", w.view(id, tBorrow, tLender, tLiq) == before)
	ms, _ = w.e.getMarket(id)
	wantU(t, "still no bad debt recorded", ms.BadDebtAssets, 0)
	wantTrue(t, "borrower still owes", w.e.getPos(id, tBorrow).BorrowShares > 0)
	wantU(t, "native balance unchanged", w.bank.balance, cashBefore)
	checkAll(t, w)

	// Retry: identical outcome to a market where the failure never happened.
	tok.failTransfer = false
	r, s, err := w.liquidate(tLiq, id, tBorrow, 1_000_000_000, 0)
	wantOK(t, "retry succeeds", err)
	wantU(t, "repaid (limited by remaining collateral value)", r, 27_523_809)
	wantU(t, "seized (all remaining collateral)", s, 28_222_657)
	ms, _ = w.e.getMarket(id)
	wantU(t, "bad debt recorded exactly once", ms.BadDebtAssets, 42_476_191)
	checkAll(t, w)
}

func TestFailedCollateralDepositCreditsNothingAndReleasesTheLock(t *testing.T) {
	w, id := fullSetup()
	tok := w.toks[pathA]
	w.fundToken(pathA, tBorrow2, 1_000_000)
	before := w.view(id, tBorrow, tBorrow2, tLiq)

	tok.failTransferFrom = true
	wantErr(t, "refused", w.e.depositCollateral(w.env(tBorrow2), id, 1_000_000), ErrTokenTransferFailed)
	wantTrue(t, "nothing credited (refused)", w.view(id, tBorrow, tBorrow2, tLiq) == before)
	checkAll(t, w) // also asserts the reentrancy lock is released
	tok.failTransferFrom = false

	tok.feeBps = 100 // the receiver gets 1% less than requested
	wantErr(t, "fee-on-transfer", w.e.depositCollateral(w.env(tBorrow2), id, 1_000_000), ErrTokenDeltaMismatch)
	wantTrue(t, "nothing credited (fee)", w.view(id, tBorrow, tBorrow2, tLiq) == before)
	tok.feeBps = 0
	// On chain the whole transaction reverts, including the token movement. Emulate that for the fake.
	tok.bal[tSelf] = 100_000_000
	tok.bal[tBorrow2] = 1_000_000
	tok.allow[tBorrow2] = 1_000_000
	checkAll(t, w)

	wantOK(t, "a clean deposit still works", w.e.depositCollateral(w.env(tBorrow2), id, 1_000_000))
	wantU(t, "credited exactly once", w.e.getPos(id, tBorrow2).CollateralAmount, 1_000_000)
	checkAll(t, w)
}