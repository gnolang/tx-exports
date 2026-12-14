package growhaven_v0_1_5_5

// Allocation primitives for a deferred daily reward candidate.
// This does not issue Coin or register public quest claims. A future
// closed-day ledger must reserve funding and track each paid entitlement.
// Existing order-statistic AVL provides O(log N) insertion and lookup;
// entries remain immutable after closing, including after payment.
type dailyAllocation struct{
 day int64
 participants int
 budget int
 each int
 remainder int
 rotation int
}
func makeDailyAllocation(day int64,participants,budget int)dailyAllocation{
 if day<=0||participants<0||participants>maxBalance||budget<0||budget>maxDailyRewardPaid{panic("invalid daily allocation")}
 a:=dailyAllocation{day:day,participants:participants}
 if participants==0{return a}
 // Reward cap is three Coin, without risking 3*participants overflow.
 if budget/3>=participants{budget=participants*3}
 a.budget=budget;a.each=budget/participants;a.remainder=budget%participants
 // Deterministic cyclic rank offset; neither login order nor staking
 // status affects rank. Not random selection or a Sybil defense.
 // Unit stride visits every rank over a fixed cohort's full cycle, even
 // when the participant count shares a factor with a previous stride.
 a.rotation=int(day%int64(participants))
 return a
}
func dailyRankAward(a dailyAllocation,rank int)int{
 if rank<1||rank>a.participants{return 0}
 offset:=rank-1-a.rotation;if offset<0{offset+=a.participants}
 reward:=a.each;if offset<a.remainder{reward++}
 return reward
}
func addDailyParticipant(root *rankNodeV013,owner address)*rankNodeV013{
 if !owner.IsValid(){panic("invalid daily participant")}
 return rankInsertV013(root,rankKeyV013{owner:owner,points:0})
}
func dailyParticipantAward(a dailyAllocation,root *rankNodeV013,owner address)int{
 if rankSizeV013(root)!=a.participants{panic("closed daily participant count changed")}
 return dailyRankAward(a,rankPositionV013(root,rankKeyV013{owner:owner,points:0}))
}
