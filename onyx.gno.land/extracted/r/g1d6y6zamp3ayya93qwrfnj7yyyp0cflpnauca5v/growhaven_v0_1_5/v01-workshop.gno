package growhaven_v0_1_5

import ("strconv"; "time")

// The same Warehouse, market, barter and craft slots serve all workshop goods.
// Raw stone/ore/leather are limited NPC imports until their supply chains exist.
// Fiber is grown by Farmer; wood comes from the existing GatherWood action.
var workshopItems=[10]string{"stone","ironOre","leather","plank","ironIngot","cloth","leatherStrap","henTrough","cowTrough","cafeTable"}
type workshopState struct{goods [10]int; installed [3]bool; repairPrice int; starterLand int}
type workshopRecipe struct{
 seconds int64
 inputs [3]string
 amounts [3]int
}
func workshopItemIndex(item string)int{
 for i:=0;i<len(workshopItems);i++{if workshopItems[i]==item{return i}}
 return -1
}
func workshopRecipeFor(item string)workshopRecipe{
 switch item{
 case "plank":return workshopRecipe{45,[3]string{"wood"},[3]int{2}}
 case "ironIngot":return workshopRecipe{90,[3]string{"ironOre","wood"},[3]int{2,1}}
 case "cloth":return workshopRecipe{60,[3]string{"fiber"},[3]int{2}}
 case "leatherStrap":return workshopRecipe{45,[3]string{"leather"},[3]int{1}}
 case "henTrough","cowTrough":return workshopRecipe{90,[3]string{"plank","ironIngot","stone"},[3]int{2,1,2}}
 case "cafeTable":return workshopRecipe{75,[3]string{"plank","cloth","parts"},[3]int{2,1,1}}
 // Professional equipment uses processed materials and the shared GH_TOOL ledger.
 case "hoe","sickle","hammer","saw":return workshopRecipe{60,[3]string{"plank","ironIngot","parts"},[3]int{1,1,1}}
 case "anvil":return workshopRecipe{90,[3]string{"ironIngot","stone","parts"},[3]int{3,2,2}}
 case "wateringCan","sprayer":return workshopRecipe{75,[3]string{"ironIngot","leatherStrap","parts"},[3]int{1,1,2}}
 case "irrigationKit":return workshopRecipe{90,[3]string{"plank","ironIngot","parts"},[3]int{2,2,2}}
 case "manureShovel":return workshopRecipe{60,[3]string{"plank","ironIngot","parts"},[3]int{1,1,1}}
 case "milkBucket":return workshopRecipe{60,[3]string{"ironIngot","leatherStrap","parts"},[3]int{1,1,1}}
 case "eggBasket":return workshopRecipe{60,[3]string{"plank","cloth","parts"},[3]int{1,1,1}}
 case "beeSmoker":return workshopRecipe{75,[3]string{"ironIngot","leatherStrap","parts"},[3]int{1,1,2}}
 case "honeyExtractor":return workshopRecipe{120,[3]string{"plank","ironIngot","parts"},[3]int{2,3,4}}
 case "chefKnife","cookingPot":return workshopRecipe{60,[3]string{"plank","ironIngot","parts"},[3]int{1,1,1}}
 case "blender":return workshopRecipe{90,[3]string{"plank","ironIngot","parts"},[3]int{1,2,2}}
 case "oven","coffeeMachine":return workshopRecipe{120,[3]string{"plank","ironIngot","parts"},[3]int{2,3,4}}
 }
 return workshopRecipe{}
}
// Shared validation for individual and batch jobs. Legacy recipes keep their
// existing terms; new recipes draw from the same canonical item stock.
func craftInputsAvailable(f *farm,item string,count int)bool{
 if count<1||count>maxBusinessBatch{return false}
 w:=workshopRecipeFor(item)
 if w.seconds>0{
  for i:=0;i<len(w.inputs);i++{if w.amounts[i]==0{continue};n:=stock(f,w.inputs[i]);if n==nil||*n<w.amounts[i]*count{return false}}
  return true
 }
 r:=recipeFor(item);return r.role=="Craftsman"&&f.wood>=r.wood*count&&f.parts>=r.parts*count
}
func consumeCraftInputs(f *farm,item string){
 w:=workshopRecipeFor(item)
 if w.seconds>0{
  for i:=0;i<len(w.inputs);i++{if w.amounts[i]>0{n:=stock(f,w.inputs[i]);*n-=w.amounts[i]}}
  return
 }
 r:=recipeFor(item);f.wood-=r.wood;f.parts-=r.parts
}
// v2|item|Craftsman|true|seconds|ingredient,qty;...|outputQty
func WorkshopRecipeTerms(item string)string{
 r:=workshopRecipeFor(item);if r.seconds==0{return "invalid"}
 inputs:=""
 for i:=0;i<len(r.inputs);i++{if r.amounts[i]==0{continue};if inputs!=""{inputs+=";"};inputs+=r.inputs[i]+","+strconv.Itoa(r.amounts[i])}
 return "v2|"+item+"|Craftsman|true|"+strconv.FormatInt(r.seconds,10)+"|"+inputs+"|1"
}
func WorkshopInventory(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1|wood,"+strconv.Itoa(f.wood)+"|parts,"+strconv.Itoa(f.parts)+"|fiber,"+strconv.Itoa(*stock(f,"fiber"))
 for i:=0;i<len(workshopItems);i++{out+="|"+workshopItems[i]+","+strconv.Itoa(f.workshop.goods[i])}
 return out
}
func WorkshopCatalog()string{
 out:="v1"
 for _,item:=range workshopItems{out+="|"+item+","+strconv.Itoa(npcPrice(item,true))+",0,true"}
 return out
}
func WorkshopEstateState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"};if f.profession!="Craftsman"{return "not-craftsman"}
 return "v1|"+strconv.Itoa(landSize(f))+"|"+strconv.Itoa(facility(f,"Craftsman"))+"|"+strconv.Itoa(capacity(f))+"|"+strconv.Itoa(inventoryUsed(f))
}

 // Installations are physical inventory goods, not new land NFTs.
 // Fixed slots prevent unbounded per-estate state or double installation.
func installationIndex(item string)int{
 switch item{case "henTrough":return 0;case "cowTrough":return 1;case "cafeTable":return 2};return -1
}
func livestockTroughCapacity(f *farm,i int)int{
 if i>=0&&i<2&&f.profession=="Rancher"&&f.workshop.installed[i]{return livestockWaterCap+6}
 return livestockWaterCap
}
func cafeSeatCapacity(f *farm)int{
 n:=facility(f,"Chef")*2
 if f.profession=="Chef"&&f.workshop.installed[2]&&n<12{n+=2}
 if n>12{return 12};return n
}
func changeWorkshopInstallation(f *farm,item string,install bool,now int64)string{
 i:=installationIndex(item)
 if i<0{return "invalid installation"}
 role:="Rancher";if i==2{role="Chef"}
 if f.profession!=role||f.workshop.installed[i]==install{return "installation unavailable"}
 n:=stock(f,item)
 if install{
  if *n<1{return "installation item unavailable"}
  *n--;f.workshop.installed[i]=true;return ""
 }
 if !canStore(f,1)||*n>=maxBalance{return "warehouse full"}
 if i<2&&f.ranchWater[i]>livestockWaterCap{return "drain excess trough water first"}
 if i==2{
  limit:=facility(f,"Chef")*2
  for j:=limit;j<len(f.cafe.seats);j++{if f.cafe.seats[j].until>now{return "extra cafe seats occupied"}}
 }
 f.workshop.installed[i]=false;*n++;return ""
}
func InstallWorkshopItem(cur realm,item string){must(changeWorkshopInstallation(requireFarm(caller(cur)),item,true,time.Now().Unix()))}
func RemoveWorkshopItem(cur realm,item string){must(changeWorkshopInstallation(requireFarm(caller(cur)),item,false,time.Now().Unix()))}
// v1|hen installed,capacity|cow installed,capacity|cafe installed,capacity
func WorkshopInstallationState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+strconv.FormatBool(f.workshop.installed[0])+","+strconv.Itoa(livestockTroughCapacity(f,0))+"|"+strconv.FormatBool(f.workshop.installed[1])+","+strconv.Itoa(livestockTroughCapacity(f,1))+"|"+strconv.FormatBool(f.workshop.installed[2])+","+strconv.Itoa(cafeSeatCapacity(f))
}

 // Repair service uses the existing NFT record; the owner explicitly pays for
 // an atomic ten-charge restoration. No custody, mint, or Coin issuance.
const maxWorkshopRepairPrice=100
func setWorkshopRepairPrice(f *farm,price int)string{
 if f.profession!="Craftsman"||price<0||price>maxWorkshopRepairPrice{return "invalid repair price"}
 f.workshop.repairPrice=price;return ""
}
func SetWorkshopRepairPrice(cur realm,price int){must(setWorkshopRepairPrice(requireFarm(caller(cur)),price))}
func repairToolWithCraftsman(owner,maker address,id,price,nonce,uses int)string{
 requireStarterProperty(farms.get(maker),"Craftsman")
 b,s:=farms.get(owner),farms.get(maker);r:=farmToolRecords.get(id)
 if owner==maker||b==nil||s==nil||r==nil||toolOwner(id)!=owner||s.profession!="Craftsman"{return "repair participants unavailable"}
 if price<1||price!=s.workshop.repairPrice||price>maxWorkshopRepairPrice||nonce!=r.repairNonce||nonce>=maxBalance||uses!=r.uses||r.price!=0||r.uses<0||r.uses>=farmToolMax(r.kind){return "repair quote unavailable"}
 if b.coins<price||s.coins+s.locked>maxBalance-price||s.parts<1{return "repair balance or parts unavailable"}
 s.parts--;b.coins-=price;s.coins+=price;syncWealthRank(b);syncWealthRank(s);recordOperatingCash(b,-int64(price),rankNow());recordOperatingCash(s,int64(price),rankNow())
 r.uses+=10;if r.uses>farmToolMax(r.kind){r.uses=farmToolMax(r.kind)}
 r.repairNonce++
 b.cashFlows[roleIndex(typedToolRole(farmToolIndex(r.kind)))].playerPurchases+=int64(price)
 s.cashFlows[4].playerSales+=int64(price)
 return ""
}
func BuyWorkshopRepair(cur realm,maker address,tid string,price,nonce,uses int){must(repairToolWithCraftsman(caller(cur),maker,parseTokenID(tid),price,nonce,uses))}
func WorkshopRepairQuote(maker address,tid string)string{
 f:=farms.get(maker);id:=parseTokenID(tid);r:=farmToolRecords.get(id)
 if f==nil||f.profession!="Craftsman"||f.workshop.repairPrice<1||f.parts<1||r==nil||r.price!=0||r.uses>=farmToolMax(r.kind)||r.repairNonce>=maxBalance||toolOwner(id)==maker||toolOwner(id)==address(""){return "unavailable"}
 return "v1|"+string(maker)+"|"+tid+"|"+strconv.Itoa(f.workshop.repairPrice)+"|"+strconv.Itoa(r.repairNonce)+"|"+strconv.Itoa(r.uses)+"|"+strconv.Itoa(farmToolMax(r.kind))
}
 // Custom orders share the existing market IDs, escrow, limits and indexes.
 // Professional NFTs remain traded through the GH_TOOL marketplace.
func createWorkshopOrder(buyer address,item string,quantity,reward int,ttl,now int64)(int,string){
 if !tradeItem(item)||recipeFor(item).role!="Craftsman"||quantity>maxBusinessBatch{return 0,"invalid custom workshop order"}
 id,e:=createOrder(buyer,item,quantity,reward,ttl,now)
 if e!=""{return 0,e}
 orders.get(id).workshop=true;return id,""
}
func CreateWorkshopOrder(cur realm,item string,quantity,reward int,ttl int64)int{
 id,e:=createWorkshopOrder(caller(cur),item,quantity,reward,ttl,time.Now().Unix());must(e);return id
}
func WorkshopOrder(id int)string{
 o:=orders.get(id);if o==nil||!o.workshop{return "missing"}
 return Order(id)
}

// GROW repairs restore the same canonical professional NFT.
func GrowRepairEligible(owner address)bool{
 f:=farms.get(owner);return f!=nil&&f.profession=="Craftsman"&&hasStarterProperty(f)
}
func GrowRepairSnapshot(owner address,id int)string{
 if id<1||id>maxBalance{return "unavailable"}
 r:=farmToolRecords.get(id)
 if r==nil||toolOwner(id)!=owner||r.price!=0||r.uses<0||r.uses>=farmToolMax(r.kind)||r.repairNonce>=maxBalance{return "unavailable"}
 return r.kind+","+strconv.Itoa(r.uses)+","+strconv.Itoa(r.repairNonce)
}
func MarketRepairTool(cur realm,buyer,maker address,id int,snapshot string){
 if !cur.IsCurrent()||cur.PkgPath()!=growMarketWorld||cur.Previous().PkgPath()!=growMarketRealm{panic("unauthorized GROW market")}
 if buyer==maker||farms.get(buyer)==nil||!GrowRepairEligible(maker)||snapshot=="unavailable"||GrowRepairSnapshot(buyer,id)!=snapshot{panic("GROW repair quote unavailable")}
 f:=farms.get(maker);r:=farmToolRecords.get(id)
 if f.parts<1{panic("GROW repair parts unavailable")}
 f.parts--;r.uses+=10;if r.uses>farmToolMax(r.kind){r.uses=farmToolMax(r.kind)}
 r.repairNonce++
}
