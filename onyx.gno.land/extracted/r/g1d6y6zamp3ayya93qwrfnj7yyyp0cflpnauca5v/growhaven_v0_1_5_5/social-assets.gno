package growhaven_v0_1_5_5

import ("strconv"; "time")

// Fresh-state continuation only. No offline decay and no economic bonus for leisure.
const moodDailyLimit=12
const moodInterval int64=300
func restoreMood(f *farm,activity string,now int64)string{
 amount:=0
 switch activity {case "townFeed":amount=4;case "relax":amount=6;default:return "invalid leisure"}
 day:=now/86400+1
 used:=f.moodRestored;if f.moodDay!=day{used=0}
 if f.happiness>=100||used>=moodDailyLimit||now<f.nextLeisure{return "leisure recovery unavailable"}
 if amount>moodDailyLimit-used{amount=moodDailyLimit-used}
 if amount>100-f.happiness{amount=100-f.happiness}
 f.happiness+=amount;f.moodDay=day;f.moodRestored=used+amount;f.nextLeisure=now+moodInterval
 return ""
}
func Leisure(cur realm,activity string){must(restoreMood(requireFarm(caller(cur)),activity,time.Now().Unix()))}
func Happiness(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+strconv.Itoa(f.happiness)+"|"+strconv.FormatInt(f.nextLeisure,10)
}

// Publicly readable recurring 28-day contribution schedule; finite Coin pool.
const seasonSeconds int64=2419200
const seasonBudget=300
const seasonReward=6
var currentSeason int64=-1
var seasonPaid int
func seasonal(now int64)(int64,string,int,int){
 period:=now/seasonSeconds
 item:="corn";if period%2==1{item="wheat"}
 return period,item,5,seasonReward
}
func completeSeason(f *farm,now int64)string{
 period,item,qty,reward:=seasonal(now)
 if f.seasonClaim==period+1{return "season already completed"}
 paid:=seasonPaid;if currentSeason!=period{paid=0}
 count:=stock(f,item)
 if count==nil||*count<qty||rewardRemaining(paid,seasonBudget,maxSeasonRewardPaid,10,seasonRecycled)<reward||f.coins+f.locked>maxBalance-reward{return "season contribution unavailable"}
 seasonRecycled+=recycledPart(paid,seasonBudget,reward)
 *count-=qty;f.coins+=reward;issueCoin(reward);f.cashFlows[0].grants+=int64(reward);syncWealthRank(f);f.seasonClaim=period+1;currentSeason=period;seasonPaid=paid+reward;return ""
}
func CompleteSeasonalQuest(cur realm){owner:=caller(cur);now:=time.Now().Unix();must(completeSeason(requireFarm(owner),now));award(owner,2,1,now)}
func SeasonalQuest()string{
 period,item,qty,reward:=seasonal(time.Now().Unix())
 paid:=seasonPaid;if currentSeason!=period{paid=0}
 return "v1|"+strconv.FormatInt(period,10)+"|"+item+"|"+strconv.Itoa(qty)+"|"+strconv.Itoa(reward)+"|"+strconv.Itoa(rewardRemaining(paid,seasonBudget,maxSeasonRewardPaid,10,seasonRecycled))+"|"+strconv.FormatInt((period+1)*seasonSeconds,10)
}

// Cows and hens share one unique ID space; ownership is held only in the GRC721 ledger.
const cowCost=24
const maxCows=3
func assetKind(h *hen)string{if h.kind=="cow"||h.kind=="beeColony"{return h.kind};return "hen"}
func buyCow(owner address)(int,string){
 f:=farms.get(owner)
 if f==nil||ranchClassUsage(f,1)>=ranchSpeciesCapacity(f,"cow")||henCount>=maxBalance||f.coins<cowCost{return 0,"cow purchase unavailable"}
 slot:=freeAnimalSlot(f);if slot<0{return 0,"asset capacity"}
 if err:=mintProductive(owner,henCount+1);err!=""{return 0,err}
 f.coins-=cowCost;spendCoin(cowCost);syncWealthRank(f);f.cashFlows[2].investment+=int64(cowCost)
 f.ownedCows++;henCount++;f.animalIDs[slot]=henCount;f.achievements|=16
 hens.set(henCount,&hen{kind:"cow"});return henCount,""
}
func feedCow(owner address,id int,now int64)string{
 h,f:=hens.get(id),farms.get(owner)
 if h==nil||assetKind(h)!="cow"||assetOwner(id)!=owner||f==nil||h.ready!=0||h.listingPrice!=0||f.corn<2{return "cow feed unavailable"}
 if f.profession=="Rancher"||h.care.enabled{return "use FeedLivestock for managed animal"}
 if err:=ranchBatch(f,0);err!=""{return err}
 f.corn-=2;h.ready=now+workDuration(f,120);work(f);return ""
}
func collectCow(owner address,id int,now int64)string{
 h,f:=hens.get(id),farms.get(owner)
 if h!=nil&&h.care.enabled{return collectManagedAnimal(owner,id,"cow",now)}
 if h==nil||assetKind(h)!="cow"||assetOwner(id)!=owner||f==nil||h.ready==0||h.ready>now||!canStore(f,2)||f.milk>maxBalance-2||!canAccrueManure(f,0,2){return "cow collection unavailable"}
 h.ready=0;f.milk+=2;accrueManure(f,0,2);recordPrimaryProduction(f,"Rancher",now);recordDailyWork(f,now);work(f);award(owner,1,1,now);return ""
}
func transferProductive(owner,recipient address,id int)string{
 h:=hens.get(id)
 if h==nil{return "asset missing"}
 if assetKind(h)=="hen"{return transferHen(owner,recipient,id)}
 return transferNFT(owner,owner,recipient,id)
}
func BuyCow(cur realm)int{owner:=caller(cur);f:=requireFarm(owner);if f.coins<cowCost||ranchClassUsage(f,1)>=ranchSpeciesCapacity(f,"cow")||henCount>=maxBalance||freeAnimalSlot(f)<0{panic("cow purchase unavailable")};initProductive(cur);id,err:=buyCow(owner);must(err);if f.profession=="Rancher"{must(enableLivestockCare(owner,id,time.Now().Unix()))};return id}
func FeedCow(cur realm,id int){must(feedCow(caller(cur),id,time.Now().Unix()))}
func CollectCow(cur realm,id int){must(collectCow(caller(cur),id,time.Now().Unix()))}
func AssetDetails(id int)string{
 h:=hens.get(id);if h==nil{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|"+assetKind(h)+"|"+string(assetOwner(id))+"|1|"+strconv.FormatInt(h.ready,10)
}
