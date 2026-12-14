package growhaven_v0_1_5_5

import ("strconv"; "time")

const (
 commercialSlots = 3
 npcBuyLimit = 12
 npcSellLimit = 12
 farmerNPCSellLimit = 28
)

type cropSlot struct { ready int64; fertilized bool; kind string; watered bool; care cropCare }

func caller(cur realm) address {
 if !cur.IsCurrent() { panic("invalid realm") }
 return cur.Previous().Address()
}

func SelectProfession(cur realm, role string) { must(selectProfession(requireFarm(caller(cur)),role,time.Now().Unix())) }
func PlantCorn(cur realm, slot int) { owner:=caller(cur);f:=requireFarm(owner);now:=time.Now().Unix();must(plantCorn(f,slot,now));work(f) }
func FertilizeCorn(cur realm, slot int) { owner:=caller(cur);f:=requireFarm(owner);now:=time.Now().Unix();must(fertilizeCorn(f,slot,now));work(f) }
func HarvestCorn(cur realm, slot int) { owner:=caller(cur);f:=requireFarm(owner);now:=time.Now().Unix();must(harvestCorn(f,slot,now));work(f);award(owner,0,3,now) }
func Feed(cur realm, slot int) { owner:=caller(cur);f:=requireFarm(owner);now:=time.Now().Unix();must(feed(f,slot,now));work(f) }
func Collect(cur realm, slot int) { owner:=caller(cur);f:=requireFarm(owner);now:=time.Now().Unix();must(collect(f,slot,now));work(f);award(owner,1,1,now) }
func BuySupply(cur realm, item string, quantity int) { must(buySupply(requireFarm(caller(cur)),item,quantity,time.Now().Unix())) }
func SellProduce(cur realm, item string, quantity int) { must(sellProduce(requireFarm(caller(cur)),item,quantity,time.Now().Unix())) }

func must(err string) { if err!="" { panic(err) } }

func selectProfession(f *farm, role string, now int64) string {
 if !validRole(role) { return "invalid profession" }
 if f.profession!="" { return "profession already selected" }
 f.profession=role;f.roleChanged=now
 return ""
}
func slots(f *farm, role string) int { return facility(f,role) }
func validSlot(f *farm,role string,slot int) bool { return licensed(f,role)&&starterComplete(f)&&slot>=0&&slot<slots(f,role) }
func plantCorn(f *farm,slot int,now int64) string {
 if f.profession=="Farmer"{return "use PlantLandCrop on NFT farmland"}
 if !validSlot(f,"Farmer",slot)||f.cornSeeds<1 { return "plant unavailable" }
 if f.cornSlots[slot].ready!=0||f.vegetableSlots[slot].ready!=0 { return "slot occupied" }
 if err:=secondaryFee(f,"Farmer",slot);err!=""{return err}
 f.cornSeeds--
 f.cornSlots[slot]=cropSlot{ready:now+farmPlantDuration(f,70),care:cropCare{started:now}}
 return ""
}
func fertilizeCorn(f *farm,slot int,now int64) string {
 if !validSlot(f,"Farmer",slot)||f.fertilizer<1 { return "fertilizer unavailable" }
 p:=&f.cornSlots[slot]
 if p.ready<=now||p.fertilized { return "fertilizer unavailable" }
 f.fertilizer--
 p.fertilized=true
 return ""
}
func harvestCorn(f *farm,slot int,now int64) string {
 if !validSlot(f,"Farmer",slot) { return "invalid slot" }
 p:=f.cornSlots[slot]
 if p.ready==0||p.ready>now { return "not ready" }
 amount:=3
 if p.fertilized { amount++ }
 amount=fieldYield(f,maxLand+slot,p.ready,p.watered,p.fertilized,p.care,amount,now)
 if !canStore(f,amount)||f.corn>maxBalance-amount { return "inventory limit" }
 f.corn+=amount
 finishSoil(f,maxLand+slot,p.fertilized)
 f.cornSlots[slot]=cropSlot{}
 farmHarvestTool(f)
 recordDailyWork(f,now)
 return ""
}
func feed(f *farm,slot int,now int64) string {
 if f.profession=="Rancher"{return "primary Rancher requires owned livestock NFT"}
 if !validSlot(f,"Rancher",slot)||f.corn<1 { return "feed unavailable" }
 if f.animalSlots[slot]!=0 { return "slot occupied" }
 if err:=ranchBatch(f,slot);err!=""{return err}
 f.corn--
 f.animalSlots[slot]=now+workDuration(f,60)
 return ""
}
func collect(f *farm,slot int,now int64) string {
 if !validSlot(f,"Rancher",slot) { return "invalid slot" }
 ready:=f.animalSlots[slot]
 if ready==0||ready>now { return "not ready" }
 if !canStore(f,3)||f.eggs>maxBalance-2||f.milk>=maxBalance { return "inventory limit" }
 f.eggs+=2; f.milk++
 f.animalSlots[slot]=0
 recordDailyWork(f,now)
 return ""
}
func stock(f *farm,item string) *int {
 if i:=workshopItemIndex(item);i>=0{return &f.workshop.goods[i]}
 if i:=kitchenItemIndex(item);i>=0{return &f.kitchenGoods[i]}
 if i:=ranchFeedIndex(item);i>=0{return &f.ranchFeedGoods[i]}
 switch item {
 case "sugarSyrup":return &f.sugarSyrup
 case "honey":return &f.honey
 case "beeswax":return &f.beeswax
 case "animalMedicine":return &f.animalMedicine
 case "pesticide":return &f.pesticide
 case "cropMedicine":return &f.cropMedicine
 case "straw":return &f.straw
 case "seed": return &f.seeds
 case "wheat": return &f.wheat
 case "corn": return &f.corn
 case "eggs": return &f.eggs
 case "milk": return &f.milk
 case "henManure":return &f.henManure
 case "cowManure":return &f.cowManure
 case "fertilizer": return &f.fertilizer
 case "cornSeed": return &f.cornSeeds
 case "wood": return &f.wood
 case "breakfast": return &f.breakfast
 case "tool": return &f.tools
 case "fence": return &f.fences
 case "vegetableSeed": return &f.vegetableSeeds
 case "vegetables": return &f.vegetables
 case "bread": return &f.bread
 case "soup": return &f.soup
 case "parts": return &f.parts
 case "furniture": return &f.furniture
 }
 i,seed:=namedStockIndex(item)
 if i>=0{if seed{return &f.namedSeeds[i]};return &f.namedProduce[i]}
 return nil
}
func tradeItem(item string) bool { if workshopItemIndex(item)>=0{return true}; if ranchFeedIndex(item)>=0{return true}; if item=="sugarSyrup"||item=="honey"||item=="beeswax"||item=="animalMedicine"||item=="henManure"||item=="cowManure"||item=="pesticide"||item=="cropMedicine"||item=="straw"||kitchenItemIndex(item)>=0{return true};i,seed:=namedStockIndex(item);if i>=0{return !seed};return item=="wheat"||item=="corn"||item=="eggs"||item=="milk"||item=="fertilizer"||item=="wood"||item=="breakfast"||item=="tool"||item=="fence"||item=="vegetables"||item=="bread"||item=="soup"||item=="parts"||item=="furniture" }
func baseNPCPrice(item string,buy bool) int {
 i,seed:=namedStockIndex(item)
 if i>=0{r:=namedCrop(i);if seed{if buy{return r.seedPrice};return 0};if r.sellPrice==0{return 0};if buy{return r.sellPrice+2};return r.sellPrice}
 if buy {
  switch item { case "stone":return 3;case "ironOre":return 5;case "leather":return 6;case "sugarSyrup":return 3;case "animalMedicine":return 4;case "pesticide":return 3;case "cropMedicine":return 4;case "seed": return 4; case "vegetableSeed": return 5; case "cornSeed": return 7; case "corn": return 9; case "wheat": return 8; case "eggs": return 7; case "milk": return 8; case "vegetables": return 6 }
 } else {
  switch item { case "vegetables": return 4; case "wheat": return 6; case "corn": return 7; case "eggs": return 5; case "milk": return 6; case "wood": return 1; case "bread": return 15; case "breakfast": return 20; case "soup": return 17; case "tool": return 6; case "fence": return 4; case "parts": return 4; case "furniture": return 10 }
 }
 return 0
}
func quotas(f *farm,now int64) (int,int) {
 if f.npcDay!=now/86400 { return 0,0 }
 return f.npcBought,f.npcSold
}
func buySupply(f *farm,item string,n int,now int64) string {
 price:=npcPrice(item,true)
 count:=stock(f,item)
 bought,sold:=quotas(f,now)
 if n<=0||n>npcPurchaseRemaining(f,item,bought,now)||price==0||count==nil { return "NPC supply limit or invalid item" }
 if !canStore(f,n)||f.coins<n*price||*count>maxBalance-n { return "insufficient coin or inventory limit" }
 f.coins-=n*price;spendCoin(n*price); *count+=n
 f.cashFlows[commodityRole(item)].npcPurchases+=int64(n*price);recordOperatingCash(f,-int64(n*price),now);syncWealthRank(f)
 f.npcDay=now/86400; recordNPCPurchase(f,item,bought,n,now); f.npcSold=sold
 return ""
}
func npcSaleLimit(f *farm)int{if f.profession=="Farmer"{return farmerNPCSellLimit};return npcSellLimit}
func sellProduce(f *farm,item string,n int,now int64) string {
 price:=npcPrice(item,false)
 count:=stock(f,item)
 bought,sold:=quotas(f,now)
 if n<=0||n>npcSaleLimit(f)-sold||price==0||count==nil { return "NPC purchase limit or invalid item" }
 if *count<n||f.coins+f.locked>maxBalance-n*price { return "insufficient stock or coin limit" }
 if n*price>npcCoinRemaining(f,now){return "NPC daily Coin budget exceeded"}
 *count-=n; f.coins+=n*price;issueCoin(n*price);recordNPCCommodityRevenue(f,n*price,now)
 f.cashFlows[commodityRole(item)].npcSales+=int64(n*price);recordOperatingCash(f,int64(n*price),now);syncWealthRank(f)
 if item=="wheat"&&f.tutorialHarvested { f.tutorialSold=true }
 f.npcDay=now/86400; f.npcBought=bought; f.npcSold=sold+n
 return ""
}
func sellWheatLimited(f *farm,now int64) { _,sold:=quotas(f,now);n:=f.wheat;if n>npcSaleLimit(f)-sold{n=npcSaleLimit(f)-sold};if limit:=npcCoinRemaining(f,now)/npcPrice("wheat",false);n>limit{n=limit};must(sellProduce(f,"wheat",n,now)) }

// Stable read methods for a future adapter; no mutable storage returned.
func Profession(owner address) string { f:=farms.get(owner);if f==nil{return "unclaimed"};return f.profession }
func Inventory(owner address) string {
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v2|"+f.profession+"|"+strconv.Itoa(f.coins)+","+strconv.Itoa(f.locked)+","+strconv.Itoa(f.seeds)+","+strconv.Itoa(f.wheat)+","+strconv.Itoa(f.cornSeeds)+","+strconv.Itoa(f.corn)+","+strconv.Itoa(f.eggs)+","+strconv.Itoa(f.milk)+","+strconv.Itoa(f.fertilizer)
}
func Production(owner address) string {
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 result:="v1"
 for i:=0;i<commercialSlots;i++ { p:=f.cornSlots[i];result+="|"+strconv.FormatInt(p.ready,10)+","+strconv.FormatBool(p.fertilized)+","+strconv.FormatInt(f.animalSlots[i],10) }
 return result
}

// TutorialState reports persistent milestones. A sale must follow an actual own
// wheat harvest; buying or trading wheat alone cannot unlock specialization.
func TutorialState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+strconv.FormatBool(f.tutorialHarvested)+"|"+strconv.FormatBool(f.tutorialSold)+"|"+strconv.FormatBool(f.tutorialHarvested&&f.tutorialSold)
}
