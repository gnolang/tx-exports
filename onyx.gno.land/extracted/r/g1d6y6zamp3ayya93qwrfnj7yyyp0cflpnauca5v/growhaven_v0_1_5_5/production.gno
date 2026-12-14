package growhaven_v0_1_5_5

import (
 "strconv"
 "time"
)

// Stock equipment is fungible until activated. Public activation mints a
// unique tool; each successful batch consumes one charge.
const toolCharges = 10
func equipTool(f *farm) string {
 if f.tools<1||f.equippedToolUses!=0{return "tool unavailable"}
 f.tools--;f.equippedToolUses=toolCharges
 return ""
}
func workDuration(f *farm,base int64) int64 {
 duration:=base
 if f.energy<20||f.satiety<20||f.hydration<20{duration+=10}
 if f.equippedToolUses>0&&f.toolListingPrice==0{consumeToolCharge(f);duration-=10}
 return duration
}
func EquipTool(cur realm){owner:=caller(cur);f:=requireFarm(owner);if f.tools<1||f.equippedToolUses!=0||f.equippedToolID!=0||toolSequence>=maxBalance{panic("tool unavailable")};initTools(cur);must(equipUniqueTool(owner))}

// Vegetables share Farmer production capacity with corn.
func plantVegetables(f *farm,slot int,now int64) string {
 return plantVegetableKind(f,slot,"vegetables",now)
}
func fertilizeVegetables(f *farm,slot int,now int64) string {
 if !validSlot(f,"Farmer",slot)||f.fertilizer<1{return "fertilizer unavailable"}
 p:=&f.vegetableSlots[slot]
 if p.ready<=now||p.fertilized{return "fertilizer unavailable"}
 f.fertilizer--;p.fertilized=true
 return ""
}
func harvestVegetables(f *farm,slot int,now int64) string {
 if !validSlot(f,"Farmer",slot){return "invalid slot"}
 p:=f.vegetableSlots[slot]
 if p.ready==0||p.ready>now{return "vegetables not ready"}
 kind:=p.kind;if kind==""{kind="vegetables"}
 n:=2;out:=stock(f,kind)
 if i,seed:=namedStockIndex(kind);i>=0&&!seed{n=namedCrop(i).yield}
 if p.fertilized{n++}
 n=fieldYield(f,maxLand+slot,p.ready,p.watered,p.fertilized,p.care,n,now)
 if out==nil||!canStore(f,n){return "warehouse full or invalid crop"}
 finishSoil(f,maxLand+slot,p.fertilized)
 f.vegetableSlots[slot]=cropSlot{};*out+=n;farmHarvestTool(f);recordDailyWork(f,now)
 return ""
}
func PlantVegetables(cur realm,slot int){f:=requireFarm(caller(cur));must(plantVegetables(f,slot,time.Now().Unix()));work(f)}
func FertilizeVegetables(cur realm,slot int){f:=requireFarm(caller(cur));must(fertilizeVegetables(f,slot,time.Now().Unix()));work(f)}
func HarvestVegetables(cur realm,slot int){owner:=caller(cur);f:=requireFarm(owner);now:=time.Now().Unix();must(harvestVegetables(f,slot,now));work(f);award(owner,0,2,now)}

// Basic bread and breakfast are open to all. Soup is a licensed Chef recipe.
// All inputs are checked before charging maintenance or consuming stock.
func startRecipe(f *farm,slot int,item string,now int64) string {
 requireStarterProperty(f,"Chef")
 r:=recipeFor(item)
 if r.role!="Chef"{return "invalid meal recipe"}
 if r.commercial&&!licensed(f,"Chef"){return "commercial recipe requires Chef"}
 if k:=kitchenRecipeFor(item);k.duration>0{return startKitchenRecipe(f,slot,item,k,now)}
 wheat,eggs,milk,veg,duration:=r.wheat,r.eggs,r.milk,r.vegetables,r.duration
 if slot<0||slot>=facility(f,"Chef")||f.chefJobs[slot]!=0||f.wheat<wheat||f.eggs<eggs||f.milk<milk||vegetableTotal(f)<veg{return "meal unavailable"}
 if err:=secondaryFee(f,"Chef",slot);err!=""{return err}
 f.wheat-=wheat;f.eggs-=eggs;f.milk-=milk;consumeVegetableInputs(f,veg)
 f.chefRecipes[slot]=item;f.chefJobs[slot]=now+estateSlotDuration(f,"Chef",slot,chefWorkDuration(f,item,duration));work(f)
 return ""
}
func StartRecipe(cur realm,slot int,item string){must(startRecipe(requireFarm(caller(cur)),slot,item,time.Now().Unix()))}
func consumeFood(f *farm,item string) string {
 n:=stock(f,item);if n==nil||*n<1{return "food unavailable"}
 if e:=applyMealNeeds(f,item);e!=""{return e}
 *n--;return ""
}

func EatFood(cur realm,item string){must(consumeFood(requireFarm(caller(cur)),item))}

// Decorations are private farm improvements, not separately minted NFTs.
// Placing reserves an item; removal is atomic and requires storage capacity.
func changeDecoration(f *farm,item string,place bool) string{
 limit:=decorationLimit(item);if limit==0{return "invalid decoration"}
 for i:=0;i<limit;i++{if decorationOccupied(f,item,i)!=place{return changeDecorationAt(f,item,i,place)}}
 return "decoration unavailable"
}
func PlaceDecoration(cur realm,item string){must(changeDecoration(requireFarm(caller(cur)),item,true))}
func RemoveDecoration(cur realm,item string){must(changeDecoration(requireFarm(caller(cur)),item,false))}

func ExtendedInventory(owner address) string {
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+strconv.Itoa(f.vegetableSeeds)+","+strconv.Itoa(f.vegetables)+","+strconv.Itoa(f.bread)+","+strconv.Itoa(f.soup)+","+strconv.Itoa(f.parts)+","+strconv.Itoa(f.furniture)+","+strconv.Itoa(f.equippedToolUses)+","+strconv.Itoa(f.placedFences)+","+strconv.Itoa(f.placedFurniture)
}
func ExtendedProduction(owner address) string {
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1"
 for i:=0;i<maxFacility;i++ {
  p:=f.vegetableSlots[i]
  out+="|"+strconv.FormatInt(p.ready,10)+","+strconv.FormatBool(p.fertilized)+","+f.chefRecipes[i]+","+strconv.FormatInt(f.chefJobs[i],10)
 }
 return out
}

func decorationLimit(item string)int{
 switch item{case "fence":return 12;case "furniture":return 6}
 return 0
}
func decorationOccupied(f *farm,item string,slot int)bool{
 if item=="fence"{return f.fenceSlots[slot]};return f.furnitureSlots[slot]
}
func changeDecorationAt(f *farm,item string,slot int,place bool)string{
 if item=="fence"{return "use InstallFenceNFT or RemoveFenceNFT"}
 if slot<0||slot>=decorationLimit(item)||decorationOccupied(f,item,slot)==place{return "invalid decoration slot"}
 n:=stock(f,item)
 var count *int
 if item=="fence"{count=&f.placedFences}else{count=&f.placedFurniture}
 if place{if *n<1{return "placement unavailable"};*n--;*count++}else{if !canStore(f,1)||*count<1{return "removal unavailable"};*n++;*count--}
 if item=="fence"{f.fenceSlots[slot]=place}else{f.furnitureSlots[slot]=place}
 return ""
}
func PlaceDecorationAt(cur realm,item string,slot int){must(changeDecorationAt(requireFarm(caller(cur)),item,slot,true))}
func RemoveDecorationAt(cur realm,item string,slot int){must(changeDecorationAt(requireFarm(caller(cur)),item,slot,false))}
func DecorationState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1|"
 for i:=0;i<12;i++{if f.fenceSlots[i]{out+="1"}else{out+="0"}}
 out+="|"
 for i:=0;i<6;i++{if f.furnitureSlots[i]{out+="1"}else{out+="0"}}
 return out
}
func repairTool(f *farm)string{
 if f.parts<1||f.equippedToolUses<1||f.equippedToolUses>5||f.toolListingPrice!=0{return "repair unavailable"}
 f.parts--;f.equippedToolUses+=5;return ""
}
func RepairTool(cur realm){must(repairTool(requireFarm(caller(cur))))}

// Explicit irreversible disposal of available (never escrowed or installed)
// inventory. No Coin payout, prevents a full warehouse from trapping solo play.
func discardStock(f *farm,item string,n int)string{
 p:=stock(f,item)
 if p==nil||n<1||n>maxWarehouse||*p<n{return "discard unavailable"}
 *p-=n;return ""
}
func DiscardStock(cur realm,item string,n int){must(discardStock(requireFarm(caller(cur)),item,n))}
func NPCQuote(item string)string{
 return "v1|"+strconv.Itoa(npcPrice(item,true))+"|"+strconv.Itoa(npcPrice(item,false))
}
func NPCQuota(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 now:=time.Now().Unix();bought,sold:=quotas(f,now)
 return "v1|"+strconv.Itoa(npcBuyLimit-bought)+"|"+strconv.Itoa(npcSaleLimit(f)-sold)+"|"+strconv.FormatInt((now/86400+1)*86400,10)
}
func ProfessionTerms(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+f.profession+"|"+f.secondary+"|"+strconv.FormatInt(f.roleChanged+roleCooldown,10)+"|"+strconv.Itoa(facility(f,"Farmer"))+","+strconv.Itoa(facility(f,"Rancher"))+","+strconv.Itoa(facility(f,"Chef"))+","+strconv.Itoa(facility(f,"Craftsman"))
}
func WarehouseState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+strconv.Itoa(capacity(f))+"|"+strconv.Itoa(inventoryUsed(f)-f.orderReserved-f.barterLocked)+"|"+strconv.Itoa(f.orderReserved)+"|"+strconv.Itoa(f.barterLocked)
}


// One recipe definition drives actual validation and public price/cost presentation.
type recipeSpec struct{
 role string
 commercial bool
 duration int64
 wheat,eggs,milk,vegetables,wood,parts int
}
func recipeFor(item string)recipeSpec{
 switch item{
 case "breakfast":return recipeSpec{role:"Chef",duration:60,wheat:1,eggs:1,milk:1}
 case "bread":return recipeSpec{role:"Chef",duration:45,wheat:2}
 case "soup":return recipeSpec{role:"Chef",commercial:true,duration:75,vegetables:2,milk:1}
 case "tool":return recipeSpec{role:"Craftsman",duration:60,wood:3}
 case "fence","parts":return recipeSpec{role:"Craftsman",duration:60,wood:2}
 case "furniture":return recipeSpec{role:"Craftsman",commercial:true,duration:60,wood:3,parts:1}
 }
 if w:=workshopRecipeFor(item);w.seconds>0{return recipeSpec{role:"Craftsman",commercial:true,duration:w.seconds}}
 if k:=kitchenRecipeFor(item);k.duration>0{return recipeSpec{role:"Chef",commercial:true,duration:k.duration}}
 return recipeSpec{}
}
func RecipeTerms(item string)string{
 if w:=workshopRecipeFor(item);w.seconds>0{return WorkshopRecipeTerms(item)}
 if k:=kitchenRecipeFor(item);k.duration>0{return KitchenRecipeTerms(item)}
 r:=recipeFor(item);if r.role==""{return "invalid"}
 return "v1|"+item+"|"+r.role+"|"+strconv.FormatBool(r.commercial)+"|"+strconv.FormatInt(r.duration,10)+"|"+strconv.Itoa(r.wheat)+","+strconv.Itoa(r.eggs)+","+strconv.Itoa(r.milk)+","+strconv.Itoa(r.vegetables)+","+strconv.Itoa(r.wood)+","+strconv.Itoa(r.parts)+"|1"
}
// Persistent nonmonetary achievements only; no Coin, NFT or external reward.
func Achievements(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1"
 labels:=[10]string{"first-harvest","first-animal-output","village-contributor","first-meal","productive-owner","land-expansion","first-craft","weekly-top-farmer","weekly-top-rancher","weekly-top-community"}
 for i:=0;i<len(labels);i++{if f.achievements&(1<<i)!=0{out+="|"+labels[i]}}
 return out
}


// Complete versioned read facade: public scalar only, bounded by fixed farm limits.
// Each named section retains the legacy payload so clients need not infer fields
// from separate mutable RPC snapshots. No semicolon is accepted in stored names.
func FarmOverview(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1;inventory="+Inventory(owner)+";extended="+ExtendedInventory(owner)+";warehouse="+WarehouseState(owner)+";land="+LandState(owner)+";business="+BusinessState(owner)+";profession="+ProfessionTerms(owner)+";businessTerms="+BusinessTerms(owner)+";farmer="+FacilityState(owner,"Farmer")+";rancher="+FacilityState(owner,"Rancher")+";chef="+FacilityState(owner,"Chef")+";craftsman="+FacilityState(owner,"Craftsman")+";jobs="+ExtendedProduction(owner)+";needs="+Needs(owner)+";mood="+Happiness(owner)+";recovery="+RecoveryState(owner)+";npc="+NPCQuota(owner)+";daily="+DailyTask(owner)+";quest="+QuestState(owner)+";orders="+OrderCapacity(owner)+";assets="+OwnerAssets(owner)+";operators="+ApprovedOperators(owner)+";decor="+DecorationState(owner)+";visit="+strconv.FormatBool(f.allowVisits)+";achievements="+Achievements(owner)+";tutorial="+TutorialState(owner)+";irrigation="+IrrigationState(owner)+";crops="+CropInventory(owner)+";cropJobs="+CropJobs(owner)+";cashFlow="+BusinessCashFlow(owner)+";assetPortfolio="+AssetPortfolio(owner)+";ranchCapacity="+RanchCapacity(owner)
}
func ItemCatalog()string{
 items:=[29]string{"seed","wheat","cornSeed","corn","vegetableSeed","vegetables","eggs","milk","fertilizer","wood","breakfast","bread","soup","tool","parts","fence","furniture","tomatoSeed","tomato","cabbageSeed","cabbage","carrotSeed","carrot","lettuceSeed","lettuce","bellPepperSeed","bellPepper","pumpkinSeed","pumpkin"}
 out:="v1"
 for i:=0;i<len(items);i++{item:=items[i];out+="|"+item+","+strconv.Itoa(npcPrice(item,true))+","+strconv.Itoa(npcPrice(item,false))+","+strconv.FormatBool(tradeItem(item))}
 return out
}

// Six named vegetable classes supplement the existing generic vegetable API.
// Local v20 baseline timings/yields are provisional on-chain balancing values.
const namedCropCount=11
 type cropSpec struct{name string;seed string;seedPrice int;sellPrice int;duration int64;yield int}
func namedCrop(i int)cropSpec{
 switch i{
 case 0:return cropSpec{"tomato","tomatoSeed",4,5,60,3}
 case 1:return cropSpec{"cabbage","cabbageSeed",8,8,55,2}
 case 2:return cropSpec{"carrot","carrotSeed",5,5,40,3}
 case 3:return cropSpec{"lettuce","lettuceSeed",2,5,35,2}
 case 4:return cropSpec{"bellPepper","bellPepperSeed",6,7,60,2}
 case 5:return cropSpec{"pumpkin","pumpkinSeed",12,10,80,2}
 case 6:return cropSpec{"herbal","herbalSeed",5,0,120,3}
 case 7:return cropSpec{"coffee","coffeeSeed",8,0,180,3}
 case 8:return cropSpec{"grass","grassSeed",4,0,90,4}
 case 9:return cropSpec{"flower","flowerSeed",5,0,120,3}
 case 10:return cropSpec{"fiber","fiberSeed",6,0,140,3}
 }
 return cropSpec{}
}
func namedStockIndex(item string)(int,bool){
 for i:=0;i<namedCropCount;i++{r:=namedCrop(i);if item==r.name{return i,false};if item==r.seed{return i,true}}
 return -1,false
}
func plantVegetableKind(f *farm,slot int,item string,now int64)string{
 if f.profession=="Farmer"{return "use PlantLandCrop on NFT farmland"}
 if !validSlot(f,"Farmer",slot)||f.vegetableSlots[slot].ready!=0||f.cornSlots[slot].ready!=0{return "vegetable plant unavailable"}
 seed:=&f.vegetableSeeds;duration:=int64(55)
 if item!="vegetables"{
  i,isSeed:=namedStockIndex(item)
  if i<0||isSeed{return "invalid crop"}
  seed=&f.namedSeeds[i];duration=namedCrop(i).duration
 }
 if *seed<1{return "seed unavailable"}
 if err:=secondaryFee(f,"Farmer",slot);err!=""{return err}
 *seed--;f.vegetableSlots[slot]=cropSlot{kind:item,ready:now+estateSlotDuration(f,"land",slot,farmPlantDuration(f,duration)),care:cropCare{started:now}}
 return ""
}
// Corn and vegetables use the same bounded irrigation can as wheat.
func waterFarmerCrop(f *farm,slot int,now int64)string{
 if !validSlot(f,"Farmer",slot)||f.irrigationWater<1{return "watering unavailable"}
 p:=&f.vegetableSlots[slot];if p.ready==0{p=&f.cornSlots[slot]}
 if p.ready<=now||p.watered{return "watering unavailable"}
 f.irrigationWater--;p.watered=true;p.ready-=irrigationReduction(f,&p.care);if p.ready<now{p.ready=now}
 return ""
}
func PlantNamedCrop(cur realm,slot int,item string){f:=requireFarm(caller(cur));must(plantVegetableKind(f,slot,item,time.Now().Unix()));work(f)}
func WaterFarmerCrop(cur realm,slot int){f:=requireFarm(caller(cur));must(waterFarmerCrop(f,slot,time.Now().Unix()));work(f)}
// Existing FertilizeVegetables and HarvestVegetables apply to the stored crop
// kind, so callers cannot substitute a higher-yield or higher-value crop.
func vegetableTotal(f *farm)int{
 total:=f.vegetables;for i:=0;i<6;i++{total+=f.namedProduce[i]};return total
}
func consumeVegetableInputs(f *farm,n int){
 if n<=0{return}
 used:=n;if used>f.vegetables{used=f.vegetables};f.vegetables-=used;n-=used
 for i:=0;i<6&&n>0;i++{used=n;if used>f.namedProduce[i]{used=f.namedProduce[i]};f.namedProduce[i]-=used;n-=used}
}
func CropInventory(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1"
 for i:=0;i<6;i++{out+="|"+namedCrop(i).name+","+strconv.Itoa(f.namedSeeds[i])+","+strconv.Itoa(f.namedProduce[i])}
 return out
}
func CropJobs(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1"
 for i:=0;i<facility(f,"Farmer");i++{
  p:=f.vegetableSlots[i];kind:=p.kind
  if p.ready!=0&&kind==""{kind="vegetables"}
  if p.ready==0{p=f.cornSlots[i];if p.ready!=0{kind="corn"}}
  out+="|"+kind+","+strconv.FormatInt(p.ready,10)+","+strconv.FormatBool(p.fertilized)+","+strconv.FormatBool(p.watered)
 }
 return out
}
// CropTerms: v1|seed item|seed NPC price|NPC sale price|base seconds|base yield.
func CropTerms(item string)string{
 r:=cropSpec{}
 switch item{
 case "wheat":r=cropSpec{"wheat","seed",4,6,45,2}
 case "corn":r=cropSpec{"corn","cornSeed",10,7,70,3}
 case "vegetables":r=cropSpec{"vegetables","vegetableSeed",4,6,55,2}
 default:i,seed:=namedStockIndex(item);if i<0||seed{return "invalid"};r=namedCrop(i)
 }
 return "v1|"+r.seed+"|"+strconv.Itoa(r.seedPrice)+"|"+strconv.Itoa(r.sellPrice)+"|"+strconv.FormatInt(r.duration,10)+"|"+strconv.Itoa(r.yield)
}

// Item stock reporting distinguishes spendable, escrowed and installed goods.
// Reserved incoming order capacity is not existing stock and is excluded.
// Equipped tools are not counted as unused fungible tools.
func stockParts(f *farm,item string)(int,int,int){
 p:=stock(f,item);if p==nil{return 0,0,0}
 installed:=0
 if item=="fence"{installed=f.placedFences}
 if item=="furniture"{installed=f.placedFurniture}
 return *p,f.barterItems[item],installed
}
func ItemStock(owner address,item string)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 if stock(f,item)==nil{return "invalid"}
 a,b,c:=stockParts(f,item)
 return "v1|"+strconv.Itoa(a)+"|"+strconv.Itoa(b)+"|"+strconv.Itoa(c)
}
// v1|nextCursor|available|barterEscrow|installed|farmsScanned.
// Aggregate pages are bounded, read-only and can be combined by an indexer
// querying a consistent chain height. Not a single global snapshot.
func CommodityStockPage(item string,start,limit int)string{
 if stock(&farm{},item)==nil{return "invalid"}
 end,next,ok:=pageRange(start,limit,total);if !ok{return "invalid"}
 available,escrow,installed,scanned:=0,0,0,0
 for i:=start;i<=end;i++{
  f:=farms.get(farmIndex.get(i))
  if f==nil{continue}
  a,b,c:=stockParts(f,item);available+=a;escrow+=b;installed+=c;scanned++
 }
 return "v1|"+strconv.Itoa(next)+"|"+strconv.Itoa(available)+"|"+strconv.Itoa(escrow)+"|"+strconv.Itoa(installed)+"|"+strconv.Itoa(scanned)
}
func FarmPage(start,limit int)string{
 end,next,ok:=pageRange(start,limit,total);if !ok{return "invalid"}
 out:="v1|"+strconv.Itoa(next)
 for i:=start;i<=end;i++{if owner:=farmIndex.get(i);owner!=address(""){out+="|"+string(owner)}}
 return out
}


// Commercial crop batches share the existing Farmer slots and irrigation can.
// Plant uses one explicit crop kind; subsequent operations derive each kind
// from stored state. All aggregate resources are checked before mutation.
const maxFarmerBatch=3
func farmerBatchPreflight(f *farm,action,item string,mask int,now int64)string{
 if f.profession=="Farmer"&&action=="plant"{return "use PlantLandCropBatch on NFT farmland"}
 slots:=facility(f,"Farmer")
 if mask<=0||mask>=(1<<slots){return "invalid Farmer mask"}
 if action!="plant"&&action!="water"&&action!="fertilize"&&action!="harvest"{return "invalid Farmer batch"}
 count,fee,yield:=0,0,0
 if action=="plant"&&item!="corn"&&item!="vegetables"{i,seed:=namedStockIndex(item);if i<0||seed{return "invalid crop"}}
 for i:=0;i<slots;i++{
  if mask&(1<<i)==0{continue}
  count++
  corn,veg:=f.cornSlots[i],f.vegetableSlots[i]
  if action=="plant"{
   if corn.ready!=0||veg.ready!=0{return "slot occupied"}
   if f.secondary=="Farmer"&&i>0{fee+=secondaryBatchFee}
   continue
  }
  if corn.ready!=0&&veg.ready!=0{return "invalid crop state"}
  p:=corn;if veg.ready!=0{p=veg}
  switch action{
  case "water":if p.ready<=now||p.watered{return "watering unavailable"}
  case "fertilize":if p.ready<=now||p.fertilized{return "fertilizer unavailable"}
  case "harvest":
   if p.ready==0||p.ready>now{return "crop not ready"}
   n:=3
   if veg.ready!=0{
    n=2
    if veg.kind!=""&&veg.kind!="vegetables"{j,seed:=namedStockIndex(veg.kind);if j<0||seed{return "invalid crop state"};n=namedCrop(j).yield}
   }
   if p.fertilized{n++}
   yield+=fieldYield(f,maxLand+i,p.ready,p.watered,p.fertilized,p.care,n,now)
  }
 }
 if count>maxFarmerBatch{return "Farmer batch limit"}
 switch action{
 case "plant":
  if f.coins<fee{return "secondary business maintenance requires Coin"}
  seeds:=f.cornSeeds
  if item=="vegetables"{seeds=f.vegetableSeeds}else if item!="corn"{i,_:=namedStockIndex(item);seeds=f.namedSeeds[i]}
  if seeds<count{return "seed unavailable"}
 case "water":if f.irrigationWater<count{return "refill watering can"}
 case "fertilize":if f.fertilizer<count{return "fertilizer unavailable"}
 case "harvest":if !canStore(f,yield){return "warehouse full"}
 }
 return ""
}
func applyFarmerBatch(owner address,action,item string,mask int,now int64)string{
 f:=requireFarm(owner)
 if err:=farmerBatchPreflight(f,action,item,mask,now);err!=""{return err}
 for i:=0;i<facility(f,"Farmer");i++{
  if mask&(1<<i)==0{continue}
  switch action{
  case "plant":
   if item=="corn"{must(plantCorn(f,i,now))}else{must(plantVegetableKind(f,i,item,now))}
   work(f)
  case "water":must(waterFarmerCrop(f,i,now));work(f)
  case "fertilize":
   if f.cornSlots[i].ready!=0{must(fertilizeCorn(f,i,now))}else{must(fertilizeVegetables(f,i,now))}
   work(f)
  case "harvest":
   points:=2
   if f.cornSlots[i].ready!=0{must(harvestCorn(f,i,now));points=3}else{must(harvestVegetables(f,i,now))}
   work(f);award(owner,0,points,now)
  }
 }
 return ""
}
func PlantFarmerBatch(cur realm,item string,mask int){must(applyFarmerBatch(caller(cur),"plant",item,mask,time.Now().Unix()))}
func WaterFarmerBatch(cur realm,mask int){must(applyFarmerBatch(caller(cur),"water","",mask,time.Now().Unix()))}
func FertilizeFarmerBatch(cur realm,mask int){must(applyFarmerBatch(caller(cur),"fertilize","",mask,time.Now().Unix()))}
func HarvestFarmerBatch(cur realm,mask int){must(applyFarmerBatch(caller(cur),"harvest","",mask,time.Now().Unix()))}
func FarmerBatchLimit()int{return maxFarmerBatch}
