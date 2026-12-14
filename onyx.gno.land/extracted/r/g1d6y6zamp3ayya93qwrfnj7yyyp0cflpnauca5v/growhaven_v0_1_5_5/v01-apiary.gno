package growhaven_v0_1_5_5

import ("strconv";"time";"encoding/base64")

// Colony is one GH_ASSET NFT. A hive is one GH_PROPERTY NFT, not an
// individual bee. Both reuse existing ownership, IDs, and marketplace.
const maxApiaryHives=24
const colonyCost=18
const hiveCost=20
type beeCare struct{
 hive int
 lastFeed,wateredUntil,lastTreatment,lastUpdate,lastSmoke,lastSupplement,lastSplit,lastQueen int64
 health,population,hunger,thirst,cleanliness,strength,quality int
 sick,waxReady bool
}
func freeHiveSlot(f *farm)int{if hiveCount(f)>=ranchSpeciesCapacity(f,"beeColony"){return -1};for i:=0;i<len(f.hiveIDs);i++{if f.hiveIDs[i]==0{return i}};return -1}
func hiveSlot(f *farm,id int)int{if id<1{return -1};for i:=0;i<len(f.hiveIDs);i++{if f.hiveIDs[i]==id{return i}};return -1}
func buyBeehive(owner address)(int,string){
 f:=farms.get(owner);if f==nil||f.profession!="Rancher"||f.coins<hiveCost||propertyLedger==nil||propertySequence>=maxBalance{return 0,"hive purchase unavailable"}
 slot:=freeHiveSlot(f);if slot<0{return 0,"hive capacity"}
 id:=propertySequence+1;if e:=propertyLedger.Mint(owner,assetID(id));e!=nil{return 0,e.Error()}
 mustPayHive(f);propertySequence=id;propertyKinds.set(id,"beehive");f.hiveIDs[slot]=id;return id,""
}
func mustPayHive(f *farm){if !pay(f,hiveCost){panic("hive cost unavailable")};f.cashFlows[2].investment+=int64(hiveCost)}
func BuyBeehive(cur realm)int{owner:=caller(cur);initProperty(cur);id,e:=buyBeehive(owner);must(e);return id}
func buyBeeColony(owner address)(int,string){
 f:=farms.get(owner);if f==nil||f.profession!="Rancher"||f.coins<colonyCost||f.ownedColonies>=ranchSpeciesCapacity(f,"beeColony")||henCount>=maxBalance{return 0,"colony purchase unavailable"}
 slot:=freeAnimalSlot(f);if slot<0{return 0,"asset capacity"}
 id:=henCount+1;if e:=mintProductive(owner,id);e!=""{return 0,e}
 f.coins-=colonyCost;spendCoin(colonyCost);syncWealthRank(f);f.cashFlows[2].investment+=int64(colonyCost);f.ownedColonies++;henCount=id;f.animalIDs[slot]=id
 hens.set(id,&hen{kind:"beeColony",bee:beeCare{health:100,population:1000,hunger:20,thirst:20,cleanliness:100,strength:100,quality:100}});return id,""
}
func BuyBeeColony(cur realm)int{owner:=caller(cur);initProductive(cur);id,e:=buyBeeColony(owner);must(e);return id}
func moveBeehive(owner,to address,id int,settlement bool)string{
 a,b:=farms.get(owner),farms.get(to);if a==nil||b==nil||owner==to||b.profession!="Rancher"||propertyOwner(id)!=owner||propertyLedger==nil||(!settlement&&propertyListings.get(id).price!=0){return "hive transfer unavailable"}
 i,j:=hiveSlot(a,id),freeHiveSlot(b);if i<0||j<0||a.hiveColonies[i]!=0{return "hive occupied or capacity"}
 if e:=propertyLedger.TransferFrom(owner,owner,to,assetID(id));e!=nil{return e.Error()}
 a.hiveIDs[i]=0;b.hiveIDs[j]=id;r:=propertyListings.get(id);r.price=0;r.deadline=0;propertyListings.set(id,r);return ""
}
func listBeehive(owner address,id,price int,ttl,now int64)(int,string){
 f:=farms.get(owner);r:=propertyListings.get(id)
 if f==nil||propertyOwner(id)!=owner||r.price!=0||r.nonce>=maxBalance||price<1||price>maxAssetPrice||ttl<60||ttl>604800{return 0,"hive listing unavailable"}
 i:=hiveSlot(f,id);if i<0||f.hiveColonies[i]!=0{return 0,"hive occupied"}
 r.nonce++;r.price=price;r.deadline=now+ttl;propertyListings.set(id,r);return r.nonce,""
}
func beehivePropertyState(owner address,id int)string{
 f:=farms.get(owner);if f==nil{return "missing"};i:=hiveSlot(f,id);if i<0{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|beehive|"+string(owner)+"|"+strconv.Itoa(i)+"|"+strconv.FormatBool(propertyListings.get(id).price==0)
}
func ownedColony(owner address,id int)(*farm,*hen,string){
 f,h:=farms.get(owner),hens.get(id)
 if f==nil||f.profession!="Rancher"||h==nil||assetKind(h)!="beeColony"||assetOwner(id)!=owner||h.listingPrice!=0{return nil,nil,"colony unavailable"}
 return f,h,""
}
func assignColony(owner address,id,hive int,now int64)string{
 f,h,e:=ownedColony(owner,id);if e!=""{return e}
 i:=hiveSlot(f,hive)
 if i<0||propertyOwner(hive)!=owner||propertyListings.get(hive).price!=0||h.bee.hive!=0||f.hiveColonies[i]!=0||h.ready!=0||h.bee.waxReady{return "hive assignment unavailable"}
 h.bee.hive=hive;h.bee.lastUpdate=now;f.hiveColonies[i]=id;return ""
}
func AssignColony(cur realm,id,hive int){must(assignColony(caller(cur),id,hive,time.Now().Unix()))}
func unassignColony(owner address,id int,now int64)string{
 f,h,e:=ownedColony(owner,id);if e!=""{return e}
 i:=hiveSlot(f,h.bee.hive)
 if i<0||f.hiveColonies[i]!=id||h.ready!=0||h.bee.waxReady{return "colony busy or unassigned"}
 c:=projectBeeCare(h.bee,now);c.hive=0;c.lastUpdate=now;h.bee=c;f.hiveColonies[i]=0;return ""
}
func UnassignColony(cur realm,id int){must(unassignColony(caller(cur),id,time.Now().Unix()))}
func fillApiaryWater(f *farm,amount int)string{
 if f.profession!="Rancher"||amount<1||amount>12-f.apiaryWater{return "apiary water capacity"}
 water:=stock(f,"water");if water==nil||*water<amount{return "water unavailable"};*water-=amount;f.apiaryWater+=amount;return ""
}
func FillApiaryWater(cur realm,amount int){must(fillApiaryWater(requireFarm(caller(cur)),amount))}
func feedBeeColony(owner address,id int,now int64)string{
 requireStarterProperty(farms.get(owner),"Rancher")
 f,h,e:=ownedColony(owner,id);if e!=""{return e};i:=hiveSlot(f,h.bee.hive)
 c:=projectBeeCare(h.bee,now)
 if i<0||f.hiveColonies[i]!=id||h.ready!=0||c.waxReady||c.health<40||c.sick||c.cleanliness<25{return "colony production unavailable"}
 needsWater:=now>=c.wateredUntil||c.thirst>35
 if needsWater&&f.apiaryWater<1{return "colony water unavailable"}
 flowers:=stock(f,"flower");if flowers==nil||*flowers<1{return "flower unavailable"}
 if !ranchManagedSlotAvailable(f,"beeColony"){return "apiary capacity unavailable"}
 *flowers--
 if needsWater{f.apiaryWater--;c.thirst=0;c.wateredUntil=now+300}
 c.lastFeed=now;c.hunger=0;c.cleanliness=clampNeed(c.cleanliness-8)
 c.quality=clampNeed((c.health+c.strength+c.cleanliness+100-c.thirst)/4)
 duration:=int64(75);if weatherAt(now)=="heavyRain"||weatherAt(now)=="drought"{duration+=15}
 h.bee=c;h.ready=now+duration;work(f);return ""
}
func FeedBeeColony(cur realm,id int){must(feedBeeColony(caller(cur),id,time.Now().Unix()))}
func collectHoney(owner address,id int,now int64)string{
 f,h,e:=ownedColony(owner,id);if e!=""{return e}
 c:=projectBeeCare(h.bee,now);n:=2
 if c.sick||c.quality<60||c.health<55{n=1}
 if h.ready==0||now<h.ready||c.waxReady||!canStore(f,n)||f.honey>maxBalance-n{return "honey unavailable"}
 f.honey+=n;h.ready=0;c.waxReady=true;c.cleanliness=clampNeed(c.cleanliness-5);h.bee=c;recordPrimaryProduction(f,"Rancher",now);recordDailyWork(f,now);work(f)
 if useFarmTool(f,"honeyExtractor"){f.energy=clampNeed(f.energy+3)}
 applyLivestockTrait(f,h,id)
 return ""
}
func CollectHoney(cur realm,id int){must(collectHoney(caller(cur),id,time.Now().Unix()))}
func collectBeeswax(owner address,id int)string{
 f,h,e:=ownedColony(owner,id);if e!=""{return e}
 if !h.bee.waxReady||!canStore(f,1)||f.beeswax>=maxBalance{return "wax unavailable"}
 f.beeswax++;h.bee.waxReady=false;work(f);return ""
}
func CollectBeeswax(cur realm,id int){must(collectBeeswax(caller(cur),id))}
func treatColony(owner address,id int,now int64)string{
 f,h,e:=ownedColony(owner,id);if e!=""{return e}
 c:=projectBeeCare(h.bee,now)
 if (!c.sick&&c.health>=100)||f.animalMedicine<1||(c.lastTreatment!=0&&now<c.lastTreatment+60){return "colony treatment unavailable"}
 f.animalMedicine--;c.health=clampNeed(c.health+35);c.sick=false;c.lastTreatment=now;h.bee=c;work(f);return ""
}
func TreatColony(cur realm,id int){must(treatColony(caller(cur),id,time.Now().Unix()))}
func ColonyStatus(id int)string{
 h:=hens.get(id);if h==nil||assetKind(h)!="beeColony"{return "missing"}
 c:=projectBeeCare(h.bee,time.Now().Unix())
 return "v1|"+strconv.Itoa(c.hive)+"|"+strconv.Itoa(c.health)+"|"+strconv.Itoa(c.population)+"|"+strconv.FormatInt(h.ready,10)+"|"+strconv.FormatBool(c.waxReady)+"|"+strconv.FormatInt(c.lastFeed,10)+"|"+strconv.FormatInt(c.wateredUntil,10)
}
func ApiaryState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1|"+strconv.Itoa(f.apiaryWater)+"|"+strconv.Itoa(f.honey)+"|"+strconv.Itoa(f.beeswax)
 for i:=0;i<len(f.hiveIDs);i++{if f.hiveIDs[i]!=0{out+="|"+strconv.Itoa(f.hiveIDs[i])+","+strconv.Itoa(f.hiveColonies[i])}}
 return out
}
func apiaryArtBase64(hive bool)string{
 subject:=`<g stroke="#79572e" stroke-width="3"><ellipse cx="240" cy="218" rx="78" ry="59" fill="#e9b34e"/><path d="M206 164v108m39-113v118m38-103v87" stroke="#62482d" stroke-width="20"/><ellipse cx="210" cy="161" rx="43" ry="63" transform="rotate(-28 210 161)" fill="#ecf3df" opacity=".85"/><ellipse cx="268" cy="158" rx="41" ry="63" transform="rotate(28 268 158)" fill="#ecf3df" opacity=".85"/><circle cx="310" cy="218" r="25" fill="#66492c"/><path d="M320 196l18-29m-30 29 3-31" fill="none"/></g>`
 if hive{subject=`<g stroke="#79572e" stroke-width="4"><path d="M124 310h232v-30H124Z" fill="#76543b"/><rect x="138" y="152" width="204" height="133" rx="8" fill="#d6ab6e"/><path d="M139 195h202m-202 45h202" stroke="#9c7449"/><path d="M110 154l130-67 130 67Z" fill="#82966f"/><rect x="206" y="260" width="68" height="15" rx="5" fill="#60452d"/><path d="M170 173h140" stroke="#f6d4a0"/></g>`}
 svg:=`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 480 480"><rect width="480" height="480" rx="32" fill="#dfe7c9"/><circle cx="240" cy="190" r="175" fill="#f9edca"/><ellipse cx="240" cy="344" rx="128" ry="18" fill="#a2b58a"/>`+subject+`<text x="240" y="418" text-anchor="middle" font-family="serif" font-size="24" fill="#49654f">GROWHAVEN APIARY</text></svg>`
 return base64.StdEncoding.EncodeToString([]byte(svg))
}


// Bounded lazy colony care. No update transactions per individual bee.
// Care is initialized on the first action; an unassigned colony is dormant.
func projectBeeCare(c beeCare,now int64)beeCare{
 if c.hive==0{return c}
 if c.lastUpdate==0{c.lastUpdate=now;return c}
 if now<=c.lastUpdate{return c}
 elapsed:=now-c.lastUpdate;steps:=int(elapsed/300)
 if steps<1{return c};if steps>288{steps=288}
 c.lastUpdate=now-elapsed%300
 c.hunger=clampNeed(c.hunger+steps*5);c.thirst=clampNeed(c.thirst+steps*7);c.cleanliness=clampNeed(c.cleanliness-steps*2)
 if c.hunger>=75||c.thirst>=75||c.cleanliness<=25{
  c.health=clampNeed(c.health-steps*3);c.strength=clampNeed(c.strength-steps*3)
  c.population-=steps*10;if c.population<100{c.population=100}
 }else if c.health>=75&&c.hunger<35&&c.thirst<35{
  c.population+=steps*5;if c.population>2000{c.population=2000}
 }
 if c.health<=55||c.cleanliness<=20{c.sick=true}
 c.quality=clampNeed((c.health+c.strength+c.cleanliness+100-c.thirst)/4)
 return c
}
func colonyCareAction(owner address,id int,action string,now int64)string{
 f,h,e:=ownedColony(owner,id);if e!=""{return e}
 i:=hiveSlot(f,h.bee.hive);if i<0||f.hiveColonies[i]!=id{return "assigned hive required"}
 c:=projectBeeCare(h.bee,now)
 switch action{
 case "water":
  if f.apiaryWater<1||(now<c.wateredUntil&&c.thirst<35){return "water unavailable"}
  f.apiaryWater--;c.thirst=0;c.wateredUntil=now+300
 case "supplement":
  if f.sugarSyrup<1||c.hunger==0||(c.lastSupplement!=0&&now<c.lastSupplement+120){return "supplement unavailable"}
  f.sugarSyrup--;c.hunger=clampNeed(c.hunger-40);c.strength=clampNeed(c.strength+8);c.lastSupplement=now
 case "clean":
  if c.cleanliness>=100{return "already clean"}
  c.cleanliness=100
 case "smoke":
  if f.wood<1||h.ready==0||now<h.ready||(c.lastSmoke!=0&&c.lastSmoke>=h.ready){return "smoke unavailable"}
  f.wood--;c.lastSmoke=now;c.strength=clampNeed(c.strength+5);c.quality=clampNeed(c.quality+5)
  if useFarmTool(f,"beeSmoker"){c.strength=clampNeed(c.strength+5);c.quality=clampNeed(c.quality+5)}
 default:return "invalid colony action"
 }
 h.bee=c;work(f);return ""
}
func WaterBeeColony(cur realm,id int){must(colonyCareAction(caller(cur),id,"water",time.Now().Unix()))}
func SupplementBeeColony(cur realm,id int){must(colonyCareAction(caller(cur),id,"supplement",time.Now().Unix()))}
func CleanHive(cur realm,id int){must(colonyCareAction(caller(cur),id,"clean",time.Now().Unix()))}
func SmokeHive(cur realm,id int){must(colonyCareAction(caller(cur),id,"smoke",time.Now().Unix()))}
// v1|health,hunger,thirst,cleanliness,strength,quality,population|disease|lastSmoke
func ColonyCareState(id int)string{
 h:=hens.get(id);if h==nil||assetKind(h)!="beeColony"{return "missing"}
 c:=projectBeeCare(h.bee,time.Now().Unix())
 return "v1|"+strconv.Itoa(c.health)+","+strconv.Itoa(c.hunger)+","+strconv.Itoa(c.thirst)+","+strconv.Itoa(c.cleanliness)+","+strconv.Itoa(c.strength)+","+strconv.Itoa(c.quality)+","+strconv.Itoa(c.population)+"|"+strconv.FormatBool(c.sick)+"|"+strconv.FormatInt(c.lastSmoke,10)
}

// Queen remains part of the colony NFT, not a separately minted token.
func renewQueen(owner address,id int,now int64)string{
 f,h,e:=ownedColony(owner,id);if e!=""{return e}
 c:=projectBeeCare(h.bee,now);i:=hiveSlot(f,c.hive);flowers:=stock(f,"flower")
 if i<0||f.hiveColonies[i]!=id||h.ready!=0||c.waxReady||c.sick||c.health<50||(c.lastQueen!=0&&now<c.lastQueen+604800)||f.sugarSyrup<2||flowers==nil||*flowers<1||f.coins<8{return "queen renewal unavailable"}
 f.sugarSyrup-=2;*flowers--;if !pay(f,8){panic("queen payment")};f.cashFlows[2].maintenance+=8
 c.lastQueen=now;c.strength=clampNeed(c.strength+25);h.bee=c;work(f);return ""
}
func RenewQueen(cur realm,id int){must(renewQueen(caller(cur),id,time.Now().Unix()))}
func QueenState(id int)string{
 h:=hens.get(id);if h==nil||assetKind(h)!="beeColony"{return "missing"}
 return "v1|"+strconv.FormatInt(h.bee.lastQueen,10)
}
