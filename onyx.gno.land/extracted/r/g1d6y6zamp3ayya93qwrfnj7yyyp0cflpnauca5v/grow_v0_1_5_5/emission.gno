package grow_v0_1_5_5

import ("time";"strconv")

// A policy is committed once during the historical assignment window after
// a season ends. Hard caps remain fixed; unassigned budgets do not roll over.
// The off-chain policy formula and eligibility pipeline require review.
type seasonPolicy struct {
 committed bool
 cap, conversionCap, walletCap, committedAt int64
 version int
 snapshot string
}
var seasonPolicies [rewardSeasons]seasonPolicy
var totalSeasonPolicyCaps int64

func commitSeasonPolicy(season int,cap,conversionCap,walletCap int64,version int,snapshot string,now int64)string{
 requireReady()
 if !rewardWindow(season,now)||!validTokenomicsDigest(snapshot)||version<=0{return "invalid season policy"}
 hard:=RewardSeasonBudget(season)
 if cap<0||cap>hard||conversionCap<0||conversionCap>hard/10||conversionCap>cap||walletCap<0||walletCap>walletSeasonLimit||walletCap>cap{return "invalid season caps"}
 if cap>0&&walletCap<=0{return "wallet cap required"}
 if conversionCap>0&&(conversionCap<unit||walletCap<conversionWalletLimit){return "invalid conversion reservation"}
 i:=season-1
 if seasonPolicies[i].committed||rewardAssigned[i]!=0||rewardRoots[i]!=""||conversionPolicies[i].budget!=0{return "season already committed"}
 pool:=allocations[allocationIndex("player_rewards")].amount
 if cap>pool-totalSeasonPolicyCaps{return "lifetime policy cap exhausted"}
 seasonPolicies[i]=seasonPolicy{committed:true,cap:cap,conversionCap:conversionCap,walletCap:walletCap,version:version,snapshot:snapshot,committedAt:now}
 totalSeasonPolicyCaps+=cap
 return ""
}

// Production candidate intentionally rejects conversion reservations until
// the canonical World and signed atomic settlement are approved.
func CommitSeasonPolicy(cur realm,season int,cap,conversionCap,walletCap int64,version int,snapshot string){
 requireController(cur)
 if conversionCap!=0{panic("candidate conversion not integrated")}
 if msg:=commitSeasonPolicy(season,cap,conversionCap,walletCap,version,snapshot,time.Now().Unix());msg!=""{panic(msg)}
}
func EffectiveSeasonBudget(season int)int64{
 if !validRewardSeason(season)||!seasonPolicies[season-1].committed{return 0}
 return seasonPolicies[season-1].cap
}
func effectiveConversionCap(season int)int64{
 if !validRewardSeason(season)||!seasonPolicies[season-1].committed{return 0}
 return seasonPolicies[season-1].conversionCap
}
func EffectiveSeasonWalletLimit(season int)int64{
 if !validRewardSeason(season)||!seasonPolicies[season-1].committed{return 0}
 return seasonPolicies[season-1].walletCap
}
func SeasonPolicyState(season int)string{
 if !validRewardSeason(season){return "missing"}
 p:=seasonPolicies[season-1]
 if !p.committed{return "unconfigured"}
 return "v1|"+strconv.Itoa(p.version)+"|"+strconv.FormatInt(RewardSeasonBudget(season),10)+"|"+strconv.FormatInt(p.cap,10)+"|"+strconv.FormatInt(p.conversionCap,10)+"|"+strconv.FormatInt(p.walletCap,10)+"|"+strconv.FormatInt(p.committedAt,10)+"|"+p.snapshot
}
// Fixed 60-season scan, never scans players. Assigned includes paid amounts.
// Expired conversion reservations remain locked until a reviewed policy.
func RewardLifetimeState()string{
 var assigned,paid int64
 for i:=0;i<rewardSeasons;i++{
  assigned+=rewardAssigned[i]+conversionPolicies[i].assigned
  paid+=rewardPaid[i]+conversionPolicies[i].paid
 }
 pool:=allocations[allocationIndex("player_rewards")].amount
 return "v1|"+strconv.FormatInt(pool,10)+"|"+strconv.FormatInt(totalSeasonPolicyCaps,10)+"|"+strconv.FormatInt(assigned,10)+"|"+strconv.FormatInt(paid,10)+"|"+strconv.FormatInt(assigned-paid,10)
}
