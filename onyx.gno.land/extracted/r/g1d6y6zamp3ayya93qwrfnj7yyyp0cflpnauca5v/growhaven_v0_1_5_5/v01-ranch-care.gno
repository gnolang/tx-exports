package growhaven_v0_1_5_5

import ("strconv";"time")

// Managed livestock remains in the same GH_ASSET record. Legacy animals can
// enter the care lifecycle only when idle; once enabled, legacy feeding/batch
// shortcuts are rejected. No separate economic production ledger.
type animalCare struct{
 enabled,male bool
 matureAt,lastBreed int64
 growthFeeds int
 started,lastUpdate,fedUntil,wateredUntil,manureReady int64
 health,hunger,thirst,happiness,cleanliness,quality int
 manureAmount int
 sick bool
}
const livestockCareStep int64=300
const livestockWaterCap=12
func livestockKindIndex(kind string)int{if kind=="hen"{return 0};if kind=="cow"{return 1};return -1}
func managedAnimal(owner address,id int)(*farm,*hen,string){
 f,h:=farms.get(owner),hens.get(id)
 if f==nil||f.profession!="Rancher"||h==nil||assetKind(h)=="beeColony"||assetOwner(id)!=owner||h.listingPrice!=0{return nil,nil,"Rancher-owned unlisted animal required"}
 return f,h,""
}
func enableLivestockCare(owner address,id int,now int64)string{
 _,h,e:=managedAnimal(owner,id);if e!=""{return e}
 if h.ready!=0||h.care.enabled{return "animal care unavailable"}
 h.care=animalCare{enabled:true,started:now,lastUpdate:now,health:100,hunger:20,thirst:20,happiness:100,cleanliness:100,quality:100}
 return ""
}
func EnableLivestockCare(cur realm,id int){must(enableLivestockCare(caller(cur),id,time.Now().Unix()))}

// Lazy bounded progression: read projections do not mutate. At most one
// day of neglect is applied per update; no loops over elapsed time.
func projectedAnimalCare(c animalCare,now int64)animalCare{
 if !c.enabled||now<=c.lastUpdate{return c}
 steps:=int((now-c.lastUpdate)/livestockCareStep)
 if steps<1{return c}
 if steps>288{steps=288}
 c.lastUpdate=now-(now-c.lastUpdate)%livestockCareStep
 c.hunger=clampNeed(c.hunger+steps*5)
 c.thirst=clampNeed(c.thirst+steps*7)
 c.cleanliness=clampNeed(c.cleanliness-steps*2)
 if c.hunger>=75||c.thirst>=75||c.cleanliness<=30{c.health=clampNeed(c.health-steps*3);c.happiness=clampNeed(c.happiness-steps*2)}
 if c.health<=55||c.cleanliness<=20{c.sick=true}
 c.quality=clampNeed((c.health+c.cleanliness+100-c.hunger+100-c.thirst)/4)
 return c
}
func refillLivestockWater(f *farm,kind string,amount int)string{
 i:=livestockKindIndex(kind)
 if f.profession!="Rancher"||i<0||amount<1||amount>livestockTroughCapacity(f,i)-f.ranchWater[i]{return "trough capacity"}
 water:=stock(f,"water");if water==nil||*water<amount{return "water unavailable"}
 *water-=amount;f.ranchWater[i]+=amount;return ""
}
func FillLivestockWater(cur realm,kind string,amount int){must(refillLivestockWater(requireFarm(caller(cur)),kind,amount))}
func waterLivestock(owner address,id int,now int64)string{
 f,h,e:=managedAnimal(owner,id);if e!=""{return e}
 c:=projectedAnimalCare(h.care,now);i:=livestockKindIndex(assetKind(h))
 if !c.enabled||i<0||f.ranchWater[i]<1||now<c.wateredUntil{return "animal water unavailable"}
 f.ranchWater[i]--;c.thirst=0;c.wateredUntil=now+300;h.care=c;work(f);return ""
}
func WaterLivestock(cur realm,id int){must(waterLivestock(caller(cur),id,time.Now().Unix()))}
func livestockFeedTerms(kind,feed string)(int,int){
 if kind=="hen"{switch feed{case "corn":return 1,100;case "wheat":return 2,85;case "poultryFeed":return 1,100}}
 if kind=="cow"{switch feed{case "corn":return 2,100;case "grass":return 2,90;case "straw":return 3,75;case "hay":return 2,90;case "cattleFeed":return 1,100}}
 return 0,0
}
func feedLivestock(owner address,id int,feed string,now int64)string{
 requireStarterProperty(farms.get(owner),"Rancher")
 f,h,e:=managedAnimal(owner,id);if e!=""{return e}
 c:=projectedAnimalCare(h.care,now);kind:=assetKind(h);n,nutrition:=livestockFeedTerms(kind,feed);stocked:=stock(f,feed)
 if !c.enabled||h.ready!=0||c.manureReady!=0||c.sick||c.health<40||c.thirst>35||now>=c.wateredUntil||now<c.fedUntil||n<1||stocked==nil||*stocked<n{return "livestock feed or care unavailable"}
 if !ranchManagedSlotAvailable(f,kind){return "ranch capacity unavailable"}
 *stocked-=n;c.hunger=0;c.fedUntil=now+120
 if c.male||!animalMature(c,now)||animalBreedingLocked(f,id){
  if c.matureAt!=0&&c.growthFeeds<3{c.growthFeeds++}
  c.manureReady=now+30;c.manureAmount=1;if kind=="cow"{c.manureAmount=2}
  c.cleanliness=clampNeed(c.cleanliness-8);h.care=c;work(f);return ""
 }
 c.quality=clampNeed((nutrition+c.health+c.cleanliness+100-c.thirst)/4)
 duration:=int64(60);manure:=1
 if kind=="cow"{duration=120;manure=2}
 if nutrition<90{duration+=20}
 h.ready=now+workDuration(f,duration);c.manureReady=now+30;c.manureAmount=manure
 c.cleanliness=clampNeed(c.cleanliness-8);h.care=c;work(f);return ""
}
func FeedLivestock(cur realm,id int,feed string){must(feedLivestock(caller(cur),id,feed,time.Now().Unix()))}
func collectManagedAnimal(owner address,id int,kind string,now int64)string{
 f,h,e:=managedAnimal(owner,id);if e!=""{return e}
 if assetKind(h)!=kind||!h.care.enabled||h.care.male||!animalMature(h.care,now)||h.ready==0||now<h.ready{return "livestock not ready"}
 c:=projectedAnimalCare(h.care,now);n:=2
 if c.sick||c.quality<60||c.health<55{n=1}
 item:="eggs";if kind=="cow"{item="milk"}
 out:=stock(f,item)
 if out==nil||!canStore(f,n)||*out>maxBalance-n{return "warehouse full"}
 *out+=n;h.ready=0;h.care=c;recordPrimaryProduction(f,"Rancher",now);recordDailyWork(f,now);work(f)
 tool:="eggBasket";if kind=="cow"{tool="milkBucket"}
 if useFarmTool(f,tool){f.energy=clampNeed(f.energy+2)}
 applyLivestockTrait(f,h,id)
 award(owner,1,1,now);return ""
}
// Manure has its own timer, can be collected before or after milk/eggs, and
// consumes the same paid-feed cycle exactly once. Raw manure enters shared stock.
func collectAnimalManure(owner address,id int,now int64)string{
 f,h,e:=managedAnimal(owner,id);if e!=""{return e}
 c:=projectedAnimalCare(h.care,now)
 if !c.enabled||c.manureReady==0||now<c.manureReady||c.manureAmount<1||c.manureAmount>2||!canStore(f,c.manureAmount){return "animal manure unavailable"}
 item:="henManure";if assetKind(h)=="cow"{item="cowManure"}
 out:=stock(f,item);if out==nil||*out>maxBalance-c.manureAmount{return "inventory limit"}
 *out+=c.manureAmount;c.manureAmount=0;c.manureReady=0;c.cleanliness=clampNeed(c.cleanliness+10)
 if useFarmTool(f,"manureShovel"){c.cleanliness=clampNeed(c.cleanliness+10)}
 h.care=c;work(f);return ""
}
func CollectAnimalManure(cur realm,id int){must(collectAnimalManure(caller(cur),id,time.Now().Unix()))}
func careLivestock(owner address,id int,action string,now int64)string{
 f,h,e:=managedAnimal(owner,id);if e!=""{return e}
 c:=projectedAnimalCare(h.care,now);if !c.enabled{return "care not enabled"}
 switch action{
 case "clean":
  if c.cleanliness>=100||c.manureReady!=0{return "collect manure first or already clean"}
  c.cleanliness=100
 case "treat":
  if f.animalMedicine<1||(!c.sick&&c.health>=100){return "medicine unavailable"}
  f.animalMedicine--;c.sick=false;c.health=clampNeed(c.health+35)
 default:return "invalid care action"
 }
 h.care=c;work(f);return ""
}
func CleanLivestock(cur realm,id int){must(careLivestock(caller(cur),id,"clean",time.Now().Unix()))}
func TreatLivestock(cur realm,id int){must(careLivestock(caller(cur),id,"treat",time.Now().Unix()))}
func LivestockStatus(id int)string{
 h:=hens.get(id);if h==nil{return "missing"}
 c:=projectedAnimalCare(h.care,time.Now().Unix())
 if !c.enabled{return "legacy"}
 return "v1|"+assetKind(h)+"|"+strconv.Itoa(c.health)+","+strconv.Itoa(c.hunger)+","+strconv.Itoa(c.thirst)+","+strconv.Itoa(c.happiness)+","+strconv.Itoa(c.cleanliness)+","+strconv.Itoa(c.quality)+"|"+strconv.FormatBool(c.sick)+"|"+strconv.FormatInt(h.ready,10)+"|"+strconv.FormatInt(c.manureReady,10)+"|"+strconv.Itoa(c.manureAmount)+"|"+strconv.FormatInt(c.fedUntil,10)+"|"+strconv.FormatInt(c.wateredUntil,10)
}
func LivestockWaterState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+strconv.Itoa(f.ranchWater[0])+"|"+strconv.Itoa(f.ranchWater[1])+"|"+strconv.Itoa(livestockWaterCap)
}
