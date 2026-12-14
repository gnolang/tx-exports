package growhaven_v0_1_5_5

import ("strconv";"time";"encoding/base64")

// Same GH_PROPERTY GRC721 ledger, sequence and listing nonce. The bounded
// owner index is not a second ownership ledger. Zero means an empty slot.
func fenceOwnedIndex(f *farm,id int)int{
 if f==nil||id<=0{return -1}
 for i,v:=range f.v013.fenceNFTs{if v==id{return i}}
 return -1
}
func freeFenceIndex(f *farm)int{
 if f==nil{return -1}
 for i,v:=range f.v013.fenceNFTs{if v==0{return i}}
 return -1
}
func fenceInstalledSlot(f *farm,id int)int{
 if f==nil||id<=0{return -1}
 for i,v:=range f.v013.installedFenceIDs{if v==id{return i}}
 return -1
}
func finishFenceNFT(owner address,slot int,now int64)(int,string){
 f:=farms.get(owner)
 if f==nil||f.profession!="Craftsman"||!hasStarterProperty(f)||slot<0||slot>=facility(f,"Craftsman")||propertyLedger==nil||propertySequence>=maxBalance{return 0,"fence craft unavailable"}
 j:=f.craftJobs[slot];index:=freeFenceIndex(f)
 if j.item!="fence"||j.ready<=0||j.ready>now||index<0{return 0,"fence not ready or portfolio full"}
 id:=propertySequence+1
 if e:=propertyLedger.Mint(owner,assetID(id));e!=nil{return 0,e.Error()}
 propertySequence=id;propertyKinds.set(id,"fence");f.v013.fenceNFTs[index]=id
 f.craftJobs[slot]=craftJob{};f.achievements|=64;recordPrimaryProduction(f,"Craftsman",now);recordDailyWork(f,now);work(f)
 return id,""
}
func FinishFenceNFT(cur realm,slot int)int{
 owner:=caller(cur);initProperty(cur);id,e:=finishFenceNFT(owner,slot,time.Now().Unix());must(e);return id
}
func changeFenceNFT(owner address,id,slot int,install bool)string{
 f:=farms.get(owner)
 if !hasStarterLand(f)||id<1||slot<0||slot>=12||propertyKinds.get(id)!="fence"||propertyOwner(id)!=owner||fenceOwnedIndex(f,id)<0||propertyListings.get(id).price!=0{return "fence ownership or slot unavailable"}
 current:=fenceInstalledSlot(f,id)
 if install{
  if current>=0||f.v013.installedFenceIDs[slot]!=0||f.fenceSlots[slot]||f.placedFences>=12{return "fence already installed or slot occupied"}
  f.v013.installedFenceIDs[slot]=id;f.fenceSlots[slot]=true;f.placedFences++
 }else{
  if current!=slot||f.v013.installedFenceIDs[slot]!=id||!f.fenceSlots[slot]||f.placedFences<1{return "fence not installed at slot"}
  f.v013.installedFenceIDs[slot]=0;f.fenceSlots[slot]=false;f.placedFences--
 }
 return ""
}
func InstallFenceNFT(cur realm,tid string,slot int){must(changeFenceNFT(caller(cur),parseTokenID(tid),slot,true))}
func RemoveFenceNFT(cur realm,tid string,slot int){must(changeFenceNFT(caller(cur),parseTokenID(tid),slot,false))}
func listFenceNFT(owner address,id,price int,ttl,now int64)(int,string){
 f:=farms.get(owner);r:=propertyListings.get(id)
 if f==nil||propertyOwner(id)!=owner||fenceOwnedIndex(f,id)<0||fenceInstalledSlot(f,id)>=0||r.price!=0||r.nonce>=maxBalance||price<1||price>maxAssetPrice||ttl<60||ttl>604800{return 0,"fence listing unavailable"}
 r.nonce++;r.price=price;r.deadline=now+ttl;propertyListings.set(id,r);return r.nonce,""
}
func moveFenceNFT(owner,to address,id int,settlement bool)string{
 a,b:=farms.get(owner),farms.get(to);r:=propertyListings.get(id)
 if a==nil||b==nil||owner==to||propertyLedger==nil||propertyOwner(id)!=owner||fenceInstalledSlot(a,id)>=0||(!settlement&&r.price!=0){return "fence transfer unavailable"}
 from,index:=fenceOwnedIndex(a,id),freeFenceIndex(b)
 if from<0||index<0||fenceOwnedIndex(b,id)>=0{return "fence portfolio unavailable"}
 if e:=propertyLedger.TransferFrom(owner,owner,to,assetID(id));e!=nil{return e.Error()}
 a.v013.fenceNFTs[from]=0;b.v013.fenceNFTs[index]=id;r.price=0;r.deadline=0;propertyListings.set(id,r)
 return ""
}
// Slot encoding: 0 = stored, 1..12 = installed physical slot + 1.
func fencePropertyState(owner address,id int)string{
 f:=farms.get(owner)
 if f==nil||fenceOwnedIndex(f,id)<0{return "missing"}
 slot:=fenceInstalledSlot(f,id)
 return "v1|"+strconv.Itoa(id)+"|fence|"+string(owner)+"|"+strconv.Itoa(slot+1)+"|"+strconv.FormatBool(slot>=0&&hasStarterLand(f))
}
func fencePortfolioRows(owner address,f *farm)string{
 out:=""
 for _,id:=range f.v013.fenceNFTs{
  if id==0{continue}
  if propertyOwner(id)!=owner||propertyKinds.get(id)!="fence"{panic("fence index inconsistent")}
  out+="|"+strconv.Itoa(id)+",fence,"+strconv.Itoa(fenceInstalledSlot(f,id)+1)
 }
 return out
}
func FencePortfolio(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1"+fencePortfolioRows(owner,f)
}
func fenceMetadata(tid string)string{
 svg:=`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 320 320"><rect width="320" height="320" rx="24" fill="#e7e9d2"/><path d="M0 225Q160 185 320 225V320H0Z" fill="#9cb782"/><g fill="#b18a58" stroke="#795938" stroke-width="4"><path d="M52 90L68 72L84 90V249H52Z"/><path d="M144 90L160 72L176 90V249H144Z"/><path d="M236 90L252 72L268 90V249H236Z"/><rect x="38" y="116" width="244" height="25" rx="3"/><rect x="38" y="184" width="244" height="25" rx="3"/></g><text x="160" y="292" text-anchor="middle" fill="#4c6546" font-family="sans-serif" font-size="19">FARMLAND FENCE</text></svg>`
 return `{"name":"Growhaven Fence #`+tid+`","description":"One reusable farmland fence segment.","image":"data:image/svg+xml;base64,`+base64.StdEncoding.EncodeToString([]byte(svg))+`","properties":{"schema":"growhaven.property.v1","collection":"GH_PROPERTY","token_id":"`+tid+`"},"attributes":[{"trait_type":"Kind","value":"fence"},{"trait_type":"Capacity units","value":1}]}`
}
