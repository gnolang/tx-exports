package growhaven_v0_1_5_5

import "strconv"

// Provisional deterministic 1-3 second reduction on the paid expansion
// slot itself. Starter titles have no added effect. No extra slots or yield.
func estateTraitGrade(id int)int{
 if id<=0||id>maxBalance{return 0}
 return 1+(id-1)%3
}
func estateDuration(base int64,grade int)int64{
 if grade<0||grade>3{panic("invalid estate trait")}
 if base<=10{return base}
 n:=base-int64(grade)
 if n<10{return 10}
 return n
}
func estateSlotGrade(f *farm,kind string,slot int)int{
 if f==nil||slot<0{return 0}
 if kind=="land"{if f.profession!="Farmer"{return 0}}else if (kind!="Chef"&&kind!="Craftsman")||f.profession!=kind{return 0}
 base,limit:=propertyBounds(kind)
 if slot<base||slot>=limit||slot>=propertyCapacity(f,kind){return 0}
 p:=propertySlot(f,kind,slot-base)
 if p==nil||*p<=0||propertyKinds.get(*p)!=kind||farms.get(propertyOwner(*p))!=f||propertyListings.get(*p).price!=0{return 0}
 return estateTraitGrade(*p)
}
func estateSlotDuration(f *farm,kind string,slot int,base int64)int64{
 return estateDuration(base,estateSlotGrade(f,kind,slot))
}
// v1|kind|time reduction seconds. Only supported transferable expansions.
func ProductiveEstateTrait(id int)string{
 if id<=0||id>propertySequence||propertyOwner(id)==address(""){return "missing"}
 kind:=propertyKinds.get(id)
 n:=0;if kind=="land"||kind=="Chef"||kind=="Craftsman"{n=estateTraitGrade(id)}
 return "v1|"+kind+"|"+strconv.Itoa(n)
}
func livestockTraitGrade(h *hen,id int)int{
 if h==nil||h.starterTrait|| (assetKind(h)!="hen"&&assetKind(h)!="cow"&&assetKind(h)!="beeColony"){return 0}
 return estateTraitGrade(id)
}
func applyLivestockTrait(f *farm,h *hen,id int){
 f.energy=clampNeed(f.energy+livestockTraitGrade(h,id))
}
// v1|kind|energy per successful collection. No animal feed/timer changes.
func ProductiveLivestockTrait(id int)string{
 if id<=0||id>henCount{return "missing"}
 h:=hens.get(id);if h==nil||assetOwner(id)==address(""){return "missing"}
 return "v1|"+assetKind(h)+"|"+strconv.Itoa(livestockTraitGrade(h,id))
}
