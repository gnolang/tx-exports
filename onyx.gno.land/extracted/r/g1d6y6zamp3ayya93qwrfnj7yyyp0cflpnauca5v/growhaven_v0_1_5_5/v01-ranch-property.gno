package growhaven_v0_1_5_5

import "strconv"

// Each class has three sequential, tradable expansion rights in GH_PROPERTY.
// Base 3; rights raise capacity to 6, 12, and 24. The rights are portable;
// only the last right may leave, and only if remaining capacity is sufficient.
var ranchExpansionKinds=[3]string{"coopExpansion","barnExpansion","apiaryLand"}
var ranchTierCapacity=[4]int{3,6,12,24}
var ranchTierPrice=[3]int{60,120,240}
func ranchExpansionIndex(kind string)int{for i:=0;i<3;i++{if ranchExpansionKinds[i]==kind{return i}};return -1}
func ranchExpansionName(kind string)string{switch kind{case "coopExpansion":return "Chicken Coop Expansion";case "barnExpansion":return "Cattle Barn Expansion";case "apiaryLand":return "Apiary Land Expansion"};return "Ranch Expansion"}
func ranchTier(f *farm,k int)int{n:=0;for n<3&&f.ranchExpansion[k][n]!=0{n++};return n}
func ranchClass(kind string)int{switch kind{case "hen":return 0;case "cow":return 1;case "beeColony":return 2};return -1}
func ranchSpeciesCapacity(f *farm,kind string)int{
 k:=ranchClass(kind);if k<0{return 0}
 if f.profession!="Rancher"{if k==2{return 0};return 3}
 return ranchUsableCapacity(f,k)
}
func hiveCount(f *farm)int{n:=0;for i:=0;i<len(f.hiveIDs);i++{if f.hiveIDs[i]!=0{n++}};return n}
func ranchClassUsage(f *farm,k int)int{
 switch k{case 0:n:=f.ownedHens;if f.breedingJobs[0].ready!=0{n++};return n;case 1:n:=f.ownedCows;if f.breedingJobs[1].ready!=0{n++};return n;case 2:n:=hiveCount(f);if f.ownedColonies>n{return f.ownedColonies};return n}
 return 0
}
// While an expansion is listed, its extra capacity is reserved. Owners may
// still use base capacity, but cannot buy another animal or hive above it.
func ranchUsableCapacity(f *farm,k int)int{
 tier:=ranchTier(f,k);if tier>0&&propertyListings.get(f.ranchExpansion[k][tier-1]).price!=0{tier--}
 return ranchTierCapacity[tier]
}
func ranchManagedSlotAvailable(f *farm,kind string)bool{
 k:=ranchClass(kind);return f.profession=="Rancher"&&k>=0&&ranchClassUsage(f,k)<=ranchUsableCapacity(f,k)
}
func buyRanchExpansion(owner address,kind string)(int,string){
 f:=farms.get(owner);k:=ranchExpansionIndex(kind)
 if f==nil||f.profession!="Rancher"||k<0||propertyLedger==nil||propertySequence>=maxBalance{return 0,"ranch expansion unavailable"}
 tier:=ranchTier(f,k)
 if tier>=3||(tier>0&&propertyListings.get(f.ranchExpansion[k][tier-1]).price!=0)||f.coins<ranchTierPrice[tier]{return 0,"ranch expansion limit or funds"}
 id:=propertySequence+1
 if e:=propertyLedger.Mint(owner,assetID(id));e!=nil{return 0,e.Error()}
 if !pay(f,ranchTierPrice[tier]){panic("ranch expansion payment")}
 f.cashFlows[2].investment+=int64(ranchTierPrice[tier]);propertySequence=id;propertyKinds.set(id,kind);f.ranchExpansion[k][tier]=id;return id,""
}
func BuyRanchExpansion(cur realm,kind string)int{owner:=caller(cur);initProperty(cur);id,e:=buyRanchExpansion(owner,kind);must(e);return id}
func listRanchExpansion(owner address,id,price int,ttl,now int64)(int,string){
 f:=farms.get(owner);k:=ranchExpansionIndex(propertyKinds.get(id));r:=propertyListings.get(id)
 if f==nil||f.profession!="Rancher"||k<0||propertyOwner(id)!=owner||r.price!=0||r.nonce>=maxBalance||price<1||price>maxAssetPrice||ttl<60||ttl>604800{return 0,"ranch expansion listing unavailable"}
 tier:=ranchTier(f,k);if tier==0||f.ranchExpansion[k][tier-1]!=id||ranchClassUsage(f,k)>ranchTierCapacity[tier-1]{return 0,"expansion still occupied"}
 r.nonce++;r.price=price;r.deadline=now+ttl;propertyListings.set(id,r);return r.nonce,""
}
func moveRanchExpansion(owner,to address,id int,settlement bool)string{
 a,b:=farms.get(owner),farms.get(to);k:=ranchExpansionIndex(propertyKinds.get(id));r:=propertyListings.get(id)
 if a==nil||b==nil||a.profession!="Rancher"||b.profession!="Rancher"||k<0||owner==to||propertyLedger==nil||propertyOwner(id)!=owner||(!settlement&&r.price!=0){return "ranch expansion transfer unavailable"}
 at,bt:=ranchTier(a,k),ranchTier(b,k)
 if at==0||bt>=3||a.ranchExpansion[k][at-1]!=id||ranchClassUsage(a,k)>ranchTierCapacity[at-1]||(bt>0&&propertyListings.get(b.ranchExpansion[k][bt-1]).price!=0){return "ranch expansion capacity"}
 if e:=propertyLedger.TransferFrom(owner,owner,to,assetID(id));e!=nil{return e.Error()}
 a.ranchExpansion[k][at-1]=0;b.ranchExpansion[k][bt]=id;r.price=0;r.deadline=0;propertyListings.set(id,r);return ""
}
func ranchExpansionState(owner address,id int,kind string)string{
 f:=farms.get(owner);k:=ranchExpansionIndex(kind);if f==nil||k<0{return "missing"}
 for i:=0;i<3;i++{if f.ranchExpansion[k][i]==id{return "v1|"+strconv.Itoa(id)+"|"+kind+"|"+string(owner)+"|"+strconv.Itoa(i+2)+"|"+strconv.FormatBool(propertyListings.get(id).price==0)}}
 return "missing"
}
func RanchEstateCapacity(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1"
 for k:=0;k<3;k++{out+="|"+ranchExpansionKinds[k]+","+strconv.Itoa(ranchTier(f,k)+1)+","+strconv.Itoa(ranchClassUsage(f,k))+","+strconv.Itoa(ranchUsableCapacity(f,k))}
 return out
}
