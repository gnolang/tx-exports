package growhaven_v0_1_5_5

import "strconv"

// Fixed catalog v1 from docs/character-cosmetic-nft-plan.md.
// Read-only catalogue. Checkout is separate and restricted to Onyx testnet.
const growPackCatalogVersion=2
const growPackPurchasesEnabled=true
type growPackItem struct{kind string;quantity int}
type growPackSpec struct{id,category,role,title string;price int64;nfts,stock []growPackItem}
func growPackSpecs()[]growPackSpec{
 return []growPackSpec{
 {"village-style","cosmetic","","Village Style",5000000,[]growPackItem{{"villageShirt",1},{"villageBottom",1},{"strawHat",1}},[]growPackItem{}},
 {"adventurer","cosmetic","","Adventurer",15000000,[]growPackItem{{"adventurerJacket",1},{"adventurerTrousers",1},{"adventurerBoots",1},{"adventurerHat",1},{"adventurerBackpack",1},{"adventurerGlasses",1}},[]growPackItem{}},
 {"founder","cosmetic","","Founder",30000000,[]growPackItem{{"founderJacket",1},{"founderBottom",1},{"founderBoots",1},{"founderHat",1},{"founderBackpack",1},{"founderGlasses",1},{"founderHair",1},{"founderBadge",1},{"founderCape",1}},[]growPackItem{}},
 {"farmer-basic","productive","Farmer","Farmer Basic",15000000,[]growPackItem{{"lamp",lampPackQuantity},{"land",2}},[]growPackItem{{"seed",6},{"cornSeed",3},{"fertilizer",2}}},
 {"farmer-plus","productive","Farmer","Farmer Plus",35000000,[]growPackItem{{"lamp",lampPackQuantity},{"land",3},{"fence",1}},[]growPackItem{{"seed",12},{"cornSeed",6},{"fertilizer",4}}},
 {"farmer-pro","productive","Farmer","Farmer Pro",60000000,[]growPackItem{{"lamp",lampPackQuantity},{"land",5},{"fence",2}},[]growPackItem{{"seed",18},{"cornSeed",9},{"fertilizer",6}}},
 {"rancher-basic","productive","Rancher","Rancher Basic",15000000,[]growPackItem{{"lamp",lampPackQuantity},{"cow",1},{"hen",1}},[]growPackItem{{"poultryFeed",4},{"cattleFeed",4},{"water",8}}},
 {"rancher-plus","productive","Rancher","Rancher Plus",35000000,[]growPackItem{{"lamp",lampPackQuantity},{"barnExpansion",1},{"coopExpansion",1},{"cow",1},{"hen",1}},[]growPackItem{{"poultryFeed",8},{"cattleFeed",8},{"water",16}}},
 {"rancher-pro","productive","Rancher","Rancher Pro",60000000,[]growPackItem{{"lamp",lampPackQuantity},{"barnExpansion",1},{"coopExpansion",1},{"apiaryLand",1},{"beehive",1},{"beeColony",1},{"cow",1},{"hen",1}},[]growPackItem{{"poultryFeed",12},{"cattleFeed",12},{"water",24},{"sugarSyrup",4},{"animalMedicine",2}}},
 {"chef-basic","productive","Chef","Chef Basic",15000000,[]growPackItem{{"lamp",lampPackQuantity},{"Chef",1},{"blender",1}},[]growPackItem{{"wheat",6},{"eggs",4},{"milk",4},{"vegetables",4}}},
 {"chef-plus","productive","Chef","Chef Plus",35000000,[]growPackItem{{"lamp",lampPackQuantity},{"Chef",2},{"blender",1},{"coffeeMachine",1}},[]growPackItem{{"wheat",12},{"eggs",8},{"milk",8},{"vegetables",8}}},
 {"chef-pro","productive","Chef","Chef Pro",60000000,[]growPackItem{{"lamp",lampPackQuantity},{"Chef",3},{"blender",1},{"coffeeMachine",1}},[]growPackItem{{"wheat",18},{"eggs",12},{"milk",12},{"vegetables",12}}},
 {"craftsman-basic","productive","Craftsman","Craftsman Basic",15000000,[]growPackItem{{"lamp",lampPackQuantity},{"Craftsman",1}},[]growPackItem{{"wood",12},{"stone",6},{"ironOre",6},{"cloth",4},{"parts",4}}},
 {"craftsman-plus","productive","Craftsman","Craftsman Plus",35000000,[]growPackItem{{"lamp",lampPackQuantity},{"Craftsman",2}},[]growPackItem{{"wood",24},{"stone",12},{"ironOre",12},{"cloth",8},{"parts",8}}},
 {"craftsman-pro","productive","Craftsman","Craftsman Pro",60000000,[]growPackItem{{"lamp",lampPackQuantity},{"Craftsman",3}},[]growPackItem{{"wood",36},{"stone",18},{"ironOre",18},{"cloth",12},{"parts",12}}},
 }
}
func growPackFind(id string)growPackSpec{
 for _,p:=range growPackSpecs(){if p.id==id{return p}}
 return growPackSpec{}
}
func growPackItems(items []growPackItem)string{
 out:="";for i,item:=range items{if i>0{out+=";"};out+=item.kind+","+strconv.Itoa(item.quantity)}
 return out
}
func growPackNFTCount(p growPackSpec)int{
 n:=0;for _,item:=range p.nfts{n+=item.quantity};return n
}
func growPackRow(p growPackSpec)string{
 return p.id+"|"+p.category+"|"+p.role+"|"+p.title+"|"+strconv.FormatInt(p.price,10)+"|"+strconv.Itoa(growPackNFTCount(p))+"|"+growPackItems(p.nfts)+"|"+growPackItems(p.stock)
}
// v1|availability|id|category|role|title|microGROW|NFT count|NFT items|consumables.
func GrowPackTerms(id string)string{
 p:=growPackFind(id);if p.id==""{return "invalid"}
 return "v1|"+growPackAvailability()+"|"+growPackRow(p)
}
// Bounded list: exactly three cosmetic and twelve profession offers.
func GrowPackCatalog()string{
 out:="v1|"+growPackAvailability()
 for _,p:=range growPackSpecs(){out+="\n"+growPackRow(p)}
 return out
}
// Full preflight; availability does not imply sufficient GROW or allowance.
func growPackAvailability()string{
 if !growPackPurchasesEnabled||!lampPackPolicyApproved{return "COMING_SOON"}
 return "AVAILABLE"
}
func GrowPackPreview(owner address,id string)string{
 if CharacterNFTID(owner)==0{return "character required"}
 if e:=GrowPackEligibility(owner,id);e!="eligible"{return e}
 if !growPackPurchasesEnabled||!lampPackPolicyApproved{return "coming soon"}
 return "eligible"
}
