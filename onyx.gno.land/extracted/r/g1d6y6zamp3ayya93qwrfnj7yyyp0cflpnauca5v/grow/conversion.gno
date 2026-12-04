package grow

import ("time";"strconv";"gno.land/p/nt/avl/v0")

// Conversion is a restricted testnet settlement candidate. Only the exact
// canonical World realm may invoke settlement, after atomically spending
// the authenticated player's Coin. No direct wallet conversion endpoint.
const worldConversionRealm = "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/world_full"
const conversionWalletLimit int64 = 10 * unit
const minConversionRate int64 = 1000
const maxConversionRate int64 = 100000

type conversionPolicy struct {
 budget int64
 rate int64
 assigned int64
 paid int64
}
type conversionGrant struct {
 coins int
 amount int64
 settled bool
}
var conversionPolicies [rewardSeasons]conversionPolicy
var conversionGrants [rewardSeasons]avl.Tree
func getConversionGrant(season int,player address)(conversionGrant,bool){
 if !validRewardSeason(season){return conversionGrant{},false}
 v:=conversionGrants[season-1].Get(string(player))
 if v==nil{return conversionGrant{},false}
 return v.(conversionGrant),true
}

func regularRewardBudget(season int)int64{
 if !validRewardSeason(season){return 0}
 return RewardSeasonBudget(season)-conversionPolicies[season-1].budget
}
func regularRewardWalletLimit(season int)int64{
 if !validRewardSeason(season){return 0}
 if conversionPolicies[season-1].budget>0{return walletSeasonLimit-conversionWalletLimit}
 return walletSeasonLimit
}
func openConversion(season int,budget,rate,now int64)string{
 requireReady()
 if !rewardWindow(season,now)||budget<unit||budget>RewardSeasonBudget(season)/10||rate<minConversionRate||rate>maxConversionRate{return "invalid conversion policy"}
 i:=season-1
 if conversionPolicies[i].budget!=0||rewardAssigned[i]!=0||rewardRoots[i]!=""{return "season policy already committed"}
 conversionPolicies[i]=conversionPolicy{budget:budget,rate:rate}
 return ""
}
func OpenConversion(cur realm,season int,budget,rate int64){
 requireController(cur)
 if msg:=openConversion(season,budget,rate,time.Now().Unix());msg!=""{panic(msg)}
}
// One approved conversion quote per wallet, no public Coin-to-GROW faucet.
// Coin amount must be an exact multiple of the committed rate.
func registerConversion(season int,player address,coins int,now int64)string{
 requireReady()
 if !rewardWindow(season,now)||!player.IsValid()||player==vault||coins<=0{return "invalid conversion grant"}
 p:=&conversionPolicies[season-1]
 if p.budget<=0||p.rate<minConversionRate||int64(coins)%p.rate!=0{return "invalid conversion quote"}
 whole:=int64(coins)/p.rate
 if whole<1||whole>conversionWalletLimit/unit{return "conversion wallet limit"}
 n:=whole*unit
 if n>p.budget-p.assigned{return "conversion budget exhausted"}
 if _,exists:=getConversionGrant(season,player);exists{return "conversion already assigned"}
 conversionGrants[season-1].Set(string(player),conversionGrant{coins:coins,amount:n})
 p.assigned+=n
 return ""
}
func RegisterConversion(cur realm,season int,player address,coins int){
 requireController(cur)
 if msg:=registerConversion(season,player,coins,time.Now().Unix());msg!=""{panic(msg)}
}
func settleConversion(season int,player address,coins int,expectedGrow,now int64)(int64,string){
 requireReady()
 if !rewardWindow(season,now)||!player.IsValid()||player==vault{return 0,"conversion unavailable"}
 g,exists:=getConversionGrant(season,player)
 if !exists||g.settled||g.coins!=coins||g.amount!=expectedGrow||expectedGrow<=0{return 0,"invalid conversion quote"}
 p:=&conversionPolicies[season-1];pool:=allocationIndex("player_rewards")
 if g.amount>p.assigned-p.paid||g.amount>p.budget-p.paid||g.amount>allocations[pool].amount-allocations[pool].released{return 0,"conversion accounting mismatch"}
 if err:=ledger.Transfer(vault,player,g.amount);err!=nil{return 0,err.Error()}
 g.settled=true;conversionGrants[season-1].Set(string(player),g);p.paid+=g.amount;allocations[pool].released+=g.amount
 return g.amount,""
}
// The World implementation MUST debit Coin and cross into this call in
// the same transaction, panicking on failure. Do not deploy or expose a
// Coin debit route until signed integration and rollback tests pass.
func SettleConversion(cur realm,season int,player address,coins int,expectedGrow int64)int64{
 if !cur.IsCurrent()||cur.Previous().PkgPath()!=worldConversionRealm{panic("unauthorized conversion realm")}
 n,msg:=settleConversion(season,player,coins,expectedGrow,time.Now().Unix())
 if msg!=""{panic(msg)}
 return n
}
func ConversionSeason(season int)string{
 if !validRewardSeason(season){return "missing"}
 p:=conversionPolicies[season-1]
 return "v1|"+strconv.FormatInt(p.budget,10)+"|"+strconv.FormatInt(p.rate,10)+"|"+strconv.FormatInt(p.assigned,10)+"|"+strconv.FormatInt(p.paid,10)+"|"+strconv.FormatBool(rewardWindow(season,time.Now().Unix()))
}
func ConversionQuote(season int,player address)string{
 if !validRewardSeason(season){return "missing"}
 g,exists:=getConversionGrant(season,player)
 if !exists{return "missing"}
 return "v1|"+strconv.Itoa(g.coins)+"|"+strconv.FormatInt(g.amount,10)+"|"+strconv.FormatBool(g.settled)
}
