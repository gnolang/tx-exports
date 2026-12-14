package growhaven_v0_1_5_5

import ("strconv";"time")

// One timed feed-processing job per Rancher. No parallel stock or free mint.
// Output quantity is conserved through the canonical inventory.
var ranchFeedKinds=[3]string{"hay","poultryFeed","cattleFeed"}
type ranchFeedJob struct{kind string;amount int;ready int64}
func ranchFeedIndex(kind string)int{for i:=0;i<len(ranchFeedKinds);i++{if ranchFeedKinds[i]==kind{return i}};return -1}
type ranchFeedRecipe struct{first,second string;firstQty,secondQty,output int;seconds int64}
func ranchFeedSpec(kind string)ranchFeedRecipe{
 switch kind{
 case "hay":return ranchFeedRecipe{"grass","",2,0,2,60}
 case "poultryFeed":return ranchFeedRecipe{"corn","wheat",1,1,2,90}
 case "cattleFeed":return ranchFeedRecipe{"hay","corn",2,1,2,120}
 }
 return ranchFeedRecipe{}
}
func startRanchFeed(f *farm,kind string,batches int,now int64)string{
 requireStarterProperty(f,"Rancher")
 r:=ranchFeedSpec(kind)
 if f.profession!="Rancher"||batches<1||batches>3||r.output==0||f.ranchFeedJob.ready!=0{return "feed processing unavailable"}
 first:=stock(f,r.first);if first==nil||*first<r.firstQty*batches{return "feed ingredient unavailable"}
 var second *int
 if r.secondQty>0{second=stock(f,r.second);if second==nil||*second<r.secondQty*batches{return "feed ingredient unavailable"}}
 *first-=r.firstQty*batches;if second!=nil{*second-=r.secondQty*batches}
 f.ranchFeedJob=ranchFeedJob{kind:kind,amount:r.output*batches,ready:now+r.seconds*int64(batches)}
 work(f);return ""
}
func collectRanchFeed(f *farm,now int64)string{
 j:=f.ranchFeedJob
 if f.profession!="Rancher"||j.ready==0||now<j.ready||j.amount<1||j.amount>6||!canStore(f,j.amount){return "feed not ready or warehouse full"}
 out:=stock(f,j.kind);if ranchFeedIndex(j.kind)<0||out==nil||*out>maxBalance-j.amount{return "feed inventory limit"}
 *out+=j.amount;f.ranchFeedJob=ranchFeedJob{};recordDailyWork(f,now);work(f);return ""
}
func StartRanchFeed(cur realm,kind string,batches int){must(startRanchFeed(requireFarm(caller(cur)),kind,batches,time.Now().Unix()))}
func CollectRanchFeed(cur realm){must(collectRanchFeed(requireFarm(caller(cur)),time.Now().Unix()))}
func RanchFeedState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"};j:=f.ranchFeedJob
 out:="v1|"+j.kind+","+strconv.Itoa(j.amount)+","+strconv.FormatInt(j.ready,10)
 for i:=0;i<len(ranchFeedKinds);i++{out+="|"+ranchFeedKinds[i]+","+strconv.Itoa(f.ranchFeedGoods[i])}
 return out
}

// Split an established, healthy colony into an owned empty hive. No individual
// bee mint: the new NFT represents half of the actual parent population.
// A seven-day cooldown and a paid supply cost limit reproduction.
const colonySplitCooldown int64=604800
func splitBeeColony(owner address,id,hive int,now int64)(int,string){
 f,h,e:=ownedColony(owner,id);if e!=""{return 0,e}
 c:=projectBeeCare(h.bee,now);i:=hiveSlot(f,hive);parentSlot:=hiveSlot(f,c.hive)
 if parentSlot<0||f.hiveColonies[parentSlot]!=id||i<0||propertyOwner(hive)!=owner||propertyListings.get(hive).price!=0||f.hiveColonies[i]!=0||h.ready!=0||c.waxReady||c.sick||c.health<80||c.strength<80||c.population<1600||c.hunger>35||c.thirst>35||(c.lastSplit!=0&&now<c.lastSplit+colonySplitCooldown){return 0,"colony split unavailable"}
 if f.ownedColonies>=ranchSpeciesCapacity(f,"beeColony")||henCount>=maxBalance||f.sugarSyrup<2||f.coins<10{return 0,"colony split capacity or supplies"}
 slot:=freeAnimalSlot(f);if slot<0{return 0,"asset capacity"}
 child:=henCount+1;if e:=mintProductive(owner,child);e!=""{return 0,e}
 if !pay(f,10){panic("colony split payment")};f.cashFlows[2].investment+=10;f.sugarSyrup-=2
 population:=c.population/2;c.population-=population;c.lastSplit=now;c.strength=clampNeed(c.strength-15);h.bee=c
 henCount=child;f.ownedColonies++;f.animalIDs[slot]=child;f.hiveColonies[i]=child
 hens.set(child,&hen{kind:"beeColony",bee:beeCare{hive:hive,lastUpdate:now,lastSplit:now,health:c.health,population:population,hunger:20,thirst:20,cleanliness:100,strength:70,quality:80}})
 work(f);return child,""
}
func SplitColony(cur realm,id,hive int)int{child,e:=splitBeeColony(caller(cur),id,hive,time.Now().Unix());must(e);return child}
