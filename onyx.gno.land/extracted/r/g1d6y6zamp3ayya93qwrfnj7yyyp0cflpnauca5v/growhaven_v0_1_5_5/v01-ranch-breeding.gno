package growhaven_v0_1_5_5

import ("strconv";"time")

// One breeding job per species per farm. Reservation participates in ownership
// limits and expansion listings. Male and female remain locked until settlement.
// A juvenile is minted only after incubation or gestation, not on job start.
type breedingJob struct{mother,father int;ready int64}
func animalMature(c animalCare,now int64)bool{
 return c.matureAt==0||(now>=c.matureAt&&c.growthFeeds>=3)
}
func animalBreedingLocked(f *farm,id int)bool{
 if f==nil{return false}
 for i:=0;i<2;i++{j:=f.breedingJobs[i];if j.ready!=0&&(j.mother==id||j.father==id){return true}}
 return false
}
func buyBreedingMale(owner address,kind string,now int64)(int,string){
 f:=farms.get(owner);if f==nil||f.profession!="Rancher"{return 0,"primary Rancher required"}
 var id int;var e string
 switch kind{case "hen":id,e=buyHen(owner);case "cow":id,e=buyCow(owner);default:return 0,"invalid breeding species"}
 if e!=""{return 0,e}
 h:=hens.get(id);h.care=animalCare{enabled:true,male:true,started:now,lastUpdate:now,health:100,hunger:20,thirst:20,happiness:100,cleanliness:100,quality:100}
 return id,""
}
func BuyBreedingMale(cur realm,kind string)int{owner:=caller(cur);initProductive(cur);id,e:=buyBreedingMale(owner,kind,time.Now().Unix());must(e);return id}
func breedingEligible(c animalCare,now,cooldown int64)bool{
 return c.enabled&&animalMature(c,now)&&!c.sick&&c.health>=80&&c.hunger<=35&&c.thirst<=35&&c.cleanliness>=50&&(c.lastBreed==0||now>=c.lastBreed+cooldown)
}
func startLivestockBreeding(owner address,mother,father int,now int64)string{
 f,m,e:=managedAnimal(owner,mother);if e!=""{return e}
 _,p,e:=managedAnimal(owner,father);if e!=""{return e}
 kind:=assetKind(m);k:=livestockKindIndex(kind)
 if k<0||mother==father||assetKind(p)!=kind||m.ready!=0||p.ready!=0||m.care.manureReady!=0||p.care.manureReady!=0||f.breedingJobs[k].ready!=0||animalBreedingLocked(f,mother)||animalBreedingLocked(f,father)||ranchClassUsage(f,k)>=ranchSpeciesCapacity(f,kind)||freeAnimalSlot(f)<0{return "breeding capacity or parents unavailable"}
 cm,cp:=projectedAnimalCare(m.care,now),projectedAnimalCare(p.care,now)
 duration,cooldown,cost:=int64(3600),int64(86400),6
 if kind=="cow"{duration,cooldown,cost=86400,604800,12}
 if cm.male||!cp.male||!breedingEligible(cm,now,cooldown)||!breedingEligible(cp,now,cooldown)||f.coins<cost{return "breeding care or funds unavailable"}
 // Incubation uses one egg from inventory. Cattle uses one processed feed.
 input:="eggs";if kind=="cow"{input="cattleFeed"}
 qty:=stock(f,input);if qty==nil||*qty<1{return "breeding supplies unavailable"}
 *qty--;if !pay(f,cost){panic("breeding payment")}
 f.cashFlows[2].investment+=int64(cost)
 cm.lastBreed=now;cp.lastBreed=now;m.care=cm;p.care=cp
 f.breedingJobs[k]=breedingJob{mother:mother,father:father,ready:now+duration};work(f);return ""
}
func StartLivestockBreeding(cur realm,mother,father int){must(startLivestockBreeding(caller(cur),mother,father,time.Now().Unix()))}
func finishLivestockBreeding(owner address,kind string,now int64)(int,string){
 f:=farms.get(owner);k:=livestockKindIndex(kind)
 if f==nil||f.profession!="Rancher"||k<0||productiveLedger==nil||henCount>=maxBalance{return 0,"breeding unavailable"}
 j:=f.breedingJobs[k];if j.ready==0||now<j.ready||ranchClassUsage(f,k)>ranchSpeciesCapacity(f,kind)||assetOwner(j.mother)!=owner||assetOwner(j.father)!=owner{return 0,"offspring not ready"}
 slot:=freeAnimalSlot(f);if slot<0{return 0,"offspring capacity"}
 id:=henCount+1;if e:=mintProductive(owner,id);e!=""{return 0,e}
 growth:=int64(86400);if kind=="cow"{growth=172800}
 // Deterministic alternating sex is a gameplay rule, not randomness.
 male:=id%2==0
 h:=&hen{kind:kind,care:animalCare{enabled:true,male:male,started:now,lastUpdate:now,matureAt:now+growth,health:100,hunger:20,thirst:20,happiness:100,cleanliness:100,quality:100}}
 hens.set(id,h);henCount=id;f.animalIDs[slot]=id
 if k==0{f.ownedHens++}else{f.ownedCows++}
 f.breedingJobs[k]=breedingJob{};work(f);return id,""
}
func FinishLivestockBreeding(cur realm,kind string)int{id,e:=finishLivestockBreeding(caller(cur),kind,time.Now().Unix());must(e);return id}
func BreedingState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1"
 for i:=0;i<2;i++{j:=f.breedingJobs[i];out+="|"+strconv.Itoa(j.mother)+","+strconv.Itoa(j.father)+","+strconv.FormatInt(j.ready,10)}
 return out
}
func AnimalGrowthState(id int)string{
 h:=hens.get(id);if h==nil||assetKind(h)=="beeColony"{return "missing"}
 c:=h.care;stage:="adult";if !animalMature(c,time.Now().Unix()){stage="juvenile"}
 sex:="female";if c.male{sex="male"}
 return "v1|"+sex+"|"+stage+"|"+strconv.FormatInt(c.matureAt,10)+"|"+strconv.Itoa(c.growthFeeds)+"|"+strconv.FormatInt(c.lastBreed,10)
}
