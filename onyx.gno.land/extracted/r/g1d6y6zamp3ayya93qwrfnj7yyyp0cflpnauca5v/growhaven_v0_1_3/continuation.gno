package growhaven_v0_1_3

import ("strconv"; "time")

// Canonical fresh-state World economy. Prices and timers are provisional.
const maxLand = 24
const maxFacility = 6
const baseWarehouse = 48
const maxWarehouse = 240
const roleCooldown int64 = 86400
const secondaryCost = 80
const secondaryBatchFee = 2
const secondaryMaxSlots = 3
const landCost = 60
const warehouseCost = 40
const facilityCost = 50
const dailyWorkRequired = 2

var issuedCoin int64
var spentCoin int64
func issueCoin(n int){issuedCoin+=int64(n)}
func spendCoin(n int){spentCoin+=int64(n)}
func CoinSupply() string {
 return "v1|"+strconv.FormatInt(issuedCoin,10)+"|"+strconv.FormatInt(spentCoin,10)+"|"+strconv.FormatInt(issuedCoin-spentCoin,10)
}
func landSize(f *farm) int {if f.land==0{return 1};return f.land}
func capacity(f *farm) int {if f.warehouse==0{return baseWarehouse};return f.warehouse}
func inventoryUsed(f *farm) int {
 extra:=0
 for i:=0;i<len(f.namedSeeds);i++{extra+=f.namedSeeds[i]+f.namedProduce[i]}
 for i:=0;i<len(f.ranchFeedGoods);i++{extra+=f.ranchFeedGoods[i]}
 extra+=f.sugarSyrup+f.honey+f.beeswax+f.animalMedicine+f.pesticide+f.cropMedicine+f.straw+f.henManure+f.cowManure
 for i:=0;i<len(f.kitchenGoods);i++{extra+=f.kitchenGoods[i]}
 for i:=0;i<len(f.workshop.goods);i++{extra+=f.workshop.goods[i]}
 return extra+f.seeds+f.wheat+f.cornSeeds+f.corn+f.eggs+f.milk+f.fertilizer+f.wood+f.breakfast+f.tools+f.fences+f.vegetableSeeds+f.vegetables+f.bread+f.soup+f.parts+f.furniture+f.barterLocked+f.orderReserved
}
func canStore(f *farm,n int)bool{return n>=0&&inventoryUsed(f)<=capacity(f)-n}
func validLand(f *farm,i int)bool{return i>=0&&i<landSize(f)}
func pay(f *farm,n int)bool{if n<=0||f.coins<n{return false};f.coins-=n;spendCoin(n);syncWealthRank(f);return true}
func expandLand(f *farm)string{
 if !hasStarterLand(f){return "claim Farmer land NFT first"}
 if landSize(f)>=maxLand||propertyTailListed(f,"land"){return "land limit or reserved expansion"}
 if !pay(f,landCost){return "insufficient coin"}
 f.cashFlows[1].investment+=int64(landCost)
 f.land=landSize(f)+1;f.achievements|=32;return ""
}
func upgradeWarehouse(f *farm)string{
 if capacity(f)>=maxWarehouse{return "warehouse limit"}
 if !pay(f,warehouseCost){return "insufficient coin"}
 f.cashFlows[0].investment+=int64(warehouseCost)
 f.warehouse=capacity(f)+24;return ""
}
func validRole(s string)bool{return s=="Farmer"||s=="Rancher"||s=="Chef"||s=="Craftsman"}
func licensed(f *farm,role string)bool{return f.profession==role||f.secondary==role}
func facility(f *farm,role string)int{
 if !licensed(f,role){return 1}
 if f.secondary==role{return secondaryMaxSlots}
 n:=propertyCapacity(f,role);if n==0{return 3}
 if propertyTailListed(f,role){return n-1}
 return n
}
func upgradeFacility(f *farm,role string)string{
 n:=facility(f,role)
 if f.profession!=role||n>=maxFacility||propertyTailListed(f,role){return "facility unavailable"}
 if !pay(f,facilityCost){return "insufficient coin"}
 f.cashFlows[roleIndex(role)].investment+=int64(facilityCost)
 switch role{
 case "Farmer":f.farmerSlots=n+1
 case "Rancher":f.rancherSlots=n+1
 case "Chef":f.chefSlots=n+1
 case "Craftsman":f.craftSlots=n+1
 }
 return ""
}
// Secondary business pays once per successful commercial batch. Basic slot remains free.
// No time-based debt, offline charge, or fee on collection.
func secondaryFee(f *farm,role string,slot int)string{
 if slot>0&&f.secondary==role{
  if !pay(f,secondaryBatchFee){return "secondary business maintenance requires Coin"}
  f.cashFlows[roleIndex(role)].maintenance+=int64(secondaryBatchFee);recordOperatingCash(f,-int64(secondaryBatchFee),rankNow())
 }
 return ""
}
func SecondaryTerms(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+f.secondary+"|"+strconv.Itoa(secondaryMaxSlots)+"|"+strconv.Itoa(secondaryBatchFee)
}
func idleRole(f *farm,role string)bool{
 if role=="Rancher"&&(ranchActive(f)>0||f.compostReady!=0||f.ranchFeedJob.ready!=0||f.breedingJobs[0].ready!=0||f.breedingJobs[1].ready!=0){return false}
 for i:=0;i<maxFacility;i++{
  if role=="Farmer"&&(f.cornSlots[i].ready!=0||f.vegetableSlots[i].ready!=0){return false}
  if role=="Rancher"&&f.animalSlots[i]!=0{return false}
  if role=="Chef"&&f.chefJobs[i]!=0{return false}
  if role=="Craftsman"&&f.craftJobs[i].ready!=0{return false}
 }
 return true
}
func changeRole(f *farm,role string,now int64)string{
 // Retain the old ABI as an explicit rejection; no primary role mutation.
 return "primary profession change disabled"
}
func secondaryReady(f *farm,now int64)bool{return f.secondaryChanged==0||now>=f.secondaryChanged+roleCooldown}
func secondBusiness(f *farm,role string,now int64)string{
 if f.profession==""||f.secondary!=""||!validRole(role)||role==f.profession||!secondaryReady(f,now){return "second business unavailable"}
 if !pay(f,secondaryCost){return "insufficient coin"}
 f.cashFlows[roleIndex(role)].investment+=int64(secondaryCost)
 f.secondary=role;f.secondaryChanged=now;return ""
}
func closeSecondBusiness(f *farm,now int64)string{
 if f.secondary==""||!secondaryReady(f,now)||!idleRole(f,f.secondary){return "second business close unavailable"}
 f.secondary="";f.secondaryChanged=now;return ""
}
func replaceSecondBusiness(f *farm,role string,now int64)string{
 if f.secondary==""||!validRole(role)||role==f.profession||role==f.secondary||!secondaryReady(f,now)||!idleRole(f,f.secondary){return "second business change unavailable"}
 if !pay(f,secondaryCost){return "insufficient coin"}
 f.cashFlows[roleIndex(role)].investment+=int64(secondaryCost)
 f.secondary=role;f.secondaryChanged=now;return ""
}
func recoverSeed(f *farm,now int64)string{
 day:=now/86400+1
 if f.recoveryDay==day||f.coins>=4||f.seeds>0||f.wheat>0||!canStore(f,1){return "recovery unavailable"}
 f.recoveryDay=day;f.seeds++;return ""
}
func gatherWood(f *farm,now int64)string{
 if now<f.woodReady||!canStore(f,2){return "wood unavailable"}
 f.wood+=2;f.woodReady=now+woodTripDuration(f);work(f);return ""
}
func startMeal(f *farm,slot int,now int64)string{
 return startRecipe(f,slot,"breakfast",now)
}
func finishMeal(f *farm,slot int,now int64)string{
 if slot<0||slot>=facility(f,"Chef")||f.chefJobs[slot]==0||f.chefJobs[slot]>now||!canStore(f,1){return "meal not ready or warehouse full"}
 item:=f.chefRecipes[slot];if item==""{return "invalid meal job"}
 out:=stock(f,item);if out==nil{return "invalid meal output"}
 *out++;f.achievements|=8;f.chefJobs[slot]=0;f.chefRecipes[slot]="";recordPrimaryProduction(f,"Chef",now);recordDailyWork(f,now);work(f);return ""
}
type craftJob struct{ready int64;item string}
func startCraft(f *farm,slot int,item string,now int64)string{
 requireStarterProperty(f,"Craftsman")
 if item=="fence"&&(f.profession!="Craftsman"||!hasStarterProperty(f)){return "primary Craftsman title required"}
 r:=recipeFor(item)
 if r.role!="Craftsman"{return "invalid recipe"}
 if i:=farmToolIndex(item);i>=0{
  if f.profession!="Craftsman"{return "primary Craftsman required"}
  if f.farmToolIDs[i]!=0{return "tool portfolio full"}
  for j:=0;j<facility(f,"Craftsman");j++{if f.craftJobs[j].ready!=0&&f.craftJobs[j].item==item{return "tool already in production"}}
 }
 if r.commercial&&!licensed(f,"Craftsman"){return "commercial recipe requires Craftsman"}
 if slot<0||slot>=facility(f,"Craftsman")||f.craftJobs[slot].ready!=0||!craftInputsAvailable(f,item,1){return "craft unavailable"}
 if err:=secondaryFee(f,"Craftsman",slot);err!=""{return err}
 consumeCraftInputs(f,item)
 f.craftJobs[slot]=craftJob{ready:now+craftsmanWorkDuration(f,item,r.duration),item:item};work(f);return ""
}
func finishCraft(f *farm,slot int,now int64)string{
 if slot<0||slot>=facility(f,"Craftsman"){return "invalid slot"}
 j:=f.craftJobs[slot]
 if j.ready==0||j.ready>now||!canStore(f,1){return "craft not ready or warehouse full"}
 if j.item=="fence"{return "use FinishFenceNFT"}
 if farmToolIndex(j.item)>=0{return "use FinishFarmTool for NFT output"}
 out:=stock(f,j.item);if out==nil||*out>=maxBalance{return "invalid craft output"};*out++
 f.craftJobs[slot]=craftJob{};f.achievements|=64;recordPrimaryProduction(f,"Craftsman",now);recordDailyWork(f,now);work(f);return ""
}
func consumeMeal(f *farm)string{
 if f.breakfast<1||(f.satiety==100&&f.hydration==100){return "meal unavailable"}
 f.breakfast--;f.satiety=clampNeed(f.satiety+35);f.hydration=clampNeed(f.hydration+15);return ""
}
func ExpandLand(cur realm){owner:=caller(cur);f:=requireFarm(owner);if landSize(f)>=maxLand||f.coins<landCost||propertySequence>=maxBalance{panic("land expansion unavailable")};initProperty(cur);must(buyProperty(owner,"land"))}
func UpgradeWarehouse(cur realm){must(upgradeWarehouse(requireFarm(caller(cur))))}
func UpgradeFacility(cur realm,role string){owner:=caller(cur);f:=requireFarm(owner);if !validRole(role)||f.profession!=role||facility(f,role)>=maxFacility||f.coins<facilityCost||propertySequence>=maxBalance{panic("facility upgrade unavailable")};initProperty(cur);must(buyProperty(owner,role))}
func ChangeProfession(cur realm,role string){must(changeRole(requireFarm(caller(cur)),role,time.Now().Unix()))}
func OpenSecondBusiness(cur realm,role string){must(secondBusiness(requireFarm(caller(cur)),role,time.Now().Unix()))}
func CloseSecondBusiness(cur realm){must(closeSecondBusiness(requireFarm(caller(cur)),time.Now().Unix()))}
func ChangeSecondBusiness(cur realm,role string){must(replaceSecondBusiness(requireFarm(caller(cur)),role,time.Now().Unix()))}
func RecoverCapital(cur realm){must(recoverSeed(requireFarm(caller(cur)),time.Now().Unix()))}
func GatherWood(cur realm){must(gatherWood(requireFarm(caller(cur)),time.Now().Unix()))}
func StartMeal(cur realm,slot int){must(startMeal(requireFarm(caller(cur)),slot,time.Now().Unix()))}
func FinishMeal(cur realm,slot int){must(finishMeal(requireFarm(caller(cur)),slot,time.Now().Unix()))}
func StartCraft(cur realm,slot int,item string){must(startCraft(requireFarm(caller(cur)),slot,item,time.Now().Unix()))}
func FinishCraft(cur realm,slot int){must(finishCraft(requireFarm(caller(cur)),slot,time.Now().Unix()))}
func EatMeal(cur realm){must(consumeMeal(requireFarm(caller(cur))))}
func LandState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1|"+strconv.Itoa(landSize(f))
 for i:=0;i<landSize(f);i++{p:=f.plots[i];out+="|"+strconv.FormatInt(p.ready,10)+","+strconv.FormatBool(p.watered)}
 return out
}
func BusinessState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+f.profession+"|"+f.secondary+"|"+strconv.Itoa(capacity(f))+","+strconv.Itoa(inventoryUsed(f))+","+strconv.Itoa(f.wood)+","+strconv.Itoa(f.breakfast)+","+strconv.Itoa(f.tools)+","+strconv.Itoa(f.fences)
}
func FacilityState(owner address,role string)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"};if !validRole(role){return "invalid"}
 out:="v1|"+strconv.Itoa(facility(f,role))
 for i:=0;i<facility(f,role);i++{
  switch role{
  case "Farmer":p:=f.cornSlots[i];out+="|"+strconv.FormatInt(p.ready,10)+","+strconv.FormatBool(p.fertilized)
  case "Rancher":out+="|"+strconv.FormatInt(f.animalSlots[i],10)
  case "Chef":out+="|"+strconv.FormatInt(f.chefJobs[i],10)
  case "Craftsman":p:=f.craftJobs[i];out+="|"+strconv.FormatInt(p.ready,10)+","+p.item
  }
 }
 return out
}

// Item escrow reserves warehouse space until completion/refund.
type barter struct{maker address;taker address;give string;want string;giveQty int;wantQty int;deadline int64;status string}
var barters barterTable
var barterCount int
func createBarter(owner address,give,want string,giveQty,wantQty int,ttl,now int64)(int,string){
 f:=farms.get(owner)
 if f==nil||give==want||!tradeItem(give)||!tradeItem(want)||giveQty<1||giveQty>100||wantQty<1||wantQty>100||ttl<60||ttl>604800||countActiveIDs(f.makerBarterIDs[:])>=10||barterCount>=maxBalance{return 0,"invalid barter"}
 from:=stock(f,give);if from==nil||*from<giveQty{return 0,"insufficient goods"}
 if f.barterItems==nil{f.barterItems=make(map[string]int)}
 *from-=giveQty;f.barterLocked+=giveQty;f.barterItems[give]+=giveQty;barterCount++
 insertActiveID(f.makerBarterIDs[:],barterCount)
 barters.set(barterCount,&barter{maker:owner,give:give,want:want,giveQty:giveQty,wantQty:wantQty,deadline:now+ttl,status:"OPEN"})
 return barterCount,""
}
func acceptBarter(owner address,id int,now int64)string{
 b:=barters.get(id)
 if b==nil||b.status!="OPEN"||now>=b.deadline||owner==b.maker{return "barter unavailable"}
 a,c:=farms.get(b.maker),farms.get(owner);if a==nil||c==nil{return "claim first"}
 from,to,receive:=stock(c,b.want),stock(c,b.give),stock(a,b.want)
 if from==nil||to==nil||receive==nil||*from<b.wantQty||a.barterLocked<b.giveQty||a.barterItems[b.give]<b.giveQty||inventoryUsed(a)-b.giveQty+b.wantQty>capacity(a)||inventoryUsed(c)-b.wantQty+b.giveQty>capacity(c){return "insufficient goods or capacity"}
 *from-=b.wantQty;*receive+=b.wantQty;*to+=b.giveQty;a.barterLocked-=b.giveQty;a.barterItems[b.give]-=b.giveQty
 removeActiveID(a.makerBarterIDs[:],id)
 b.taker=owner;b.status="COMPLETED";scoreTradeWithFarms(b.maker,owner,a,c,now);return ""
}
func closeBarter(owner address,id int,now int64,expire bool)string{
 b:=barters.get(id);if b==nil||b.status!="OPEN"{return "barter unavailable"}
 if expire{if now<b.deadline{return "not expired"}}else if owner!=b.maker||now>=b.deadline{return "cancel unavailable"}
 f:=farms.get(b.maker);if f==nil||f.barterLocked<b.giveQty||f.barterItems[b.give]<b.giveQty{return "invalid escrow"}
 to:=stock(f,b.give);if to==nil{return "invalid stock"}
 removeActiveID(f.makerBarterIDs[:],id)
 f.barterLocked-=b.giveQty;f.barterItems[b.give]-=b.giveQty;*to+=b.giveQty
 if expire{b.status="EXPIRED"}else{b.status="CANCELLED"};return ""
}
func CreateBarter(cur realm,give,want string,giveQty,wantQty int,ttl int64)int{id,err:=createBarter(caller(cur),give,want,giveQty,wantQty,ttl,time.Now().Unix());must(err);return id}
func AcceptBarter(cur realm,id int){must(acceptBarter(caller(cur),id,time.Now().Unix()))}
func CancelBarter(cur realm,id int){must(closeBarter(caller(cur),id,time.Now().Unix(),false))}
func ExpireBarter(cur realm,id int){must(closeBarter(caller(cur),id,time.Now().Unix(),true))}
func BarterCount()int{return barterCount}
func Barter(id int)string{
 b:=barters.get(id);if b==nil{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|"+b.status+"|"+string(b.maker)+"|"+b.give+"|"+strconv.Itoa(b.giveQty)+"|"+b.want+"|"+strconv.Itoa(b.wantQty)+"|"+strconv.FormatInt(b.deadline,10)
}

// Daily and community quests have distinct bounded budgets; no player trade mints Coin.
var questDay int64
var questPaid int
var communityPaid int
const questDailyBudget = 100
const communityDailyBudget = 100
// Additional rewards are limited to distinct shares of actual Coin sinks.
// Baseline budgets remain; extra claims cannot exceed the recycled allowance.
const maxDailyRewardPaid=3000000
const maxCommunityRewardPaid=4000000
const maxSeasonRewardPaid=6000000
var dailyRecycled int64
var communityRecycled int64
var seasonRecycled int64
func recycleAvailable(share int64,used int64)int64{
 eligible:=spentCoin-convertedCoin;if eligible<=0{return 0}
 allowed:=(eligible/100)*share+(eligible%100)*share/100
 if allowed<=used{return 0};return allowed-used
}
func rewardRemaining(paid,base,ceiling int,share,used int64)int{
 if paid>=ceiling{return 0}
 baseline:=base-paid;if baseline<0{baseline=0}
 remaining:=int64(ceiling-paid);extra:=recycleAvailable(share,used)
 if int64(baseline)>=remaining{return int(remaining)}
 if extra>remaining-int64(baseline){return int(remaining)}
 return baseline+int(extra)
}
func recycledPart(paid,base,reward int)int64{
 remaining:=base-paid;if remaining<0{remaining=0};if remaining>=reward{return 0};return int64(reward-remaining)
}
func RewardTreasury()string{
 return "v1|"+strconv.FormatInt(spentCoin,10)+"|"+strconv.FormatInt(dailyRecycled,10)+","+strconv.FormatInt(communityRecycled,10)+","+strconv.FormatInt(seasonRecycled,10)+"|"+strconv.FormatInt(recycleAvailable(25,dailyRecycled),10)+","+strconv.FormatInt(recycleAvailable(15,communityRecycled),10)+","+strconv.FormatInt(recycleAvailable(10,seasonRecycled),10)
}
func completeQuest(f *farm,kind string,now int64)string{
 day:=now/86400+1
 reward,paid,base,ceiling:=3,questPaid,questDailyBudget,maxDailyRewardPaid
 share,used:=int64(25),dailyRecycled
 if kind=="daily"{
  if f.dailyQuestDay==day||dailyWorkProgress(f,now)<dailyWorkRequired{return "daily work incomplete or already claimed"}
 }else if kind=="community"{
  if f.communityQuestDay==day||f.wood<3{return "community contribution unavailable"}
  reward,paid,base,ceiling=4,communityPaid,communityDailyBudget,maxCommunityRewardPaid
  share,used=15,communityRecycled
 }else{return "invalid quest"}
 if questDay!=day{paid=0}
 if rewardRemaining(paid,base,ceiling,share,used)<reward||f.coins+f.locked>maxBalance-reward{return "quest unavailable"}
 recycled:=recycledPart(paid,base,reward)
 if questDay!=day{questPaid=0;communityPaid=0;questDay=day}
 if kind=="community"{f.wood-=3}
 f.coins+=reward;issueCoin(reward);f.cashFlows[0].grants+=int64(reward);syncWealthRank(f)
 if kind=="daily"{f.dailyQuestDay=day;questPaid+=reward;dailyRecycled+=recycled}else{f.communityQuestDay=day;communityPaid+=reward;communityRecycled+=recycled};return ""
}
func CompleteQuest(cur realm,kind string){owner:=caller(cur);now:=time.Now().Unix();must(completeQuest(requireFarm(owner),kind,now));if kind=="community"{award(owner,2,1,now)}}
func QuestBudget()string{
 day:=time.Now().Unix()/86400+1;daily,community:=questRemaining(day)
 return "v1|"+strconv.FormatInt(day,10)+"|"+strconv.Itoa(daily+community)
}

func questRemaining(day int64)(int,int){
 dp,cp:=0,0;if questDay==day{dp=questPaid;cp=communityPaid}
 return rewardRemaining(dp,questDailyBudget,maxDailyRewardPaid,25,dailyRecycled),rewardRemaining(cp,communityDailyBudget,maxCommunityRewardPaid,15,communityRecycled)
}
func QuestState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 now:=time.Now().Unix();day:=now/86400+1
 daily,community:=questRemaining(day)
 period,_,_,_:=seasonal(now)
 return "v1|"+strconv.FormatInt((now/86400+1)*86400,10)+"|"+strconv.Itoa(daily)+"|"+strconv.Itoa(community)+"|"+strconv.FormatBool(f.dailyQuestDay==day)+"|"+strconv.FormatBool(f.communityQuestDay==day)+"|"+strconv.FormatBool(f.seasonClaim==period+1)
}


// A daily task counts successful, timed production completions from this farm.
// Buying goods or moving escrow does not count; progress saturates at the target.
func dailyWorkProgress(f *farm,now int64)int{
 if f.dailyWorkDay!=now/86400+1{return 0}
 return f.dailyWorkCount
}
func recordDailyWork(f *farm,now int64){
 day:=now/86400+1
 if f.dailyWorkDay!=day{f.dailyWorkDay=day;f.dailyWorkCount=0}
 if f.dailyWorkCount<dailyWorkRequired{f.dailyWorkCount++}
}
func DailyTask(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 now:=time.Now().Unix();day:=now/86400+1
 return "v1|"+strconv.Itoa(dailyWorkProgress(f,now))+"|"+strconv.Itoa(dailyWorkRequired)+"|3|"+strconv.FormatBool(f.dailyQuestDay==day)
}
func BusinessTerms(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 next:=int64(0);if f.secondaryChanged!=0{next=f.secondaryChanged+roleCooldown}
 return "v1|"+strconv.Itoa(secondaryCost)+"|"+strconv.Itoa(secondaryMaxSlots)+"|"+strconv.Itoa(secondaryBatchFee)+"|"+strconv.FormatInt(next,10)+"|"+strconv.FormatBool(f.secondary!=""&&idleRole(f,f.secondary))
}
func WorldRules()string{
 return "v1|"+strconv.Itoa(landCost)+","+strconv.Itoa(maxLand)+"|"+strconv.Itoa(warehouseCost)+","+strconv.Itoa(baseWarehouse)+","+strconv.Itoa(maxWarehouse)+"|"+strconv.Itoa(facilityCost)+","+strconv.Itoa(maxFacility)+"|"+strconv.FormatInt(roleCooldown,10)
}

// Actual Coin receipts/payments, not accrued accounting profit. Product sales
// and purchases follow commodity categories regardless of the player's license.
// General includes initial grants, quests and shared warehouse investment.
type cashFlow struct{
 grants int64
 npcSales int64
 playerSales int64
 npcPurchases int64
 playerPurchases int64
 investment int64
 maintenance int64
}
func roleIndex(role string)int{
 switch role{case "Farmer":return 1;case "Rancher":return 2;case "Chef":return 3;case "Craftsman":return 4};return 0
}
func commodityRole(item string)int{
 if workshopItemIndex(item)>=0{return 4}
 if ranchFeedIndex(item)>=0{return 2}
 if kitchenItemIndex(item)>=0 {if item=="water"{return 0};return 3}
 i,_:=namedStockIndex(item);if i>=0{return 1}
 switch item{
 case "seed","wheat","cornSeed","corn","vegetableSeed","vegetables","pesticide","cropMedicine","straw":return 1
 case "eggs","milk","fertilizer","henManure","cowManure","animalMedicine","honey","beeswax","sugarSyrup":return 2
 case "breakfast","bread","soup":return 3
 case "wood","tool","parts","fence","furniture":return 4
 };return 0
}
func flowNet(c cashFlow)int64{return c.grants+c.npcSales+c.playerSales-c.npcPurchases-c.playerPurchases-c.investment-c.maintenance}
func flowRow(c cashFlow)string{
 return strconv.FormatInt(c.grants,10)+","+strconv.FormatInt(c.npcSales,10)+","+strconv.FormatInt(c.playerSales,10)+","+strconv.FormatInt(c.npcPurchases,10)+","+strconv.FormatInt(c.playerPurchases,10)+","+strconv.FormatInt(c.investment,10)+","+strconv.FormatInt(c.maintenance,10)+","+strconv.FormatInt(flowNet(c),10)
}
// v1|role,grants,npcSales,playerSales,npcPurchases,playerPurchases,investment,maintenance,net|...
// Final row: net,spendable,locked. Escrow creation/refund is not revenue/expense.
func BusinessCashFlow(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 labels:=[5]string{"General","Farmer","Rancher","Chef","Craftsman"};out:="v1";net:=int64(0)
 for i:=0;i<5;i++{c:=f.cashFlows[i];out+="|"+labels[i]+","+flowRow(c);net+=flowNet(c)}
 return out+"|"+strconv.FormatInt(net,10)+","+strconv.Itoa(f.coins)+","+strconv.Itoa(f.locked)
}

// Active barter discovery and maker history use bounded scans as orders do.
// The taker is recorded on successful acceptance so both players can find
// completed barter history. No extra balance or escrow authority is added.
func barterPage(start,limit int,item string,owner address,now int64)string{return barterLedgerPage(start,limit,item,owner,now,false)}
func barterLedgerPage(start,limit int,item string,owner address,now int64,all bool)string{
 if item!=""&&!tradeItem(item){return "invalid"}
 end,next,ok:=pageRange(start,limit,barterCount);if !ok{return "invalid"}
 out:="v1|"+strconv.Itoa(next)
 for id:=start;id<=end;id++{
  b:=barters.get(id);if b==nil||(item!=""&&b.want!=item&&b.give!=item){continue}
  if !all{
   if owner==address(""){if b.status!="OPEN"||now>=b.deadline{continue}}else if b.maker!=owner&&b.taker!=owner{continue}
  }
  out+="|"+strconv.Itoa(id)+","+b.status+","+string(b.maker)+","+string(b.taker)+","+b.give+","+strconv.Itoa(b.giveQty)+","+b.want+","+strconv.Itoa(b.wantQty)+","+strconv.FormatInt(b.deadline,10)
 }
 return out
}
func MarketBarters(start,limit int,item string)string{return barterPage(start,limit,item,address(""),time.Now().Unix())}
func OwnerBarters(owner address,start,limit int)string{
 if !owner.IsValid(){return "invalid"}
 return barterPage(start,limit,"",owner,time.Now().Unix())
}
func BarterParticipant(id int)string{
 b:=barters.get(id);if b==nil{return "missing"}
 return "v1|"+string(b.maker)+"|"+string(b.taker)
}


// Batch existing business operations without creating new production rules.
const maxBusinessBatch=3
func businessBatchPreflight(f *farm,role,action,item string,mask int,now int64)string{
 if role!="Rancher"&&role!="Chef"&&role!="Craftsman"{return "invalid batch role"}
 if action!="start"&&action!="finish"{return "invalid business action"}
 if role=="Rancher"&&action=="start"&&f.profession=="Rancher"{return "primary Rancher requires owned livestock NFT"}
 slots:=facility(f,role)
 if mask<=0||mask>=(1<<slots){return "invalid business mask"}
 count,fee:=0,0
 active:=0;if role=="Rancher"{active=ranchActive(f)}
 r:=recipeFor(item)
 if action=="start"&&role!="Rancher"&&(r.role!=role||(r.commercial&&!licensed(f,role))){return "recipe unavailable"}
 for i:=0;i<slots;i++{
  if mask&(1<<i)==0{continue}
  count++
  ready:=int64(0)
  switch role{case "Rancher":ready=f.animalSlots[i];case "Chef":ready=f.chefJobs[i];case "Craftsman":ready=f.craftJobs[i].ready}
  if action=="start"{
   if ready!=0{return "slot occupied"}
   if f.secondary==role&&(i>0||(role=="Rancher"&&active+count>1)){fee+=secondaryBatchFee}
  }else{
   if ready==0||ready>now{return "job not ready"}
   if role=="Chef"&&recipeFor(f.chefRecipes[i]).role!="Chef"{return "invalid meal output"}
   if role=="Craftsman"&&(recipeFor(f.craftJobs[i].item).role!="Craftsman"||(farmToolIndex(f.craftJobs[i].item)>=0||f.craftJobs[i].item=="fence")){return "invalid batch output; NFTs settle individually"}
  }
 }
 if count>maxBusinessBatch{return "business batch limit"}
 if action=="start"&&role=="Craftsman"&&farmToolIndex(item)>=0&&(f.profession!="Craftsman"||count!=1){return "NFT tools require one primary Craftsman job"}
 if action=="start"{
  if f.coins<fee{return "secondary business maintenance requires Coin"}
  switch role{
  case "Rancher":if active+count>slots||f.corn<count{return "ranch feed or shared capacity unavailable"}
  case "Chef":if k:=kitchenRecipeFor(item);k.duration>0{if !kitchenInputsAvailable(f,k,count){return "meal inputs unavailable"}}else if f.wheat<r.wheat*count||f.eggs<r.eggs*count||f.milk<r.milk*count||vegetableTotal(f)<r.vegetables*count{return "meal inputs unavailable"}
  case "Craftsman":if !craftInputsAvailable(f,item,count){return "craft inputs unavailable"}
  }
 }else{
  amount:=count;if role=="Rancher"{amount=count*3;if f.eggs>maxBalance-count*2||f.milk>maxBalance-count{return "inventory limit"}}
  if !canStore(f,amount){return "warehouse full"}
 }
 return ""
}
func applyBusinessBatch(owner address,role,action,item string,mask int,now int64)string{
 f:=requireFarm(owner)
 if err:=businessBatchPreflight(f,role,action,item,mask,now);err!=""{return err}
 for i:=0;i<facility(f,role);i++{
  if mask&(1<<i)==0{continue}
  switch role{
  case "Rancher":
   if action=="start"{must(feed(f,i,now));work(f)}else{must(collect(f,i,now));work(f);award(owner,1,1,now)}
  case "Chef":
   if action=="start"{must(startRecipe(f,i,item,now))}else{must(finishMeal(f,i,now))}
  case "Craftsman":
   if action=="start"{must(startCraft(f,i,item,now))}else{must(finishCraft(f,i,now))}
  }
 }
 return ""
}
func FeedBatch(cur realm,mask int){must(applyBusinessBatch(caller(cur),"Rancher","start","",mask,time.Now().Unix()))}
func CollectBatch(cur realm,mask int){must(applyBusinessBatch(caller(cur),"Rancher","finish","",mask,time.Now().Unix()))}
func StartRecipeBatch(cur realm,item string,mask int){must(applyBusinessBatch(caller(cur),"Chef","start",item,mask,time.Now().Unix()))}
func FinishMealBatch(cur realm,mask int){must(applyBusinessBatch(caller(cur),"Chef","finish","",mask,time.Now().Unix()))}
func StartCraftBatch(cur realm,item string,mask int){must(applyBusinessBatch(caller(cur),"Craftsman","start",item,mask,time.Now().Unix()))}
func FinishCraftBatch(cur realm,mask int){must(applyBusinessBatch(caller(cur),"Craftsman","finish","",mask,time.Now().Unix()))}
func BusinessBatchLimit()int{return maxBusinessBatch}

func BarterLedgerPage(start,limit int)string{return barterLedgerPage(start,limit,"",address(""),0,true)}

// Economy diagnostics are derived from canonical supply counters and current
// prices. These are exposure bounds, not automatic emission authorizations.
func maxNPCSalePrice()int{
 n:=0
 for _,item:=range []string{"vegetables","wheat","corn","eggs","milk","wood","bread","breakfast","soup","tool","fence","parts","furniture"}{
  if p:=npcPrice(item,false);p>n{n=p}
 }
 for i:=0;i<namedCropCount;i++{if p:=npcPrice(namedCrop(i).name,false);p>n{n=p}}
 return n
}
// v1|issued|spent|circulating|converted|eligibleRecycling
func EconomySupplyAudit()string{
 eligible:=spentCoin-convertedCoin;if eligible<0{eligible=0}
 return "v1|"+strconv.FormatInt(issuedCoin,10)+"|"+strconv.FormatInt(spentCoin,10)+"|"+strconv.FormatInt(issuedCoin-spentCoin,10)+"|"+strconv.FormatInt(convertedCoin,10)+"|"+strconv.FormatInt(eligible,10)
}
// v1|maxUnitSalePrice|farmerDailyUpperBound|otherDailyUpperBound|worldDailyUpperBound
// The final field conservatively assumes every existing farm has Farmer quota.
// New farms and other faucets are excluded; this is NOT a global hard cap.
func NPCEconomyExposure()string{
 p:=maxNPCSalePrice()
 return "v1|"+strconv.Itoa(p)+"|"+strconv.Itoa(p*farmerNPCSellLimit)+"|"+strconv.Itoa(p*npcSellLimit)+"|"+strconv.FormatInt(int64(total)*int64(p)*int64(farmerNPCSellLimit),10)
}
