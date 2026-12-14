package growhaven_v0_1_6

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
const lampArtwork=`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 480 480" role="img" aria-label="Growhaven lantern"><defs><radialGradient id="night" cx=".5" cy=".42" r=".72"><stop stop-color="#50644b"/><stop offset="1" stop-color="#20382e"/></radialGradient><radialGradient id="glow"><stop stop-color="#ffe8a1" stop-opacity=".9"/><stop offset="1" stop-color="#e7ad54" stop-opacity="0"/></radialGradient><linearGradient id="glass" x1="0" y1="0" x2="1" y2="1"><stop stop-color="#fff1ba"/><stop offset=".6" stop-color="#eeb95e"/><stop offset="1" stop-color="#b77934"/></linearGradient></defs><rect width="480" height="480" rx="28" fill="#d7ba81"/><rect x="12" y="12" width="456" height="456" rx="21" fill="url(#night)" stroke="#8e7148" stroke-width="3"/><path d="M23 320 112 261 198 300 299 247 456 320v72H23Z" fill="#2b4537"/><path d="M23 354 142 313 230 344 345 311 456 349v43H23Z" fill="#36533d"/><circle cx="240" cy="195" r="166" fill="url(#glow)"/><g fill="#f7d58c"><circle cx="105" cy="94" r="2"/><circle cx="369" cy="107" r="3"/><circle cx="321" cy="63" r="2"/></g><ellipse cx="240" cy="359" rx="89" ry="15" fill="#152b23" opacity=".65"/><g stroke="#412c23" stroke-width="5" stroke-linejoin="round"><path d="m170 341 69-18 70 18-69 28Z" fill="#946647"/><path d="m170 341 70 28 69-28v12l-69 27-70-27Z" fill="#65462f"/><path d="M226 247h28v96l-14 8-14-8Z" fill="#795139"/><path d="m173 125 67-29 67 29v108l-67 29-67-29Z" fill="url(#glass)"/><path d="m240 154 67-29v108l-67 29Z" fill="#cb8d42" opacity=".65"/><path d="m164 125 76-75 76 75-76 35Z" fill="#9b6e44"/><path d="m240 50 76 75-76 35Z" fill="#644732"/><path d="m240 40 9 12-9 10-9-10Z" fill="#e6bc70"/><path d="m167 226 73 30 73-30v15l-73 29-73-29Z" fill="#755037"/><path d="M240 158v101M173 128v107m134-107v106M205 144v95m70-95v95" fill="none" stroke-width="7"/><path d="m181 169 19 8m-19 9 19 8m50-18 18-8" stroke="#fff3c2" stroke-width="3" stroke-linecap="round" opacity=".8"/></g><path d="M76 393h328" stroke="#ad905d" opacity=".7"/><text x="240" y="420" text-anchor="middle" font-family="Georgia,serif" font-size="24" fill="#f4dfad">Workspace Lantern</text><text x="240" y="443" text-anchor="middle" font-family="sans-serif" font-size="11" letter-spacing="3" fill="#c8bb90">GROWHAVEN</text></svg>`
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
