package imara

import "chain"

func Liquidate(cur realm, who address) {
	noSend(cur)
	price := requirePrice()
	t := ownedTrove(who)
	if icr(t.Collateral, t.Debt, price) >= mcrBps {
		panic(ErrNotLiquidatable)
	}
	if spTotal < t.Debt && troves.Size() == 1 {
		panic(ErrSPInsufficient)
	}
	liquidateTrove(cur, who, cur.Previous().Address(), price)
	observe(price)
}

// seizedCollateral is the GNOT worth debt plus penaltyBps, valued at the lower
// of the published and the posters' price (so the takers never get less than
// promised when the market has already fallen further), capped at what is
// available.
func seizedCollateral(available, debt, price, penaltyBps uint64) uint64 {
	if debt == 0 {
		return 0
	}
	if low, ok := lowerPrice(); ok && low < price {
		price = low
	}
	want := mulDivUp(mulDivUp(debt, 10000+penaltyBps, 10000), 100000000, price)
	if want > available {
		return available
	}
	return want
}

// redistributionPenaltyBps is the cut for debt shared out to other loans: the
// minimum ratio less 100%, so it follows the council's minimum ratio setting.
func redistributionPenaltyBps() uint64 {
	if mcrBps <= 10000 {
		return 0
	}
	return mcrBps - 10000
}

func liquidateTrove(cur realm, who, liquidator address, price uint64) {
	t := ownedTrove(who)
	bonus := mulDiv(t.Collateral, LiquidatorBonusBps, 10000)
	offset := t.Debt
	if offset > spTotal {
		offset = spTotal
	}
	// Liquity v2 style (Kene, 29 Dec 2026). The part of the debt the pool pays
	// off takes GNOT worth that debt plus LiquidationPenaltyBps (10%). The part
	// shared out to other loans takes GNOT worth that debt plus the minimum ratio
	// less 100% (75% at a 175% minimum), the same rule Liquity v2 uses (10% at
	// its 110% minimum, 20% at 120%): each shared slice then arrives at least as
	// well backed as the minimum, so it cannot drag the loans taking it on below
	// the line and start a chain of closures. The borrower gets back the rest.
	avail := t.Collateral - bonus
	spAvail := mulDiv(avail, offset, t.Debt)
	spColl := seizedCollateral(spAvail, offset, price, LiquidationPenaltyBps)
	redistColl := seizedCollateral(avail-spAvail, t.Debt-offset, price, redistributionPenaltyBps())
	refund := avail - spColl - redistColl
	putTrove(who, Trove{})
	if refund > 0 {
		surplusBalances.Set(string(who), add(SurplusOf(who), refund))
		totalSurplus = add(totalSurplus, refund)
	}
	if offset > 0 {
		offsetSP(cur, offset, spColl)
	}
	redistribute(redistColl, t.Debt-offset)
	totalStakesSnapshot, totalCollateralSnapshot = totalStakes, totalCollateral
	moveIMD(cur, reserveAddress, liquidator, LiquidationReserve)
	chain.Emit("trove_liquidate", "owner", string(who), "liquidator", string(liquidator), "debt_offset", u(offset), "sp_collateral", u(spColl), "debt_redistributed", u(t.Debt-offset), "bonus_ugnot", u(bonus), "refund_ugnot", u(refund), "reserve_paid", u(LiquidationReserve))
	sendGNOT(cur, liquidator, bonus)
}

func LiquidateBatch(cur realm, n int) int {
	noSend(cur)
	price := requirePrice()
	if n <= 0 {
		panic(ErrAmountZero)
	}
	if n > MaxLiquidationsPerCall {
		n = MaxLiquidationsPerCall
	}
	count := 0
	for i := 0; i < n && troveIndex.Size() > 0; i++ {
		_, value := troveIndex.GetByIndex(0)
		who := value.(address)
		t := GetTrove(who)
		if icr(t.Collateral, t.Debt, price) >= mcrBps {
			break
		}
		if spTotal < t.Debt && troves.Size() == 1 {
			break
		}
		liquidateTrove(cur, who, cur.Previous().Address(), price)
		count++
	}
	if count == 0 {
		panic(ErrNotLiquidatable)
	}
	observe(price)
	return count
}
