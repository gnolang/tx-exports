package growhaven_v0_1_5_5

import ("strconv";"time";"chain/runtime";"encoding/base64";"gno.land/p/nt/avl/v0";"gno.land/p/nt/grc721/v0";grow "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow")

const cosmeticOwnerLimit=64
const cosmeticSlotCount=6
var cosmeticToken *grc721.Token
var cosmeticLedger *grc721.PrivateLedger
var cosmeticSequence int
var cosmeticKinds avl.Tree
var cosmeticPlayers avl.Tree
var cosmeticRevisions avl.Tree
type cosmeticInventory struct{ids [cosmeticOwnerLimit]int;equipped [cosmeticSlotCount]int;packMask int}
func cosmeticSlot(kind string)int{
 switch kind{
 case "founderHair":return 0
 case "strawHat","adventurerHat","founderHat":return 1
 case "villageShirt","adventurerJacket","founderJacket":return 2
 case "villageBottom","adventurerTrousers","founderBottom":return 3
 case "adventurerBoots","founderBoots":return 4
 case "adventurerBackpack","adventurerGlasses","founderBackpack","founderGlasses","founderBadge","founderCape":return 5
 }
 return -1
}
func cosmeticSlotName(i int)string{
 return [6]string{"hair","head","top","bottom","feet","accessory"}[i]
}
func cosmeticKind(id int)string{v:=cosmeticKinds.Get(strconv.Itoa(id));if v==nil{return ""};return v.(string)}
func cosmeticInventoryFor(owner address)*cosmeticInventory{
 v:=cosmeticPlayers.Get(string(owner));if v==nil{return nil};return v.(*cosmeticInventory)
}
func ensureCosmeticInventory(owner address)*cosmeticInventory{
 p:=cosmeticInventoryFor(owner);if p!=nil{return p}
 p=&cosmeticInventory{};cosmeticPlayers.Set(string(owner),p);return p
}
func cosmeticOwner(id int)address{
 if cosmeticToken==nil||id<1{return address("")}
 owner,e:=cosmeticToken.OwnerOf(assetID(id));if e!=nil{return address("")};return owner
}
func cosmeticFree(p *cosmeticInventory)int{
 if p==nil{return cosmeticOwnerLimit}
 n:=0;for _,id:=range p.ids{if id==0{n++}};return n
}
func cosmeticInsert(p *cosmeticInventory,id int){
 for i,n:=range p.ids{if n==0{p.ids[i]=id;return}}
 panic("cosmetic inventory full")
}
func cosmeticIndex(p *cosmeticInventory,id int)int{
 if p!=nil{for i,n:=range p.ids{if n==id&&id>0{return i}}};return -1
}
func cosmeticPackBit(id string)int{
 switch id{case "village-style":return 1;case "adventurer":return 2;case "founder":return 4}
 return 0
}
func cosmeticPackPreflight(owner address,pack string)string{
 p:=growPackFind(pack);bit:=cosmeticPackBit(pack);inv:=cosmeticInventoryFor(owner)
 if CharacterNFTID(owner)==0||bit==0||p.category!="cosmetic"{return "invalid cosmetic pack"}
 if inv!=nil&&inv.packMask&bit!=0{return "cosmetic pack already claimed"}
 if cosmeticSequence>maxBalance-growPackNFTCount(p)||cosmeticFree(inv)<growPackNFTCount(p){return "cosmetic capacity"}
 for _,item:=range p.nfts{if item.quantity!=1||cosmeticSlot(item.kind)<0{return "invalid cosmetic item"}}
 return ""
}
// Private delivery primitive only. No public mint or paid entry point exists.
// A future settlement must validate quote and transfer exact GROW atomically.
func mintCosmeticPack(cur realm,owner address,pack string){
 must(cosmeticPackPreflight(owner,pack))
 if cosmeticToken==nil{cosmeticToken,cosmeticLedger=grc721.NewToken("Growhaven cosmetics","GH_COS",0,cur)}
 p:=growPackFind(pack);inv:=ensureCosmeticInventory(owner)
 for _,item:=range p.nfts{
  id:=cosmeticSequence+1
  if e:=cosmeticLedger.Mint(owner,assetID(id));e!=nil{panic(e.Error())}
  cosmeticSequence=id;cosmeticKinds.Set(strconv.Itoa(id),item.kind);cosmeticInsert(inv,id)
 }
 inv.packMask|=cosmeticPackBit(pack)
}
func CosmeticOwnerOf(tid string)address{
 owner:=cosmeticOwner(parseTokenID(tid));if owner==address(""){panic("cosmetic missing")};return owner
}
func CosmeticEquip(cur realm,id int){
 owner:=profileActor(cur);p:=cosmeticInventoryFor(owner);slot:=cosmeticSlot(cosmeticKind(id))
 if slot<0||cosmeticOwner(id)!=owner||cosmeticIndex(p,id)<0{panic("cosmetic not owned")}
 if p.equipped[slot]!=id{bumpCosmeticRevision(id);p.equipped[slot]=id}
}
func CosmeticUnequip(cur realm,slot int){
 owner:=profileActor(cur);p:=cosmeticInventoryFor(owner)
 if slot<0||slot>=cosmeticSlotCount||p==nil||p.equipped[slot]==0{panic("cosmetic slot empty")}
 p.equipped[slot]=0
}
func CosmeticRestoreDefault(cur realm){
 owner:=profileActor(cur);p:=cosmeticInventoryFor(owner);if p!=nil{p.equipped=[cosmeticSlotCount]int{}}
}
func CosmeticTransfer(cur realm,to address,id int){moveCosmetic(profileActor(cur),to,id)}
func moveCosmetic(owner,to address,id int){
 p:=cosmeticInventoryFor(owner);k:=cosmeticKind(id);slot:=cosmeticSlot(k)
 i:=cosmeticIndex(p,id)
 if to==owner||CharacterNFTID(to)==0||slot<0||i<0||cosmeticOwner(id)!=owner||k=="founderBadge"{panic("cosmetic transfer unavailable")}
 if p.equipped[slot]==id{panic("unequip cosmetic first")}
 if cosmeticFree(cosmeticInventoryFor(to))<1{panic("cosmetic recipient capacity")}
 if e:=cosmeticLedger.TransferFrom(owner,owner,to,assetID(id));e!=nil{panic(e.Error())}
 bumpCosmeticRevision(id);p.ids[i]=0;cosmeticInsert(ensureCosmeticInventory(to),id)
}
func CosmeticWardrobe(owner address)string{
 if CharacterNFTID(owner)==0{return "uncreated"}
 out:="v1";p:=cosmeticInventoryFor(owner)
 for i:=0;i<cosmeticSlotCount;i++{id:=0;if p!=nil{id=p.equipped[i]};out+="|"+cosmeticSlotName(i)+","+strconv.Itoa(id)}
 return out
}
func CosmeticPortfolio(owner address)string{
 if CharacterNFTID(owner)==0{return "uncreated"}
 out:="v1";p:=cosmeticInventoryFor(owner);if p==nil{return out}
 for _,id:=range p.ids{if id==0{continue};k:=cosmeticKind(id);slot:=cosmeticSlot(k);if slot<0||cosmeticOwner(id)!=owner{panic("cosmetic index inconsistent")}
 out+="|"+strconv.Itoa(id)+","+k+","+cosmeticSlotName(slot)+","+strconv.FormatBool(p.equipped[slot]==id)}
 return out
}
func CosmeticMetadataJSON(tid string)string{
 id:=parseTokenID(tid);k:=cosmeticKind(id);slot:=cosmeticSlot(k)
 if slot<0||cosmeticOwner(id)==address(""){panic("cosmetic missing")}
 return `{"name":"Growhaven `+k+` #`+strconv.Itoa(id)+`","description":"Wearable cosmetic, no production bonus.","image":"data:image/svg+xml;base64,`+cosmeticArtBase64(k)+`","properties":{"collection":"GH_COS","kind":"`+k+`","slot":"`+cosmeticSlotName(slot)+`","transferable":`+strconv.FormatBool(k!="founderBadge")+`}}`
}
func CosmeticTokenURI(tid string)string{return "data:application/json;base64,"+base64.StdEncoding.EncodeToString([]byte(CosmeticMetadataJSON(tid)))}


// Owner-approved Onyx testnet pack revenue recipient (2026-12-10).
// No buyer-selected recipient or mutable treasury setter. Mainnet requires
// a separate reviewed release and treasury; this entry point is Onyx-only.
const growPackTreasury = address("g1l5kva07u4nvgltzv7hvjtpemnku8fr9lxr3p0t")
func GrowPackTreasury()address{return growPackTreasury}
const growPackChain="onyx-1"
func requirePackCheckout(){
 if !growPackPurchasesEnabled||!lampPackPolicyApproved{panic("GROW pack purchases disabled")}
 if runtime.ChainID()!=growPackChain{panic("GROW pack testnet only")}
}
// Single wallet entry point. No amount or recipient override is accepted.
func BuyGrowPack(cur realm,pack string,version int,amount int64){
 requirePackCheckout()
 p:=growPackFind(pack)
 switch p.category{
 case "cosmetic":settleCosmeticPack(cur,growPackTreasury,pack,version,amount)
 case "productive":settleProductivePack(cur,growPackTreasury,pack,version,amount)
 default:panic("invalid GROW pack")
 }
}
// Full preflight of asset/stock eligibility, independent of wallet balance.
// This read is not authorization to purchase while checkout is disabled.
func GrowPackEligibility(owner address,pack string)string{
 p:=growPackFind(pack)
 var e string
 switch p.category{
 case "cosmetic":e=cosmeticPackPreflight(owner,pack)
 case "productive":e=productivePackPreflight(owner,p)
 default:return "invalid"
 }
 if e!=""{return e};return "eligible"
}

// Public purchases remain disabled until full package delivery and release audit.
// The eventual public entry point must use this fixed-recipient wrapper.


// Internal paid cosmetic settlement; alternate recipients are exercised only
// by disposable local fixtures, never through a public buyer entry point.
var growPackReceipts avl.Tree
var growPackPaidCount int64
var growPackGross int64

func growPackReceiptKey(owner address,pack string)string{return string(owner)+"|"+pack}
func GrowPackReceipt(owner address,pack string)string{
 v:=growPackReceipts.Get(growPackReceiptKey(owner,pack))
 if v==nil{return "missing"}
 return "v1|"+pack+"|"+strconv.FormatInt(v.(int64),10)
}
func GrowPackSales()string{
 return "v1|"+strconv.FormatInt(growPackPaidCount,10)+"|"+strconv.FormatInt(growPackGross,10)
}
func settleCosmeticPack(cur realm,treasury address,pack string,version int,amount int64){
 buyer:=profileActor(cur)
 p:=growPackFind(pack)
 if p.category!="cosmetic"||version!=growPackCatalogVersion||amount<=0||amount!=p.price{panic("stale GROW pack quote")}
 must(cosmeticPackPreflight(buyer,pack))
 payGrowPack(cur,buyer,treasury,pack,amount)
 // Any delivery failure must revert payment, allowance and receipt together.
 mintCosmeticPack(cur,buyer,pack)
 recordPackSale(buyer,pack,amount)
}


// One paid productive tier per primary profession / player. The free starter
// and ordinary Coin purchase routes remain independent.
var productivePackClaims avl.Tree
func ProductivePackClaim(owner address)string{
 v:=productivePackClaims.Get(string(owner));if v==nil{return "missing"};return v.(string)
}
func packStockPreflight(f *farm,p growPackSpec)string{
 n:=0
 for _,item:=range p.stock{
  v:=stock(f,item.kind)
  if v==nil||item.quantity<1||*v>maxBalance-item.quantity{return "stock unavailable"}
  n+=item.quantity
 }
 if !canStore(f,n){return "warehouse capacity"}
 return ""
}
func packExpansionPreflight(f *farm,kind string,count int)string{
 base,limit:=propertyBounds(kind);n:=propertyCapacity(f,kind)
 if base==0||count<1||n<base||count>limit-n||propertyTailListed(f,kind){return "property capacity"}
 if kind=="land"{if !hasStarterLand(f){return "Farmer land title required"}}else if f.profession!=kind{return "primary profession required"}
 for i:=0;i<count;i++{slot:=propertySlot(f,kind,n-base+i);if slot==nil||*slot!=0{return "property index unavailable"}}
 return ""
}
func farmerPackPreflight(owner address,p growPackSpec)string{
 f:=farms.get(owner)
 if CharacterNFTID(owner)==0||!starterComplete(f)||f.profession!="Farmer"||p.category!="productive"||p.role!="Farmer"{return "matching free profession starter required"}
 if ProductivePackClaim(owner)!="missing"{return "productive pack already claimed"}
 if propertyLedger==nil||propertySequence>maxBalance-growPackNFTCount(p){return "property supply unavailable"}
 freeFences:=0;for _,id:=range f.v013.fenceNFTs{if id==0{freeFences++}}
 for _,item:=range p.nfts{
  switch item.kind{
  case "land":if e:=packExpansionPreflight(f,"land",item.quantity);e!=""{return e}
  case "fence":if item.quantity<1||item.quantity>freeFences{return "fence portfolio capacity"}
  default:return "invalid Farmer pack item"
  }
 }
 return packStockPreflight(f,p)
}
func mintPackExpansion(owner address,kind string){
 f:=requireFarm(owner);must(packExpansionPreflight(f,kind,1))
 base,_:=propertyBounds(kind);n:=propertyCapacity(f,kind);slot:=propertySlot(f,kind,n-base)
 if propertyLedger==nil||propertySequence>=maxBalance{panic("property supply unavailable")}
 id:=propertySequence+1
 if e:=propertyLedger.Mint(owner,assetID(id));e!=nil{panic(e.Error())}
 propertySequence=id;propertyKinds.set(id,kind);*slot=id
 setPropertyCapacity(f,kind,n+1)
 if kind=="land"{f.achievements|=32}
}
func mintPackFence(owner address){
 f:=requireFarm(owner);index:=freeFenceIndex(f)
 if !hasStarterLand(f)||index<0||propertyLedger==nil||propertySequence>=maxBalance{panic("fence portfolio capacity")}
 id:=propertySequence+1
 if e:=propertyLedger.Mint(owner,assetID(id));e!=nil{panic(e.Error())}
 propertySequence=id;propertyKinds.set(id,"fence");f.v013.fenceNFTs[index]=id
}
func settleFarmerPack(cur realm,treasury address,pack string,version int,amount int64){
 if growPackFind(pack).role!="Farmer"{panic("stale GROW pack quote")}
 settleProductivePack(cur,treasury,pack,version,amount)
}



// Evaluate the whole Rancher bundle before payment, including the capacity
// contributed by its expansion rights. Hives and colonies have separate slots.
func ranchPackPreflight(owner address,p growPackSpec)string{
 f:=requireFarm(owner)
 if propertyLedger==nil||productiveLedger==nil{return "ranch NFT ledger unavailable"}
 var extraTier [3]int
 var extraAnimal [3]int
 extraHive,props,animals:=0,0,0
 for _,item:=range p.nfts{
  if item.quantity<1{return "invalid Rancher pack item"}
  k:=ranchExpansionIndex(item.kind)
  if k>=0{extraTier[k]+=item.quantity;props+=item.quantity;continue}
  k=ranchClass(item.kind)
  if k>=0{extraAnimal[k]+=item.quantity;animals+=item.quantity;continue}
  if item.kind=="beehive"{extraHive+=item.quantity;props+=item.quantity;continue}
  return "invalid Rancher pack item"
 }
 if propertySequence>maxBalance-props||henCount>maxBalance-animals{return "ranch NFT supply unavailable"}
 freeAnimals:=0;for _,id:=range f.animalIDs{if id==0{freeAnimals++}}
 freeHives:=0;for _,id:=range f.hiveIDs{if id==0{freeHives++}}
 if animals>freeAnimals||extraHive>freeHives{return "ranch portfolio capacity"}
 for k:=0;k<3;k++{
  tier:=ranchTier(f,k)
  limit:=ranchUsableCapacity(f,k)
  if extraTier[k]>0{
   if extraTier[k]>3-tier||(tier>0&&propertyListings.get(f.ranchExpansion[k][tier-1]).price!=0){return "ranch expansion capacity"}
   for i:=tier;i<tier+extraTier[k];i++{if f.ranchExpansion[k][i]!=0{return "ranch expansion index unavailable"}}
   limit=ranchTierCapacity[tier+extraTier[k]]
  }
  if k<2{if ranchClassUsage(f,k)+extraAnimal[k]>limit{return "animal capacity"}}else{
   if f.ownedColonies+extraAnimal[k]>limit||hiveCount(f)+extraHive>limit{return "apiary capacity"}
  }
 }
 return ""
}
func facilityPackPreflight(owner address,p growPackSpec)string{
 f:=requireFarm(owner);props,tools:=0,0
 for _,item:=range p.nfts{
  if item.quantity<1{return "invalid facility pack item"}
  if item.kind==p.role{
   if e:=packExpansionPreflight(f,p.role,item.quantity);e!=""{return e}
   props+=item.quantity
  }else if p.role=="Chef"&&(item.kind=="blender"||item.kind=="coffeeMachine"){
   i:=farmToolIndex(item.kind)
   if i<0||item.quantity!=1||f.farmToolIDs[i]!=0||farmToolMax(item.kind)<1{return "paid tool slot unavailable"}
   tools++
  }else{return "invalid facility pack item"}
 }
 if propertyLedger==nil||propertySequence>maxBalance-props{return "property supply unavailable"}
 if tools>0&&(toolLedger==nil||toolSequence>maxBalance-tools){return "tool supply unavailable"}
 return ""
}
func productivePackPreflight(owner address,p growPackSpec)string{
 if e:=lampPackPreflight(owner,p);e!=""{return e}
 base,_:=lampPackBase(p)
 return productivePackBasePreflight(owner,base)
}
func productivePackBasePreflight(owner address,p growPackSpec)string{
 f:=farms.get(owner)
 if p.category!="productive"||CharacterNFTID(owner)==0||!starterComplete(f)||f.profession!=p.role{return "matching free profession starter required"}
 if ProductivePackClaim(owner)!="missing"{return "productive pack already claimed"}
 if p.role=="Farmer"{return farmerPackPreflight(owner,p)}
 if e:=packStockPreflight(f,p);e!=""{return e}
 switch p.role{
 case "Rancher":return ranchPackPreflight(owner,p)
 case "Chef","Craftsman":return facilityPackPreflight(owner,p)
 }
 return "invalid productive role"
}
func mintPackRanchExpansion(owner address,kind string){
 f:=requireFarm(owner);k:=ranchExpansionIndex(kind)
 if k<0||f.profession!="Rancher"||propertyLedger==nil||propertySequence>=maxBalance{panic("ranch expansion unavailable")}
 tier:=ranchTier(f,k)
 if tier>=3||f.ranchExpansion[k][tier]!=0||(tier>0&&propertyListings.get(f.ranchExpansion[k][tier-1]).price!=0){panic("ranch expansion capacity")}
 id:=propertySequence+1
 if e:=propertyLedger.Mint(owner,assetID(id));e!=nil{panic(e.Error())}
 propertySequence=id;propertyKinds.set(id,kind);f.ranchExpansion[k][tier]=id
}
func mintPackHive(owner address){
 f:=requireFarm(owner);slot:=freeHiveSlot(f)
 if f.profession!="Rancher"||slot<0||propertyLedger==nil||propertySequence>=maxBalance{panic("hive capacity")}
 id:=propertySequence+1
 if e:=propertyLedger.Mint(owner,assetID(id));e!=nil{panic(e.Error())}
 propertySequence=id;propertyKinds.set(id,"beehive");f.hiveIDs[slot]=id
}
func mintPackAnimal(owner address,kind string,now int64){
 f:=requireFarm(owner);k:=ranchClass(kind)
 if f.profession!="Rancher"||k<0||henCount>=maxBalance||productiveLedger==nil{panic("animal unavailable")}
 if k<2{
  if ranchClassUsage(f,k)>=ranchSpeciesCapacity(f,kind){panic("animal capacity")}
  mintStarterAnimal(owner,kind,now);f.achievements|=16;return
 }
 slot:=freeAnimalSlot(f)
 if slot<0||f.ownedColonies>=ranchSpeciesCapacity(f,kind){panic("colony capacity")}
 id:=henCount+1;must(mintProductive(owner,id))
 henCount=id;f.ownedColonies++;f.animalIDs[slot]=id
 hens.set(id,&hen{kind:"beeColony",bee:beeCare{health:100,population:1000,hunger:20,thirst:20,cleanliness:100,strength:100,quality:100}})
}
func mintPackChefTool(owner address,kind string){
 f:=requireFarm(owner);i:=farmToolIndex(kind);uses:=farmToolMax(kind)
 if f.profession!="Chef"||(kind!="blender"&&kind!="coffeeMachine")||i<0||uses<1||f.farmToolIDs[i]!=0||toolLedger==nil||toolSequence>=maxBalance{panic("paid tool slot unavailable")}
 id:=toolSequence+1
 if e:=toolLedger.Mint(owner,assetID(id));e!=nil{panic(e.Error())}
 toolSequence=id;farmToolRecords.set(id,&farmToolRecord{kind:kind,uses:uses});f.farmToolIDs[i]=id
}
func deliverProductivePack(cur realm,owner address,p growPackSpec,now int64){
 f:=requireFarm(owner)
 for _,item:=range p.nfts{
  for i:=0;i<item.quantity;i++{
   switch item.kind{
   case "land","Chef","Craftsman":mintPackExpansion(owner,item.kind)
   case "fence":mintPackFence(owner)
   case "lamp":mintPackLamp(cur,owner)
   case "coopExpansion","barnExpansion","apiaryLand":mintPackRanchExpansion(owner,item.kind)
   case "beehive":mintPackHive(owner)
   case "hen","cow","beeColony":mintPackAnimal(owner,item.kind,now)
   case "blender","coffeeMachine":mintPackChefTool(owner,item.kind)
   default:panic("invalid productive pack item")
   }
  }
 }
 for _,item:=range p.stock{v:=stock(f,item.kind);*v+=item.quantity}
 productivePackClaims.Set(string(owner),p.id)
}
func settleProductivePack(cur realm,treasury address,pack string,version int,amount int64){
 buyer:=profileActor(cur);p:=growPackFind(pack)
 if p.category!="productive"||version!=growPackCatalogVersion||amount<=0||amount!=p.price{panic("stale GROW pack quote")}
 must(productivePackPreflight(buyer,p))
 payGrowPack(cur,buyer,treasury,pack,amount)
 deliverProductivePack(cur,buyer,p,time.Now().Unix())
 recordPackSale(buyer,pack,amount)
}
// Read-only full productive eligibility (not a promise of public availability).
func ProductivePackEligibility(owner address,pack string)string{
 p:=growPackFind(pack);if p.category!="productive"{return "invalid"}
 if e:=productivePackPreflight(owner,p);e!=""{return e};return "eligible"
}



// A market snapshot cannot become valid again after a transfer or equip cycle.
// The existing market handles quote expiry, exact GROW payment and atomic rollback.
func cosmeticRevision(id int)int{
 v:=cosmeticRevisions.Get(strconv.Itoa(id));if v==nil{return 0};return v.(int)
}
func bumpCosmeticRevision(id int){
 n:=cosmeticRevision(id);if n>=maxBalance{panic("cosmetic revision exhausted")}
 cosmeticRevisions.Set(strconv.Itoa(id),n+1)
}
func cosmeticMarketQuote(owner address,id int)string{
 p:=cosmeticInventoryFor(owner);k:=cosmeticKind(id);slot:=cosmeticSlot(k)
 if id<1||id>maxBalance||slot<0||k=="founderBadge"||cosmeticOwner(id)!=owner||cosmeticIndex(p,id)<0||CharacterNFTID(owner)==0{return "unavailable"}
 if p.equipped[slot]==id||cosmeticRevision(id)>=maxBalance{return "unavailable"}
 return k+","+strconv.Itoa(cosmeticRevision(id))
}

// Shared payment invariant for every fixed-price bundle. No caller-supplied
// recipient is exposed through the public purchase route.
func payGrowPack(cur realm,buyer,treasury address,pack string,amount int64){
 if amount<=0{panic("invalid pack amount")}
 if !treasury.IsValid()||treasury==buyer||treasury==cur.Address()||treasury==grow.Vault(){panic("invalid pack treasury")}
 key:=growPackReceiptKey(buyer,pack)
 if growPackReceipts.Get(key)!=nil{panic("pack receipt already exists")}
 if growPackPaidCount>=9223372036854775807||growPackGross>9223372036854775807-amount{panic("pack revenue limit")}
 if grow.Allowance(buyer,cur.Address())!=amount||grow.BalanceOf(buyer)<amount{panic("exact GROW allowance and balance required")}
 grow.TransferFrom(cross(cur),buyer,treasury,amount)
}
func recordPackSale(buyer address,pack string,amount int64){
 growPackReceipts.Set(growPackReceiptKey(buyer,pack),amount)
 growPackPaidCount++;growPackGross+=amount
}
