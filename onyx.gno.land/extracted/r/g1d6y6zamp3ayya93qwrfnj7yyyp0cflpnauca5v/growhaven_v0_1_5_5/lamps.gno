package growhaven_v0_1_5_5

import ("strconv";"encoding/base64";"gno.land/p/nt/avl/v0";"gno.land/p/nt/grc721/v0")

// Provisional one lamp per paid profession bundle. Free lighting remains.
const lampPackPolicyApproved=false
const lampPackQuantity=1
var lampToken *grc721.Token
var lampLedger *grc721.PrivateLedger
var lampSequence int
var lampByOwner avl.Tree
var lampRecords avl.Tree
type lampRecord struct{role,area string;slot int}
func lampID(owner address)int{
 v:=lampByOwner.Get(string(owner));if v==nil{return 0};return v.(int)
}
func lampOwner(id int)address{
 if lampToken==nil||id<1||id>lampSequence{return address("")}
 a,e:=lampToken.OwnerOf(assetID(id));if e!=nil{return address("")};return a
}
func readLamp(id int)lampRecord{
 v:=lampRecords.Get(strconv.Itoa(id));if v==nil{return lampRecord{slot:-1}};return v.(lampRecord)
}
func lampPackBase(p growPackSpec)(growPackSpec,int){
 base:=p;base.nfts=nil
 count:=0
 for _,item:=range p.nfts{if item.kind=="lamp"{count+=item.quantity}else{base.nfts=append(base.nfts,item)}}
 return base,count
}
func lampPackPreflight(owner address,p growPackSpec)string{
 f:=farms.get(owner)
 if !starterComplete(f)||p.category!="productive"||f.profession!=p.role||!validRole(p.role){return "matching free profession starter required"}
 _,count:=lampPackBase(p)
 if count!=lampPackQuantity||lampID(owner)!=0||lampSequence>=maxBalance{return "lamp pack capacity"}
 return ""
}
func mintPackLamp(cur realm,owner address){
 f:=requireFarm(owner)
 if !starterComplete(f)||!validRole(f.profession)||lampID(owner)!=0||lampSequence>=maxBalance{panic("lamp unavailable")}
 if lampToken==nil{lampToken,lampLedger=grc721.NewToken("Growhaven lanterns","GH_LAMP",0,cur)}
 id:=lampSequence+1
 if err:=lampLedger.Mint(owner,assetID(id));err!=nil{panic(err.Error())}
 lampSequence=id;lampByOwner.Set(string(owner),id)
 lampRecords.Set(strconv.Itoa(id),lampRecord{role:f.profession,slot:-1})
}
func lampSlotAvailable(f *farm,role,area string,slot int)bool{
 if f==nil||f.profession!=role||slot<0{return false}
 switch role{
 case "Farmer":return area=="plot"&&slot<landSize(f)&&!propertyLandLocked(f,slot)
 case "Rancher":
  k:=-1
  switch area{case "coop":k=0;case "barn":k=1;case "apiary":k=2}
  return k>=0&&slot<ranchUsableCapacity(f,k)
 case "Chef":return area=="kitchen"&&validSlot(f,role,slot)
 case "Craftsman":return area=="workshop"&&validSlot(f,role,slot)
 }
 return false
}
func PlaceLamp(cur realm,id int,area string,slot int){
 owner:=profileActor(cur);f:=farms.get(owner);r:=readLamp(id)
 if !starterComplete(f)||id<=0||lampID(owner)!=id||lampOwner(id)!=owner||!lampSlotAvailable(f,r.role,area,slot){panic("lamp placement unavailable")}
 r.area=area;r.slot=slot;lampRecords.Set(strconv.Itoa(id),r)
}
func RemoveLamp(cur realm,id int){
 owner:=profileActor(cur);r:=readLamp(id)
 if id<=0||lampID(owner)!=id||lampOwner(id)!=owner||r.slot<0{panic("lamp removal unavailable")}
 r.area="";r.slot=-1;lampRecords.Set(strconv.Itoa(id),r)
}
func TransferLamp(cur realm,to address,id int){
 owner:=profileActor(cur);r:=readLamp(id);f:=farms.get(to)
 if id<=0||owner==to||!to.IsValid()||lampOwner(id)!=owner||lampID(owner)!=id||lampID(to)!=0||r.slot!=-1||!starterComplete(f)||f.profession!=r.role{panic("lamp transfer unavailable")}
 if err:=lampLedger.TransferFrom(owner,owner,to,assetID(id));err!=nil{panic(err.Error())}
 lampByOwner.Set(string(owner),0);lampByOwner.Set(string(to),id)
}
func LampCollectionID()string{if lampToken==nil{return ""};return lampToken.ID()}
func LampTotalSupply()int64{if lampToken==nil{return 0};return lampToken.TotalSupply()}
func LampOwnerOf(tid string)address{
 a:=lampOwner(parseTokenID(tid));if a==address(""){panic("lamp missing")};return a
}
// v1|token id|profession|area|zero-based slot|valid placement
func LampState(owner address)string{
 id:=lampID(owner);if id==0{return "missing"}
 if lampOwner(id)!=owner{panic("lamp ownership index inconsistent")}
 r:=readLamp(id);f:=farms.get(owner)
 return "v1|"+strconv.Itoa(id)+"|"+r.role+"|"+r.area+"|"+strconv.Itoa(r.slot)+"|"+strconv.FormatBool(starterComplete(f)&&lampSlotAvailable(f,r.role,r.area,r.slot))
}
const lampArtwork=`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 320 320"><rect width="320" height="320" rx="24" fill="#34483d"/><circle cx="160" cy="127" r="104" fill="#dcb875" opacity=".24"/><path d="M90 268h140M160 268V178" stroke="#513c29" stroke-width="18" stroke-linecap="round"/><rect x="110" y="81" width="100" height="96" rx="8" fill="#f8d48a" stroke="#68472d" stroke-width="10"/><path d="M99 81l61-48 61 48z" fill="#885c38" stroke="#513c29" stroke-width="6" stroke-linejoin="round"/><path d="M135 87v84m50-84v84" stroke="#68472d" stroke-width="6"/><rect x="102" y="174" width="116" height="12" rx="4" fill="#513c29"/></svg>`
func LampImageURI(tid string)string{
 if lampOwner(parseTokenID(tid))==address(""){panic("lamp missing")}
 return "data:image/svg+xml;base64,"+base64.StdEncoding.EncodeToString([]byte(lampArtwork))
}
func LampMetadataJSON(tid string)string{
 id:=parseTokenID(tid);if lampOwner(id)==address(""){panic("lamp missing")}
 r:=readLamp(id)
 return `{"name":"Growhaven Lantern #`+tid+`","description":"Optional workspace lantern. No passive reward.","image":"`+LampImageURI(tid)+`","properties":{"collection":"GH_LAMP","profession":"`+r.role+`","token_id":"`+tid+`"}}`
}
func LampTokenURI(tid string)string{return "data:application/json;base64,"+base64.StdEncoding.EncodeToString([]byte(LampMetadataJSON(tid)))}
func GrowPackCatalogVersion()int{return growPackCatalogVersion}
