package demo2

import (
	"chain"

	"gno.land/p/nt/avl/v0"
)

var rewardSnapshots avl.Tree
var totalStakes uint64
var totalStakesSnapshot uint64
var totalCollateralSnapshot uint64
var lGNOT spSum128
var lIMD spSum128
var redistributedCollateral uint64
var redistributedDebt uint64

type rewardSnapshot struct {
	Stake uint64
	GNOT  spSum128
	IMD   spSum128
}

func rewardsOf(who address) rewardSnapshot {
	v := rewardSnapshots.Get(string(who))
	if v == nil {
		return rewardSnapshot{}
	}
	return v.(rewardSnapshot)
}

func pendingRewards(who address) (coll, debt uint64) {
	s := rewardsOf(who)
	if s.Stake == 0 {
		return 0, 0
	}
	// The final survivor receives fixed-point dust too, so closing it cannot
	// strand debt without a borrower or leave collateral without an owner.
	if troves.Size() == 1 {
		return redistributedCollateral, redistributedDebt
	}
	return sumEntitlement(s.Stake, sumSubtract(lGNOT, s.GNOT), spPrecision, 0),
		sumEntitlement(s.Stake, sumSubtract(lIMD, s.IMD), spPrecision, 0)
}

func normalizedStake(coll, stakeSnapshot, collSnapshot uint64) uint64 {
	if collSnapshot == 0 {
		return coll
	}
	stake := mulDiv(coll, stakeSnapshot, collSnapshot)
	if stake == 0 {
		panic(ErrMath)
	}
	return stake
}

func refreshStake(who address, next Trove) {
	old := rewardsOf(who)
	totalStakes -= old.Stake
	if next.Debt == 0 {
		rewardSnapshots.Remove(string(who))
		return
	}
	stake := normalizedStake(next.Collateral, totalStakesSnapshot, totalCollateralSnapshot)
	totalStakes = add(totalStakes, stake)
	rewardSnapshots.Set(string(who), rewardSnapshot{stake, lGNOT, lIMD})
}

func redistribute(coll, debt uint64) {
	if debt == 0 {
		return
	}
	if totalStakes == 0 {
		panic(ErrSPInsufficient)
	}
	lGNOT = sumAdd(lGNOT, weightedSum(coll, spPrecision, totalStakes))
	lIMD = sumAdd(lIMD, weightedSum(debt, spPrecision, totalStakes))
	redistributedCollateral = add(redistributedCollateral, coll)
	redistributedDebt = add(redistributedDebt, debt)
	totalCollateral = add(totalCollateral, coll)
	totalDebt = add(totalDebt, debt)
	chain.Emit("trove_redistribute", "collateral", u(coll), "debt", u(debt), "total_stakes", u(totalStakes))
}
