package growhaven_v0_1_5_5

import "strconv"

// Provisional deterministic crafted-tool trait, not random rarity or a
// guaranteed Coin return. Free starter tools retain existing effects.
// No extra output, quota, issuance, or staking reward is introduced here.
func craftedToolEndurance(id int)int{
 if id<=0||id>maxBalance{panic("invalid crafted tool id")}
 return 1+(id-1)%3
}
func consumeProductiveToolCharge(f *farm,r *farmToolRecord)bool{
 if f==nil||r==nil||r.uses<=0||r.price!=0||!r.equipped{return false}
 if r.endurance<0||r.endurance>3{panic("invalid tool trait")}
 r.uses--
 if r.uses==0{r.equipped=false}
 f.energy=clampNeed(f.energy+r.endurance)
 return true
}
// v1|kind|endurance energy per successful use|remaining charges|equipped
// Trait belongs to the token and persists through repair and transfer.
func ProductiveToolTrait(id int)string{
 if id<=0||id>toolSequence{return "missing"}
 r:=farmToolRecords.get(id)
 if r==nil{return "missing"}
 return "v1|"+r.kind+"|"+strconv.Itoa(r.endurance)+"|"+strconv.Itoa(r.uses)+"|"+strconv.FormatBool(r.equipped)
}
