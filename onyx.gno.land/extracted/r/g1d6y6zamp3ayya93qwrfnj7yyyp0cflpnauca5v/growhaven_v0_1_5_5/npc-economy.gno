package growhaven_v0_1_5_5

import ("strconv";"time")

// Candidate fallback policy. A daily wallet cap is not a total Coin supply cap,
// nor a proof of profession parity. Existing item quotas and Cafe global limits
// remain additional restrictions. Player trade never consumes this NPC budget.
const npcDailyCoinLimit=240
const farmerFertilizerDailyLimit=4
// Emergency food prevents complete starvation, but remains below the
// existing 20-satiety low-needs threshold. Normal meals are Chef products.
const emergencySatietyCap=15
const emergencyMealCooldown int64=60
func recoverEmergencyMeal(f *farm,now int64)string{
 if f.satiety>=emergencySatietyCap{return "buy or eat prepared food"}
 if now<f.nextMealRecovery{return "free recovery cooling down"}
 f.satiety=emergencySatietyCap
 f.nextMealRecovery=now+emergencyMealCooldown
 return ""
}
// v1|emergency satiety ceiling|cooldown seconds|normal needs threshold
func FoodRecoveryTerms()string{
 return "v1|"+strconv.Itoa(emergencySatietyCap)+"|"+strconv.FormatInt(emergencyMealCooldown,10)+"|20"
}

type npcBudgetState struct {
 day int64
 earned int
 fertilizerDay int64
 fertilizerBought int
}

// Separate paid maintenance allowance: does not increase sale issuance,
// general purchases or another profession's quota.
func farmerFertilizerPurchase(f *farm,item string)bool{
 return f.profession=="Farmer"&&item=="fertilizer"
}
func farmerFertilizerRemaining(f *farm,now int64)int{
 if f.profession!="Farmer"{return 0}
 budget:=f.v013.npcBudget
 if budget.fertilizerDay!=now/86400{return farmerFertilizerDailyLimit}
 return farmerFertilizerDailyLimit-budget.fertilizerBought
}
func npcPurchaseRemaining(f *farm,item string,bought int,now int64)int{
 if farmerFertilizerPurchase(f,item){return farmerFertilizerRemaining(f,now)}
 return npcBuyLimit-bought
}
func recordNPCPurchase(f *farm,item string,bought,n int,now int64){
 if farmerFertilizerPurchase(f,item){
  budget:=&f.v013.npcBudget
  if budget.fertilizerDay!=now/86400{budget.fertilizerDay=now/86400;budget.fertilizerBought=0}
  budget.fertilizerBought+=n
  f.npcBought=bought
 }else{f.npcBought=bought+n}
}
// v1|daily maintenance purchase units|remaining|next UTC reset
func NPCFertilizerQuota(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 now:=time.Now().Unix()
 limit:=0;if f.profession=="Farmer"{limit=farmerFertilizerDailyLimit}
 return "v1|"+strconv.Itoa(limit)+"|"+strconv.Itoa(farmerFertilizerRemaining(f,now))+"|"+strconv.FormatInt((now/86400+1)*86400,10)
}
func npcPrice(item string,buy bool)int{
 if buy {
  switch item{case "eggs":return 15;case "milk":return 18;case "wheat":return 7;case "corn":return 8;case "cornSeed":return 10;case "vegetableSeed":return 4;case "vegetables":return 7;case "fertilizer":return 5}
 }else{
  switch item{
  case "eggs":return 13
  case "milk":return 16
  case "bread":return 30
  case "breakfast":return 52
  case "soup":return 40
  case "tool":return 12
  case "fence","parts":return 10
  case "furniture":return 22
  case "fertilizer":return 3
  case "vegetables":return 6
  }
 }
 return baseNPCPrice(item,buy)
}
// Reference replacement cost, not a player's realized acquisition cost.
// Water can be gathered without Coin; time and wear are not priced here.
// Bread used in a sandwich is valued at its NPC sale opportunity cost.
// Unknown player-market inputs must not be silently valued at zero.
func cafeReferenceIngredient(item string)(int,bool){
 if item=="water"{return 0,true}
 if item=="bread"{return npcPrice(item,false),true}
 cost:=npcPrice(item,true)
 return cost,cost>0
}
func cafeReferenceCost(item string)(int,bool){
 if cafeItemIndex(item)<0{return 0,false}
 r:=recipeFor(item)
 if item=="bread"||item=="breakfast"||item=="soup"{
  return r.wheat*npcPrice("wheat",true)+r.eggs*npcPrice("eggs",true)+r.milk*npcPrice("milk",true)+r.vegetables*npcPrice("vegetables",true),true
 }
 k:=kitchenRecipeFor(item)
 if k.duration<=0{return 0,false}
 total:=0
 for _,ingredient:=range k.inputs{
  if ingredient==""{continue}
  cost,known:=cafeReferenceIngredient(ingredient)
  if !known{return 0,false}
  total+=cost
 }
 return total,true
}
func cafeNPCPriceCap(item string)int{
 switch item{case "bread","breakfast","soup":return npcPrice(item,false)}
 previous:=baseCafeNPCPriceCap(item)
 cost,known:=cafeReferenceCost(item)
 if !known{return previous}
 // Allow a positive direct ingredient margin at the quoted ceiling. Keep
 // existing higher caps and all owner/global/quantity limits.
 margin:=(cost+4)/5
 if margin<2{margin=2}
 price:=cost+margin
 if price<previous{price=previous}
 if price>cafeMaxMenuPrice{price=cafeMaxMenuPrice}
 // A quoted single meal must fit within the owner's daily Cafe budget.
 if price>cafeNPCDailyCoinLimit{price=cafeNPCDailyCoinLimit}
 return price
}
// v1|ingredient reference cost or -1|NPC price ceiling
func CafeEconomyQuote(item string)string{
 if cafeItemIndex(item)<0{return "invalid"}
 cost,known:=cafeReferenceCost(item)
 if !known{cost=-1}
 return "v1|"+strconv.Itoa(cost)+"|"+strconv.Itoa(cafeNPCPriceCap(item))
}
func npcCommodityDailyBound(units int)int{
 bound:=maxNPCSalePrice()*units
 if bound>npcDailyCoinLimit{return npcDailyCoinLimit}
 return bound
}
func npcCoinEarned(f *farm,now int64)int{
 earned:=0
 if f.v013.npcBudget.day==now/86400{earned=f.v013.npcBudget.earned}
 if f.cafe.day==now/86400+1{earned+=f.cafe.npcRevenue}
 return earned
}
// World ceiling scales with registered farms, not a fixed first-four-Chefs
// race. Each real owner still has the independent 60-Coin Cafe cap and
// shared 240-Coin NPC gross cap. FarmCount is bounded by maxBalance; int64
// safely accommodates even 1 billion farms without scanning player state.
// The former 240-Coin ceiling is retained as the small-world minimum;
// it cannot pay unclaimed owners or override a per-wallet allowance.
func cafeWorldDailyBudget()int64{
 limit:=int64(total)*int64(cafeNPCDailyCoinLimit)
 if limit<int64(cafeGlobalDailyBudget){return int64(cafeGlobalDailyBudget)}
 return limit
}
// Shared admission/payment budget check. Queue tickets do not reserve funds;
// service always revalidates the current budget before issuing Coin.
func cafeNPCBudgetAvailable(f *farm,price int,now int64)bool{
 if price<=0||price>npcCoinRemaining(f,now)||f.coins+f.locked>maxBalance-price{return false}
 day:=now/86400+1
 count,revenue:=0,0
 if f.cafe.day==day{count=f.cafe.npcCount;revenue=f.cafe.npcRevenue}
 paid:=int64(0)
 if cafeBudgetDay==day{paid=cafeBudgetPaid}
 return count<cafeNPCDailyLimit&&price<=cafeNPCDailyCoinLimit-revenue&&int64(price)<=cafeWorldDailyBudget()-paid
}
func npcCoinRemaining(f *farm,now int64)int{
 remaining:=npcDailyCoinLimit-npcCoinEarned(f,now)
 if remaining<0{return 0}
 return remaining
}
func recordNPCCommodityRevenue(f *farm,amount int,now int64){
 day:=now/86400
 if f.v013.npcBudget.day!=day{f.v013.npcBudget.day=day;f.v013.npcBudget.earned=0}
 f.v013.npcBudget.earned+=amount
}
// v1|daily gross cap|earned across NPC commodity sales and Cafe|remaining|next UTC reset
func NPCDailyCoinBudget(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 now:=time.Now().Unix()
 return "v1|"+strconv.Itoa(npcDailyCoinLimit)+"|"+strconv.Itoa(npcCoinEarned(f,now))+"|"+strconv.Itoa(npcCoinRemaining(f,now))+"|"+strconv.FormatInt((now/86400+1)*86400,10)
}


// Read-only reference quotes use canonical recipe data and candidate prices.
// -1 denotes an unavailable price, not a zero-cost good. No issuance occurs.
func referenceNPCSale(item string)int{
 price:=npcPrice(item,false)
 if price<=0{return -1}
 return price
}
func referenceNPCInput(item string)(int,bool){
 price:=npcPrice(item,true)
 if price>0{return price,true}
 price=npcPrice(item,false)
 return price,price>0
}
func economyQuoteFields(values []int)string{
 out:="v1"
 for _,value:=range values{out+="|"+strconv.Itoa(value)}
 return out
}
// v1|seed cost|NPC sale/unit (-1 if unavailable)|normal yield|base seconds
func FarmerEconomyQuote(item string)string{
 if item==""{return "invalid"}
 r:=landCropSpec(item)
 if r.yield<=0{return "invalid"}
 return economyQuoteFields([]int{npcPrice(r.seed,true),referenceNPCSale(item),r.yield,int(r.duration)})
}
// Conservative replacement cost per feed unit; round processed feed upward
// rather than understate fractional ingredient costs. Processing time is extra.
func ranchReferenceFeedCost(feed string)(int,bool){
 if feed=="poultryFeed"{
  r:=ranchFeedSpec(feed)
  a,knownA:=referenceNPCInput(r.first)
  b,knownB:=referenceNPCInput(r.second)
  if !knownA||!knownB||r.output<=0{return 0,false}
  return (a*r.firstQty+b*r.secondQty+r.output-1)/r.output,true
 }
 return referenceNPCInput(feed)
}
// v1|feed quantity|reference feed cost (-1 unknown)|NPC sale/unit|normal
// output|minimum feed interval seconds. Health, care and time can reduce profit.
func RancherEconomyQuote(kind,feed string)string{
 quantity,_:=livestockFeedTerms(kind,feed)
 if quantity<=0{return "invalid"}
 item:="eggs"
 if kind=="cow"{item="milk"}
 price,known:=ranchReferenceFeedCost(feed)
 cost:=-1
 if known{cost=price*quantity}
 return economyQuoteFields([]int{quantity,cost,referenceNPCSale(item),2,120})
}
// v1|reference material cost (-1 unknown)|NPC sale/unit (-1 unavailable)|
// output quantity|base seconds. Self-gathered wood has opportunity cost.
func CraftsmanEconomyQuote(item string)string{
 r:=recipeFor(item)
 if r.role!="Craftsman"{return "invalid"}
 w:=workshopRecipeFor(item)
 cost:=0
 if w.seconds>0{
  for i,ingredient:=range w.inputs{
   if w.amounts[i]==0{continue}
   price,known:=referenceNPCInput(ingredient)
   if !known{cost=-1;break}
   cost+=price*w.amounts[i]
  }
 }else{
  cost=r.wood*npcPrice("wood",false)+r.parts*npcPrice("parts",false)
 }
 return economyQuoteFields([]int{cost,referenceNPCSale(item),1,int(r.duration)})
}
