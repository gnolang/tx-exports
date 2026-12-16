package imara

import "chain"

func Liquidate(cur realm, who address) {
	noSend(cur)
	price := requirePrice()
	t := ownedTrove(who)
	if icr(t.Collateral, t.Debt, price) >= MCRBps {
		panic(ErrNotLiquidatable)
	}
	if spTotal < t.Debt && troves.Size() == 1 {
		panic(ErrSPInsufficient)
	}
	liquidateTrove(cur, who, cur.Previous().Address())
}

func liquidateTrove(cur realm, who, liquidator address) {
	t := ownedTrove(who)
	bonus := mulDiv(t.Collateral, LiquidatorBonusBps, 10000)
	offset := t.Debt
	if offset > spTotal {
		offset = spTotal
	}
	spColl := mulDiv(t.Collateral-bonus, offset, t.Debt)
	putTrove(who, Trove{})
	if offset > 0 {
		offsetSP(offset, spColl)
	}
	redistribute(t.Collateral-bonus-spColl, t.Debt-offset)
	totalStakesSnapshot, totalCollateralSnapshot = totalStakes, totalCollateral
	moveIMD(reserveAddress, liquidator, LiquidationReserve)
	chain.Emit("trove_liquidate", "owner", string(who), "liquidator", string(liquidator), "debt_offset", u(offset), "sp_collateral", u(spColl), "debt_redistributed", u(t.Debt-offset), "bonus_ugnot", u(bonus), "reserve_paid", u(LiquidationReserve))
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
		if icr(t.Collateral, t.Debt, price) >= MCRBps {
			break
		}
		if spTotal < t.Debt && troves.Size() == 1 {
			break
		}
		liquidateTrove(cur, who, cur.Previous().Address())
		count++
	}
	if count == 0 {
		panic(ErrNotLiquidatable)
	}
	return count
}
