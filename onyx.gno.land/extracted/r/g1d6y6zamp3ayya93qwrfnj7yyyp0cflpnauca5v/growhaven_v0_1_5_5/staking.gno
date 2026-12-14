package growhaven_v0_1_5_5

import (
 "strconv"
 "time"
 "gno.land/p/nt/avl/v0"
 grow "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow"
)

// Test candidate only. GROW amounts use six decimal places. One position,
// no compounding, no APY, no reward reserve and no administrator withdrawal.
const stakeMinimum int64=10000000
const stakeMaximum int64=10000000000
const stakeLockSeconds int64=604800
const stakeWarmupSeconds int64=86400
const stakeDailyEnergy=3
const stakeDailyCoin=1
const normalDailyRecycleShare int64=24
const stakeRecycleShare int64=1
const stakeDailyCeiling=100000
var stakeRecycled int64
var stakeBonusBudgetDay int64
var stakeBonusPaid int64
var stakeDailyBook deferredDailyBook
var stakeTotalPaid int64
// Cumulative paid Coin by permanent profession, not an additional balance.
var stakeBonusByRole [5]int64
type growStakePosition struct{amount,started,unlock int64}
var growStakes avl.Tree
var growStakePrincipal int64

func readGrowStake(owner address)growStakePosition{
 v:=growStakes.Get(string(owner));if v==nil{return growStakePosition{}}
 return v.(growStakePosition)
}
func combinedGrowLiability(pool,orders,stakes int64)(int64,bool){
 liabilityLimit:=growSettlementMaxOrderLiability
 if pool<0||pool>liabilityLimit||orders<0||orders>liabilityLimit-pool||stakes<0||stakes>liabilityLimit-pool-orders{return 0,false}
 return pool+orders+stakes,true
}
func validStakePosition(p growStakePosition)bool{
 return p.amount>=stakeMinimum&&p.amount<=stakeMaximum&&p.started>0&&p.started<=9223372036854775807-stakeLockSeconds&&p.unlock==p.started+stakeLockSeconds
}
func stakeEligible(p growStakePosition,now int64)bool{
 return validStakePosition(p)&&now>=p.started+stakeWarmupSeconds&&now<p.unlock
}
func stakeWithdrawReady(p growStakePosition,now int64)bool{
 // Maturity preserves principal withdrawal even when benefits have expired.
 return validStakePosition(p)&&now>=p.unlock
}
func StakeGROW(cur realm,amount int64){
 owner:=growSettlementWallet(cur)
 if !starterComplete(farms.get(owner))||readGrowStake(owner).amount!=0||amount<stakeMinimum||amount>stakeMaximum{panic("stake unavailable")}
 if grow.Allowance(owner,cur.Address())!=amount||grow.BalanceOf(owner)<amount{panic("exact GROW allowance required")}
 growSettlementRequireCustody(cur.Address())
 total,ok:=combinedGrowLiability(growSettlementConversionPool,growSettlementOrderLiability,growStakePrincipal)
 if !ok||amount>growSettlementMaxOrderLiability-total{panic("GROW custody capacity")}
 now:=time.Now().Unix()
 if now<=0||now>9223372036854775807-stakeLockSeconds{panic("invalid stake clock")}
 grow.TransferFrom(cross(cur),owner,cur.Address(),amount)
 growSettlementActor=cur.Address()
 growStakes.Set(string(owner),growStakePosition{amount:amount,started:now,unlock:now+stakeLockSeconds})
 growStakePrincipal+=amount
 growSettlementRequireCustody(cur.Address())
}
func UnstakeGROW(cur realm,expectedAmount,expectedUnlock int64){
 owner:=growSettlementWallet(cur);p:=readGrowStake(owner)
 if p.amount!=expectedAmount||p.unlock!=expectedUnlock||!stakeWithdrawReady(p,time.Now().Unix())||growStakePrincipal<p.amount{panic("stake withdrawal unavailable")}
 growSettlementRequireCustody(cur.Address())
 growStakes.Set(string(owner),growStakePosition{})
 growStakePrincipal-=p.amount
 grow.Transfer(cross(cur),owner,p.amount)
 growSettlementRequireCustody(cur.Address())
}
// Separate recycling shares and fixed daily ceilings; staking cannot
// consume normal quest funds. Combined shares and ceilings are unchanged.
func stakePaidToday(day int64)int64{if stakeBonusBudgetDay!=day{return 0};return stakeBonusPaid}
func dailyRewardCeiling(day int64)int{return maxDailyRewardPaid-stakeDailyCeiling}
// Reserve the entire closed-day budget before issuing any Coin. The normal
// book and stake book share rank allocation mechanics, not their budgets.
func checkpointStakeRewards(now int64){
 day:=now/86400+1
 b:=&stakeDailyBook
 if b.latest==0||b.latest>=day{return}
 r:=deferredRecord(b,b.latest)
 if r==nil{panic("stake day missing")}
 if r.closed{return}
 available:=recycleAvailable(stakeRecycleShare,b.reservedRecycled)
 n:=rankSizeV013(r.root)
 budget:=stakeDailyCeiling
 if budget>n{budget=n}
 if int64(budget)>available{budget=int(available)}
 if budget<0||b.reservedRecycled>9223372036854775807-int64(budget)||b.outstanding>9223372036854775807-int64(budget){panic("stake reserve invariant")}
 a:=makeDailyAllocation(r.day,n,budget)
 r.allocation=a;r.remaining=a.budget;r.closed=true
 b.reservedRecycled+=int64(a.budget);b.outstanding+=int64(a.budget)
 stakeRecycled=b.reservedRecycled
}
func applyStakeDailyBonus(owner address,f *farm,now int64){
 day:=now/86400+1
 role:=roleIndex(f.profession)
 if role==0||f.v013.rankingOwner!=owner||f.dailyQuestDay!=day||f.v013.stakeBonusDay==day||!stakeEligible(readGrowStake(owner),now){return}
 checkpointStakeRewards(now)
 must(registerDeferredDay(&stakeDailyBook,owner,day,recycleAvailable(stakeRecycleShare,0)))
 f.v013.stakeBonusDay=day
 f.energy=clampNeed(f.energy+stakeDailyEnergy)
}
// Eligibility is captured at completed work, not at redemption. Withdrawal
// never forfeits an earned entitlement. No bonus is issued at registration.
func ClaimStakeDailyReward(cur realm,day int64){
 owner:=growSettlementWallet(cur);f:=requireFarm(owner)
 now:=dailyRewardClock();today:=now/86400+1
 checkpointDailyRewards(now)
 role:=roleIndex(f.profession)
 if role==0||f.v013.rankingOwner!=owner{panic("stake reward owner unavailable")}
 n,err:=deferredEntitlement(&stakeDailyBook,owner,day);must(err)
 paid:=int64(n)
 if n<0||n>stakeDailyCoin||issuedCoin>9223372036854775807-paid||f.v013.stakeCoinPaid>9223372036854775807-paid||stakeBonusByRole[role]>9223372036854775807-paid||f.cashFlows[0].grants>9223372036854775807-paid||stakeTotalPaid>9223372036854775807-paid||stakePaidToday(today)>9223372036854775807-paid{panic("stake reward accounting limit")}
 reward,msg:=claimDeferredDay(&stakeDailyBook,owner,day,today,maxBalance-f.coins-f.locked);must(msg)
 if reward!=n{panic("stake reward mismatch")}
 if reward==0{return}
 if stakeBonusBudgetDay!=today{stakeBonusBudgetDay=today;stakeBonusPaid=0}
 stakeBonusPaid+=paid;stakeTotalPaid+=paid
 f.v013.stakeCoinPaid+=paid;stakeBonusByRole[role]+=paid
 f.coins+=reward;issueCoin(reward);f.cashFlows[0].grants+=paid
}
func CompactStakeDailyRewardDay(cur realm,day int64){
 _=growSettlementWallet(cur)
 must(compactDeferredDay(&stakeDailyBook,day,dailyRewardClock()/86400+1))
}
func StakeDailyRewardState(owner address,day int64)string{
 return deferredRewardState(&stakeDailyBook,owner,day)
}
// v1|last day|cumulative reserved|outstanding|paid
func StakeDailyRewardAccounting()string{
 return "v1|"+strconv.FormatInt(stakeDailyBook.latest,10)+"|"+strconv.FormatInt(stakeDailyBook.reservedRecycled,10)+"|"+strconv.FormatInt(stakeDailyBook.outstanding,10)+"|"+strconv.FormatInt(stakeTotalPaid,10)
}
// v1|maximum earned/day|unreserved recycled Coin|actual redeemed today
func GrowStakeCoinPolicy()string{
 day:=dailyRewardClock()/86400+1
 return "v1|"+strconv.Itoa(stakeDailyCoin)+"|"+strconv.FormatInt(recycleAvailable(stakeRecycleShare,stakeRecycled),10)+"|"+strconv.FormatInt(stakePaidToday(day),10)
}
// v1|min atomic|max atomic|minimum lock seconds|warmup seconds|energy/day
func GrowStakeTerms()string{
 return "v1|"+strconv.FormatInt(stakeMinimum,10)+"|"+strconv.FormatInt(stakeMaximum,10)+"|"+strconv.FormatInt(stakeLockSeconds,10)+"|"+strconv.FormatInt(stakeWarmupSeconds,10)+"|"+strconv.Itoa(stakeDailyEnergy)
}
// v1|principal|started|unlock|bonus eligible|withdrawable
func GrowStakeState(owner address)string{
 p:=readGrowStake(owner);now:=time.Now().Unix()
 return "v1|"+strconv.FormatInt(p.amount,10)+"|"+strconv.FormatInt(p.started,10)+"|"+strconv.FormatInt(p.unlock,10)+"|"+strconv.FormatBool(stakeEligible(p,now))+"|"+strconv.FormatBool(stakeWithdrawReady(p,now))
}
// v1|conversion|orders|staked principal|actual balance|unallocated
func GrowStakeCustody()string{
 balance:=int64(0);if growSettlementActor.IsValid(){balance=grow.BalanceOf(growSettlementActor)}
 total,ok:=combinedGrowLiability(growSettlementConversionPool,growSettlementOrderLiability,growStakePrincipal)
 if !ok||balance<total{return "invalid"}
 return "v1|"+strconv.FormatInt(growSettlementConversionPool,10)+"|"+strconv.FormatInt(growSettlementOrderLiability,10)+"|"+strconv.FormatInt(growStakePrincipal,10)+"|"+strconv.FormatInt(balance,10)+"|"+strconv.FormatInt(balance-total,10)
}

// v1|normal recycled spent|stake recycled spent|normal available|stake available
func DailyRewardRecycleState()string{
 return "v1|"+strconv.FormatInt(dailyRecycled,10)+"|"+strconv.FormatInt(stakeRecycled,10)+"|"+strconv.FormatInt(recycleAvailable(normalDailyRecycleShare,dailyRecycled),10)+"|"+strconv.FormatInt(recycleAvailable(stakeRecycleShare,stakeRecycled),10)
}

// v1|last bonus day|cumulative paid Coin|currently eligible|withdrawable
// The day marks consumption of the once-per-day benefit attempt (energy
// may have been credited even if no recycled Coin was available).
func GrowStakeBonusState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 p:=readGrowStake(owner);now:=time.Now().Unix()
 return "v1|"+strconv.FormatInt(f.v013.stakeBonusDay,10)+"|"+strconv.FormatInt(f.v013.stakeCoinPaid,10)+"|"+strconv.FormatBool(stakeEligible(p,now))+"|"+strconv.FormatBool(stakeWithdrawReady(p,now))
}
// v1|Farmer|Rancher|Chef|Craftsman: cumulative actual bonus Coin, no grant.
func GrowStakeBonusByProfession()string{
 out:="v1"
 for i:=1;i<=4;i++{out+="|"+strconv.FormatInt(stakeBonusByRole[i],10)}
 return out
}
