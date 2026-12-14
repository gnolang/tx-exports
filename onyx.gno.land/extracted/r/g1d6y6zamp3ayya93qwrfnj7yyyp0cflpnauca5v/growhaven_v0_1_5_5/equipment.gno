package growhaven_v0_1_5_5

import "strconv"

// The GH_TOOL ledger remains the sole ownership authority. Each typed NFT
// has its own equip bit, not a second token or account inventory. Multiple
// compatible kinds may be equipped; only one owned NFT per kind is allowed.
func setProfessionalEquipment(owner address,id int,equipped bool)string{
 f:=farms.get(owner);r:=farmToolRecords.get(id)
 if f==nil||r==nil||toolOwner(id)!=owner{return "equipment ownership required"}
 i:=farmToolIndex(r.kind)
 if i<0||f.farmToolIDs[i]!=id{return "equipment index inconsistent"}
 if r.equipped==equipped{return "equipment already in requested state"}
 if equipped&&(f.profession!=typedToolRole(i)||!hasStarterProperty(f)||r.uses<=0||r.price!=0){return "equipment unavailable"}
 r.equipped=equipped
 return ""
}
func EquipProfessionalTool(cur realm,tid string){must(setProfessionalEquipment(caller(cur),parseTokenID(tid),true))}
func UnequipProfessionalTool(cur realm,tid string){must(setProfessionalEquipment(caller(cur),parseTokenID(tid),false))}

// Versioned separate read preserves the V0.1.2 v2 equipment response.
// v1|tokenID,equipped... in canonical kind order, at most 18 records.
func ProfessionalEquipmentState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1"
 for i,id:=range f.farmToolIDs{
  if id==0{continue}
  r:=farmToolRecords.get(id)
  if r==nil||r.kind!=farmToolKinds[i]||toolOwner(id)!=owner{panic("equipment index inconsistent")}
  out+="|"+strconv.Itoa(id)+","+strconv.FormatBool(r.equipped)
 }
 return out
}
