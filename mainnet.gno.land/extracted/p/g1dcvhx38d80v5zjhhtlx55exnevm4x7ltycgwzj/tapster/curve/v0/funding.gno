package curve

import (
	u256 "gno.land/p/onbloc/uint256/v0"
)

// GraduationFunding describes where the money for pool creation and LP comes
// from when a full curve graduates to GnoSwap (D24 + D27), and how many LP
// tokens are paired or burned so the pool opens at the curve's final price
// (D8, option (a) of D26).
type GraduationFunding struct {
	CostTotal       int64 // WUGNOT spent on 100 GNS + extra LP costs
	FromFeePot      int64 // paid first from the 1% platform fee pot
	FromBondingFund int64 // shortfall taken from the bonding fund
	LPWugnot        int64 // WUGNOT added to the LP = R - FromBondingFund
	LPTokensPaired  int64 // tokens minted into the LP
	LPTokensBurned  int64 // LP allocation not needed to hit the final price
	FeePotLeft      int64 // fee pot left after paying costs
}

// PlanGraduation computes the D27 split. reserve is the real WUGNOT in the
// bonding fund (R), feePot the accumulated 1% platform fees, cost the total
// graduation cost in WUGNOT. Panics if the bonding fund cannot cover the
// shortfall (the caller must refuse to graduate in that case).
func PlanGraduation(p Params, reserve, feePot, cost int64) GraduationFunding {
	if reserve < 0 || feePot < 0 || cost < 0 {
		panic("curve: negative graduation input")
	}
	fromPot := cost
	if feePot < fromPot {
		fromPot = feePot
	}
	fromFund := cost - fromPot
	if fromFund > reserve {
		panic("curve: bonding fund cannot cover graduation cost")
	}
	lpW := reserve - fromFund

	// Final price = yvEnd / xvEnd (ugnot per token unit). Pair
	// floor(lpW * xvEnd / yvEnd) tokens, capped at the LP allocation.
	xvEnd, yvEnd := Reserves(p, p.SoldOnCurve)
	num := new(u256.Uint).Mul(u(lpW), u(xvEnd))
	need := toInt64(new(u256.Uint).Div(num, yvEnd))
	alloc := p.LPAllocation()
	paired := need
	if paired > alloc {
		// Mainnet case: the pool opens ≤0.02% above the final price because
		// no token may be minted beyond the supply (spec 8.1d).
		paired = alloc
	}
	return GraduationFunding{
		CostTotal:       cost,
		FromFeePot:      fromPot,
		FromBondingFund: fromFund,
		LPWugnot:        lpW,
		LPTokensPaired:  paired,
		LPTokensBurned:  alloc - paired,
		FeePotLeft:      feePot - fromPot,
	}
}
