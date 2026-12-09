package demo2

import (
	"chain"

	"gno.land/p/nt/avl/v0"
)

var surplusBalances avl.Tree
var totalSurplus uint64

type redemptionStep struct {
	Owner      address
	Amount     uint64
	Collateral uint64
	Full       bool
}

func SurplusOf(who address) uint64 {
	v := surplusBalances.Get(string(who))
	if v == nil {
		return 0
	}
	return v.(uint64)
}

// The plan uses the original index. Re-keying a partial redemption during a
// traversal would otherwise risk touching the same trove twice.
func redemptionPlan(amount, price uint64) ([MaxRedeemTroves]redemptionStep, int, uint64, uint64) {
	var steps [MaxRedeemTroves]redemptionStep
	count := 0
	actual, collateral := uint64(0), uint64(0)
	for i := 0; i < MaxRedeemTroves && i < troveIndex.Size() && actual < amount; i++ {
		_, value := troveIndex.GetByIndex(i)
		who := value.(address)
		t := GetTrove(who)
		if icr(t.Collateral, t.Debt, price) < MCRBps {
			continue
		}
		net := t.Debt - LiquidationReserve
		take := amount - actual
		if take > net {
			take = net
		}
		// Q2: do not exceed the caller's budget to force a full close.
		if take < net && net-take < MinNetDebt {
			break
		}
		gross := mulDiv(take, 100000000, price)
		if gross == 0 {
			break
		}
		if gross > t.Collateral {
			panic(ErrMath)
		}
		steps[count] = redemptionStep{who, take, gross, take == net}
		count++
		actual = add(actual, take)
		collateral = add(collateral, gross)
	}
	return steps, count, actual, collateral
}

func Redeem(cur realm, amount, maxFeeBps uint64) uint64 {
	noSend(cur)
	price := requirePrice()
	positive(amount)
	if icr(totalCollateral, totalDebt, price) < MCRBps {
		panic(ErrTCRBelowMCR)
	}
	if maxFeeBps < RedemptionFeeBps {
		panic(ErrFeeTooHigh)
	}
	steps, count, actual, gross := redemptionPlan(amount, price)
	if actual == 0 {
		panic(ErrNothingToRedeem)
	}
	who := cur.Previous().Address()
	requireIMD(who, actual)
	fee := mulDivUp(gross, RedemptionFeeBps, 10000)
	for i := 0; i < count; i++ {
		s := steps[i]
		old := GetTrove(s.Owner)
		if s.Full {
			left := old.Collateral - s.Collateral
			putTrove(s.Owner, Trove{})
			burn(reserveAddress, LiquidationReserve)
			if left > 0 {
				surplusBalances.Set(string(s.Owner), add(SurplusOf(s.Owner), left))
				totalSurplus = add(totalSurplus, left)
			}
		} else {
			putTrove(s.Owner, Trove{old.Collateral - s.Collateral, old.Debt - s.Amount})
		}
		chain.Emit("trove_redeem", "owner", string(s.Owner), "redeemer", string(who), "amount", u(s.Amount), "gross_ugnot", u(s.Collateral), "full", boolString(s.Full))
	}
	burn(who, actual)
	distributeSP(fee)
	chain.Emit("redeem", "redeemer", string(who), "requested", u(amount), "redeemed", u(actual), "gross_ugnot", u(gross), "fee_ugnot", u(fee), "troves", u(uint64(count)))
	sendGNOT(cur, who, gross-fee)
	return actual
}

func boolString(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

func ClaimSurplus(cur realm) uint64 {
	noSend(cur)
	who := cur.Previous().Address()
	amount := SurplusOf(who)
	if amount == 0 {
		panic(ErrAmountZero)
	}
	surplusBalances.Remove(string(who))
	totalSurplus -= amount
	chain.Emit("surplus_claim", "owner", string(who), "amount_ugnot", u(amount))
	sendGNOT(cur, who, amount)
	return amount
}
