package grow_v0_1_5_5

import ("time";"strconv";"gno.land/p/nt/avl/v0")

// Closed-season rewards, independent of Coin issuance or market prices.
// Testnet policy: no carry-forward or automatic conversion. All token amounts
// are base units. A verified eligibility pipeline is a separate release gate.
const rewardSeasons = 60
const walletSeasonLimit int64 = 500 * unit
type seasonAward struct {
 amount int64
 claimed bool
}
var rewardGrants [rewardSeasons]avl.Tree
func getRewardGrant(season int,player address)(seasonAward,bool){
 if !validRewardSeason(season){return seasonAward{},false}
 v:=rewardGrants[season-1].Get(string(player))
 if v==nil{return seasonAward{},false}
 return v.(seasonAward),true
}
func putRewardGrant(season int,player address,g seasonAward){
 rewardGrants[season-1].Set(string(player),g)
}
var rewardAssigned [rewardSeasons]int64
var rewardPaid [rewardSeasons]int64

func validRewardSeason(season int)bool{return season>=1&&season<=rewardSeasons}
// Difference of cumulative entitlements: exactly 40M over 60 periods,
// including integer rounding of the last base unit.
func RewardSeasonBudget(season int)int64{
 if !validRewardSeason(season){return 0}
 pool:=allocations[allocationIndex("player_rewards")].amount
 return pool*int64(season)/rewardSeasons-pool*int64(season-1)/rewardSeasons
}
func RewardWalletLimit()int64{return walletSeasonLimit}
func rewardWindow(season int,now int64)bool{
 if launchAt<=0||!validRewardSeason(season){return false}
 end:=launchAt+int64(season)*month
 return now>=end&&now<end+month
}
func awardReward(season int,player address,amount,now int64)string{
 requireReady()
 if !rewardWindow(season,now)||rewardRoots[season-1]!=""||!player.IsValid()||player==vault||amount<=0||amount>regularRewardWalletLimit(season){return "invalid reward grant"}
 i:=season-1
 if amount>regularRewardBudget(season)-rewardAssigned[i]{return "season budget exhausted"}
 if _,exists:=getRewardGrant(season,player);exists{return "reward already assigned"}
 putRewardGrant(season,player,seasonAward{amount:amount})
 rewardAssigned[i]+=amount
 return ""
}
// The testnet controller attests eligibility and amount after reviewing a
// completed season. This is not proof of gameplay or unique human identity.
func RegisterReward(cur realm,season int,player address,amount int64){
 requireController(cur)
 if msg:=awardReward(season,player,amount,time.Now().Unix());msg!=""{panic(msg)}
}
func claimReward(season int,player address,now int64)(int64,string){
 requireReady()
 if !validRewardSeason(season)||launchAt<=0||now<launchAt+int64(season)*month{return 0,"invalid reward season"}
 grant,exists:=getRewardGrant(season,player)
 if !exists||grant.claimed||grant.amount<=0{return 0,"reward unavailable"}
 i:=season-1
 n:=grant.amount
 pool:=allocationIndex("player_rewards")
 if n>rewardAssigned[i]-rewardPaid[i]||n>allocations[pool].amount-allocations[pool].released{return 0,"reward accounting mismatch"}
 if err:=ledger.Transfer(vault,player,n);err!=nil{return 0,err.Error()}
 grant.claimed=true
 putRewardGrant(season,player,grant)
 rewardPaid[i]+=n
 allocations[pool].released+=n
 return n,""
}
// No deadline on previously assigned awards. Only the intended recipient can
// claim, once. Expired assignment windows cannot create new obligations.
func ClaimReward(cur realm,season int)int64{
 n,msg:=claimReward(season,caller(cur),time.Now().Unix())
 if msg!=""{panic(msg)}
 return n
}
func RewardSeason(season int)string{
 if !validRewardSeason(season){return "missing"}
 i:=season-1
 return "v1|"+strconv.FormatInt(RewardSeasonBudget(season),10)+"|"+strconv.FormatInt(rewardAssigned[i],10)+"|"+strconv.FormatInt(rewardPaid[i],10)+"|"+strconv.FormatBool(rewardWindow(season,time.Now().Unix()))
}
func RewardGrant(season int,player address)string{
 if !validRewardSeason(season){return "missing"}
 g,exists:=getRewardGrant(season,player)
 if !exists{return "missing"}
 return "v1|"+strconv.FormatInt(g.amount,10)+"|"+strconv.FormatBool(g.claimed)
}
