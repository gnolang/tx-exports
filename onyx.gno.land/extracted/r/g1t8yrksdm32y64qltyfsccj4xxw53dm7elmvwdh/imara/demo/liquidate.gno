package demo

import "chain"

func Liquidate(cur realm, who address) {
	noSend(cur)
	price := requirePrice()
	t := ownedTrove(who)
	if icr(t.Collateral, t.Debt, price) >= MCRBps {
		panic(ErrNotLiquidatable)
	}
	if spTotal < t.Debt {
		panic(ErrSPInsufficient)
	}
	liquidateTrove(cur, who, cur.Previous().Address())
}

func liquidateTrove(cur realm, who, liquidator address) {
	t := ownedTrove(who)
	bonus := mulDiv(t.Collateral, LiquidatorBonusBps, 10000)
	offsetSP(t.Debt, t.Collateral-bonus)
	putTrove(who, Trove{})
	moveIMD(reserveAddress, liquidator, LiquidationReserve)
	chain.Emit("trove_liquidate", "owner", string(who), "liquidator", string(liquidator), "debt_offset", u(t.Debt), "sp_collateral", u(t.Collateral-bonus), "bonus_ugnot", u(bonus), "reserve_paid", u(LiquidationReserve))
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
	var owners [MaxLiquidationsPerCall]address
	count := 0
	needed := uint64(0)
	// Preflight full SP coverage before changing any trove.
	for i := 0; i < n && i < troveIndex.Size(); i++ {
		_, value := troveIndex.GetByIndex(i)
		who := value.(address)
		t := GetTrove(who)
		if icr(t.Collateral, t.Debt, price) >= MCRBps {
			break
		}
		needed = add(needed, t.Debt)
		owners[count] = who
		count++
	}
	if count == 0 {
		panic(ErrNotLiquidatable)
	}
	if spTotal < needed {
		panic(ErrSPInsufficient)
	}
	for i := 0; i < count; i++ {
		liquidateTrove(cur, owners[i], cur.Previous().Address())
	}
	return count
}
