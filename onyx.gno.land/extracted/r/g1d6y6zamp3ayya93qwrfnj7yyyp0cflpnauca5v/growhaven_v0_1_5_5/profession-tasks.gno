package growhaven_v0_1_5_5

import "strconv"

// Bounded onboarding evidence, no extra rewards, no minting.
// Only settled player Coin orders and direct player Cafe purchases qualify. No NPC/self trades.
// This proves a trade with another profession, not origin of fungible stock.
func professionTradeMatch(buyer,seller,item string)bool{
 if !validRole(buyer)||!validRole(seller)||buyer==seller{return false}
 switch seller{
 case "Farmer":return (buyer=="Rancher"||buyer=="Chef")&&(item=="wheat"||item=="corn"||item=="vegetables")
 case "Rancher":return (buyer=="Chef"&&(item=="eggs"||item=="milk"||item=="honey"))||(buyer=="Farmer"&&item=="fertilizer")
 case "Chef":return cafeItemIndex(item)>=0
 case "Craftsman":return item=="tool"||item=="parts"||item=="furniture"
 }
 return false
}
func recordProfessionTrade(b,s *farm,item string){
 if b==s||!starterComplete(b)||!starterComplete(s)||!professionTradeMatch(b.profession,s.profession,item){return}
 recordDailyNPCTrade(b,s)
 b.v013.professionTaskBits|=1
 s.v013.professionTaskBits|=2
}
// v1|role|own production completed|received from another role|supplied another role
func ProfessionTaskState(owner address)string{
 f:=farms.get(owner)
 if !starterComplete(f){return "unclaimed"}
 return "v1|"+f.profession+"|"+strconv.FormatBool(f.v013.activityV013.completed>0)+"|"+strconv.FormatBool(f.v013.professionTaskBits&1!=0)+"|"+strconv.FormatBool(f.v013.professionTaskBits&2!=0)
}
