package growhaven_v0_1_4

import (
 "strconv"
 "time"
 "gno.land/p/nt/avl/v0"
)

// The existing GH_TOOL GRC721 ledger and ID sequence are shared with legacy
// generic equipped tools. Each typed tool has its own durable NFT record.
// One owned NFT per type per farm bounds the owner index and market access.
var farmToolKinds=[18]string{"hoe","sickle","wateringCan","sprayer","irrigationKit","manureShovel","milkBucket","eggBasket","beeSmoker","honeyExtractor","chefKnife","cookingPot","oven","blender","coffeeMachine","hammer","saw","anvil"}
type farmToolRecord struct{kind string;uses,nonce,price,repairNonce int;deadline int64;equipped bool}
type farmToolTable struct{tree avl.Tree}
func(t *farmToolTable)get(id int)*farmToolRecord{
 v:=t.tree.Get(strconv.Itoa(id));if v==nil{return nil};return v.(*farmToolRecord)
}
func(t *farmToolTable)set(id int,r *farmToolRecord){t.tree.Set(strconv.Itoa(id),r)}
var farmToolRecords farmToolTable
func farmToolIndex(kind string)int{for i:=0;i<len(farmToolKinds);i++{if farmToolKinds[i]==kind{return i}};return -1}
func typedToolRole(i int)string{if i<0||i>=len(farmToolKinds){return ""};if i<5{return "Farmer"};if i<10{return "Rancher"};if i<15{return "Chef"};return "Craftsman"}
func farmToolMax(kind string)int{switch kind{case "hoe","sickle","wateringCan","sprayer":return 50;case "irrigationKit":return 24;case "manureShovel","milkBucket","eggBasket","beeSmoker":return 50;case "honeyExtractor","oven","coffeeMachine":return 100;case "chefKnife","cookingPot","blender","hammer","saw","anvil":return 50};return 0}

func finishFarmTool(owner address,slot int,now int64)string{
 f:=farms.get(owner)
 if f==nil||f.profession!="Craftsman"||slot<0||slot>=facility(f,"Craftsman")||toolLedger==nil||toolSequence>=maxBalance{return "NFT tool craft unavailable"}
 j:=f.craftJobs[slot];i:=farmToolIndex(j.item)
 if i<0||j.ready==0||j.ready>now||f.farmToolIDs[i]!=0{return "tool not ready or portfolio full"}
 id:=toolSequence+1
 if e:=toolLedger.Mint(owner,assetID(id));e!=nil{return e.Error()}
 toolSequence=id;farmToolRecords.set(id,&farmToolRecord{kind:j.item,uses:farmToolMax(j.item)})
 f.farmToolIDs[i]=id;f.craftJobs[slot]=craftJob{};f.achievements|=64;recordPrimaryProduction(f,"Craftsman",now);recordDailyWork(f,now);work(f)
 return ""
}
func FinishFarmTool(cur realm,slot int){owner:=caller(cur);initTools(cur);must(finishFarmTool(owner,slot,time.Now().Unix()))}

func useFarmTool(f *farm,kind string)bool{
 i:=farmToolIndex(kind);if i<0{return false}
 if f.profession!=typedToolRole(i){return false}
 id:=f.farmToolIDs[i];if id==0{return false}
 r:=farmToolRecords.get(id)
 if r==nil||r.kind!=kind||farms.get(toolOwner(id))!=f{panic("farm tool ledger inconsistent")}
 if r.uses<=0||r.price!=0||!r.equipped{return false}
 r.uses--;if r.uses==0{r.equipped=false};return true
}
func farmPlantDuration(f *farm,base int64)int64{
 requireFarmerLand(f)
 n:=workDuration(f,base);if useFarmTool(f,"hoe"){n-=5};return n
}
func farmHarvestTool(f *farm){if useFarmTool(f,"sickle"){f.energy=clampNeed(f.energy+1)}}
func irrigationReduction(f *farm,care *cropCare)int64{
 n:=int64(15)
 if useFarmTool(f,"wateringCan"){n+=2}
 if useFarmTool(f,"irrigationKit"){care.irrigated=true;n+=5}
 return n
}

// Broken NFTs remain owned and repairable. No replacement mint and no reset
// of listing nonce or tool identity. Parts are consumed by the owner.
func repairFarmTool(owner address,id int)string{
 f:=farms.get(owner);r:=farmToolRecords.get(id)
 if f==nil||r==nil||toolOwner(id)!=owner||r.price!=0||r.uses>=farmToolMax(r.kind)||f.parts<1{return "NFT tool repair unavailable"}
 f.parts--;r.uses+=10;if r.uses>farmToolMax(r.kind){r.uses=farmToolMax(r.kind)}
 return ""
}
func RepairFarmTool(cur realm,tid string){must(repairFarmTool(caller(cur),parseTokenID(tid)))}
func moveFarmTool(owner,to address,id int,settlement bool)string{
 a,b:=farms.get(owner),farms.get(to);r:=farmToolRecords.get(id)
 if a==nil||b==nil||r==nil||owner==to||toolOwner(id)!=owner||r.equipped||(!settlement&&r.price!=0){return "NFT tool transfer unavailable"}
 i:=farmToolIndex(r.kind)
 if i<0||a.farmToolIDs[i]!=id||b.farmToolIDs[i]!=0{return "NFT tool portfolio full or inconsistent"}
 if e:=toolLedger.TransferFrom(owner,owner,to,assetID(id));e!=nil{return e.Error()}
 a.farmToolIDs[i]=0;b.farmToolIDs[i]=id;r.price=0;r.deadline=0;r.equipped=false
 return ""
}
func listFarmTool(owner address,id int,r *farmToolRecord,price int,ttl,now int64)(int,string){
 if toolOwner(id)!=owner||r.equipped||r.price!=0||r.nonce>=maxBalance||price<1||price>maxAssetPrice||ttl<60||ttl>604800{return 0,"NFT tool listing unavailable"}
 r.nonce++;r.price=price;r.deadline=now+ttl;return r.nonce,""
}
func closeFarmToolListing(actor address,id int,r *farmToolRecord,nonce int,now int64,expire bool)string{
 if toolOwner(id)==address("")||r.price==0||r.nonce!=nonce{return "NFT tool listing unavailable"}
 if expire{if now<r.deadline{return "tool listing not expired"}}else if actor!=toolOwner(id){return "tool listing owner required"}
 r.price=0;r.deadline=0;return ""
}
func buyFarmTool(buyer address,id int,r *farmToolRecord,nonce,price int,now int64)string{
 owner:=toolOwner(id);a,b:=farms.get(owner),farms.get(buyer)
 if a==nil||b==nil||buyer==owner||r.price<1||r.price!=price||r.nonce!=nonce||now>=r.deadline||b.coins<price||a.coins+a.locked>maxBalance-price{return "NFT tool purchase unavailable"}
 if e:=moveFarmTool(owner,buyer,id,true);e!=""{return e}
 b.coins-=price;a.coins+=price;syncWealthRank(b);syncWealthRank(a);role:=roleIndex(typedToolRole(farmToolIndex(r.kind)));b.cashFlows[role].playerPurchases+=int64(price);a.cashFlows[4].playerSales+=int64(price)
 return ""
}
func FarmEquipmentState(owner address)string{return typedEquipmentState(owner,0,5)}
func RanchEquipmentState(owner address)string{return typedEquipmentState(owner,5,10)}
func ChefEquipmentState(owner address)string{return typedEquipmentState(owner,10,15)}
func typedEquipmentState(owner address,start,end int)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v2"
 for i:=start;i<end;i++{
  id:=f.farmToolIDs[i];if id==0{continue}
  r:=farmToolRecords.get(id);if r==nil||toolOwner(id)!=owner{panic("farm tool ledger inconsistent")}
  out+="|"+strconv.Itoa(id)+","+r.kind+","+strconv.Itoa(r.uses)+","+strconv.Itoa(farmToolMax(r.kind))+","+strconv.FormatBool(r.price!=0)
 }
 return out
}
func farmToolMetadata(tid string,r *farmToolRecord)string{
 return `{"name":"Growhaven `+r.kind+` #`+tid+`","description":"Repairable professional equipment. Live durability is read from ToolDurability.","image":"data:image/svg+xml;base64,` +farmToolArtBase64(r.kind)+`","properties":{"schema":"growhaven.tool.v2","collection":"GH_TOOL","token_id":"`+tid+`"},"attributes":[{"trait_type":"Kind","value":"`+r.kind+`"},{"trait_type":"Maximum charges","value":`+strconv.Itoa(farmToolMax(r.kind))+`}]}`
}
