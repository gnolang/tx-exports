package growhaven_v0_1_3

import ("strconv";"time";"gno.land/p/nt/avl/v0")

// Separate bounded one-time entitlement; do not enlarge the farm struct.
// The primary profession is immutable. Secondary licenses cannot claim.
type starterGoods struct{item string;quantity int}
var starterClaims avl.Tree
func starterSupplies(role string)[]starterGoods{
 switch role{
 case "Farmer":return []starterGoods{{"seed",6},{"cornSeed",3},{"tomatoSeed",3},{"fertilizer",3}}
 case "Rancher":return []starterGoods{{"poultryFeed",4},{"cattleFeed",4},{"water",8},{"animalMedicine",2}}
 case "Chef":return []starterGoods{{"wheat",6},{"eggs",4},{"milk",4},{"vegetables",4},{"water",4}}
 case "Craftsman":return []starterGoods{{"wood",8},{"stone",4},{"ironOre",4},{"cloth",2},{"parts",2}}
 };return nil
}
func starterTools(role string)[]string{
 switch role{
 case "Farmer":return []string{"hoe","wateringCan","sickle"}
 case "Rancher":return []string{"milkBucket","eggBasket"}
 case "Chef":return []string{"chefKnife","cookingPot","oven"}
 case "Craftsman":return []string{"hammer","saw","anvil"}
 };return nil
}
func StarterPackTerms(role string)string{
 if !validRole(role){return "invalid"}
 out:="v1|"+role+"|";for i,kind:=range starterTools(role){if i>0{out+=","};out+=kind}
 out+=","+starterPropertyKind(role)
 if role=="Rancher"{out+=",hen,cow"}
 out+="|";for i,g:=range starterSupplies(role){if i>0{out+=";"};out+=g.item+","+strconv.Itoa(g.quantity)}
 return out
}
func StarterPackState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 v:=starterClaims.Get(string(owner))
 if v!=nil{return "v1|CLAIMED|"+v.(string)}
 if !validRole(f.profession)||!f.tutorialHarvested||!f.tutorialSold{return "v1|LOCKED|"}
 return "v1|AVAILABLE|"+f.profession
}
func starterPreflight(owner address)string{
 f:=farms.get(owner)
 if f==nil||!validRole(f.profession)||!f.tutorialHarvested||!f.tutorialSold{return "starter requires primary profession"}
 if starterClaims.Get(string(owner))!=nil{return "starter already claimed"}
 goods:=starterSupplies(f.profession);n:=0
 for _,g:=range goods{
  p:=stock(f,g.item);if p==nil||g.quantity<1||*p>maxBalance-g.quantity{return "starter stock unavailable"}
  n+=g.quantity
 }
 if !canStore(f,n){return "starter warehouse capacity"}
 tools:=starterTools(f.profession);count:=len(tools)
 if toolSequence>maxBalance-count{return "starter NFT supply limit"}
 for _,kind:=range tools{
  i:=farmToolIndex(kind);if i<0||f.farmToolIDs[i]!=0{return "starter equipment slot occupied"}
 }
 if propertySequence>=maxBalance||f.workshop.starterLand!=0{return "starter property unavailable"}
 if f.profession=="Rancher"{
  if henCount>maxBalance-2||ranchClassUsage(f,0)>=ranchSpeciesCapacity(f,"hen")||ranchClassUsage(f,1)>=ranchSpeciesCapacity(f,"cow"){return "starter animal capacity"}
  slots:=0;for _,id:=range f.animalIDs{if id==0{slots++}}
  if slots<2{return "starter animal slots unavailable"}
 }
 return ""
}
func mintStarterTool(owner address,kind string){
 f:=requireFarm(owner);i:=farmToolIndex(kind)
 if i<0||f.farmToolIDs[i]!=0||toolLedger==nil||toolSequence>=maxBalance{panic("starter equipment unavailable")}
 id:=toolSequence+1
 if e:=toolLedger.Mint(owner,assetID(id));e!=nil{panic(e.Error())}
 // Starter equipment begins with ten charges; full-capacity equipment
 // and later maintenance remain part of the Craftsman economy.
 uses:=10;if farmToolMax(kind)<uses{uses=farmToolMax(kind)}
 toolSequence=id;farmToolRecords.set(id,&farmToolRecord{kind:kind,uses:uses,equipped:true});f.farmToolIDs[i]=id
}
func mintStarterAnimal(owner address,kind string,now int64){
 f:=requireFarm(owner);slot:=freeAnimalSlot(f)
 if slot<0||henCount>=maxBalance{panic("starter animal unavailable")}
 id:=henCount+1;must(mintProductive(owner,id));henCount=id
 f.animalIDs[slot]=id
 if kind=="hen"{f.ownedHens++;hens.set(id,&hen{})}else{f.ownedCows++;hens.set(id,&hen{kind:"cow"})}
 must(enableLivestockCare(owner,id,now))
}
func ClaimProfessionStarter(cur realm){
 if !cur.IsCurrent()||!cur.Previous().IsUserCall(){panic("direct starter wallet required")}
 owner:=caller(cur);must(starterPreflight(owner));f:=requireFarm(owner)
 initTools(cur)
 for _,kind:=range starterTools(f.profession){mintStarterTool(owner,kind)}
 initProperty(cur);mintStarterProperty(owner)
 if f.profession=="Rancher"{
  initProductive(cur);now:=time.Now().Unix()
  mintStarterAnimal(owner,"hen",now);mintStarterAnimal(owner,"cow",now)
 }
 for _,g:=range starterSupplies(f.profession){p:=stock(f,g.item);*p+=g.quantity}
 starterClaims.Set(string(owner),f.profession)
}

// Permanent base production rights. Expansion NFTs remain transferable.
func starterPropertyKind(role string)string{
 switch role{case "Farmer":return "starterLand";case "Rancher":return "starterRanch";case "Chef":return "starterCafe";case "Craftsman":return "starterWorkshop"};return ""
}
func isStarterProperty(kind string)bool{
 return kind=="starterLand"||kind=="starterRanch"||kind=="starterCafe"||kind=="starterWorkshop"
}
func mintStarterProperty(owner address){
 f:=requireFarm(owner);kind:=starterPropertyKind(f.profession)
 if kind==""||f.workshop.starterLand!=0||propertyLedger==nil||propertySequence>=maxBalance{panic("starter property unavailable")}
 id:=propertySequence+1
 if e:=propertyLedger.Mint(owner,assetID(id));e!=nil{panic(e.Error())}
 propertySequence=id;propertyKinds.set(id,kind);f.workshop.starterLand=id
}
func hasStarterProperty(f *farm)bool{
 if f==nil{return false}
 id:=f.workshop.starterLand;kind:=starterPropertyKind(f.profession)
 return kind!=""&&id>0&&propertyKinds.get(id)==kind&&farms.get(propertyOwner(id))==f
}
func hasStarterLand(f *farm)bool{return f!=nil&&f.profession=="Farmer"&&hasStarterProperty(f)}
func requireFarmerLand(f *farm){
 if f.profession=="Farmer"&&!hasStarterLand(f){panic("claim Farmer land NFT first")}
}
func requireStarterProperty(f *farm,role string){
 if f!=nil&&f.profession==role&&!hasStarterProperty(f){panic("claim profession property NFT first")}
}
func StarterPropertyID(owner address)int{
 f:=farms.get(owner);if !hasStarterProperty(f){return 0};return f.workshop.starterLand
}
func StarterLandID(owner address)int{
 f:=farms.get(owner);if !hasStarterLand(f){return 0};return f.workshop.starterLand
}
func starterPropertyMetadata(tid,kind string)string{
 name,image,units:="Starter Farmland",landImageBase64,1
 switch kind{
 case "starterRanch":name="Starter Ranch";image=facilityImageBase64;units=3
 case "starterCafe":name="Starter Kitchen and Cafe";image=facilityImageBase64;units=3
 case "starterWorkshop":name="Starter Workshop";image=facilityImageBase64;units=3
 }
 return `{"name":"Growhaven `+name+` #`+tid+`","description":"Permanent non-transferable base production title. Paid expansions remain transferable.","image":"data:image/svg+xml;base64,`+image+`","properties":{"schema":"growhaven.property.v1","realm":"gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/growhaven_v0_1_3","collection":"GH_PROPERTY","token_id":"`+tid+`"},"attributes":[{"trait_type":"Kind","value":"`+kind+`"},{"trait_type":"Capacity units","value":`+strconv.Itoa(units)+`},{"trait_type":"Transferable","value":false}]}`
}
// Each Craftsman NFT has its own durability and one applicable work class.
func craftsmanWorkDuration(f *farm,item string,base int64)int64{
 n:=workDuration(f,base);kind:="hammer"
 switch item{case "plank","fence","furniture","cafeTable":kind="saw";case "ironIngot","ironOre","hoe","sickle","wateringCan","oven","anvil":kind="anvil"}
 if useFarmTool(f,kind){n-=5;if n<10{n=10}}
 return n
}
func CraftsmanEquipmentState(owner address)string{return typedEquipmentState(owner,15,18)}
