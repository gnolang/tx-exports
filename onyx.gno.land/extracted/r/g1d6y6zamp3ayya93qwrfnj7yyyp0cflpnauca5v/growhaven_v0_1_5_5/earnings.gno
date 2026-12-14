package growhaven_v0_1_5_5

import ("strconv";"time")

// Coin cash-flow summary, not a second ledger or a claimable balance.
// Grants, sales, costs and investments are separate. NFT capital transfers
// and GROW flows are not represented as operating revenue by this read.
func ProfessionEarnings(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 var grants,npc,players,purchases,maintenance,investment int64
 for _,c:=range f.cashFlows{
  grants+=c.grants;npc+=c.npcSales;players+=c.playerSales
  purchases+=c.npcPurchases+c.playerPurchases
  maintenance+=c.maintenance;investment+=c.investment
 }
 week:=epoch(time.Now().Unix());weekly:=int64(0)
 if f.v013.operatingWeek==week{weekly=f.v013.operatingCash}
 out:="v1|"+f.profession
 for _,n:=range []int64{grants,npc,players,purchases,maintenance,investment,npc+players-purchases-maintenance,weekly,int64(f.coins),int64(f.locked)}{
  out+="|"+strconv.FormatInt(n,10)
 }
 return out
}
