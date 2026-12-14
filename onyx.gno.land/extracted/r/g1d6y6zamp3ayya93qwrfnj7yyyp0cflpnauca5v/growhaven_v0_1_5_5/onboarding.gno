package growhaven_v0_1_5_5

import ("strconv";"time")

// One direct wallet call: base farm (if needed), permanent profession,
// existing free starter. Failure rolls back all grants and mints.
func StartProfession(cur realm,role string){
 owner:=profileActor(cur)
 requireCharacter(owner)
 if !validRole(role){panic("invalid profession")}
 f:=farms.get(owner)
 if f==nil{claimFarm(owner);f=requireFarm(owner)}
 must(selectProfession(f,role,time.Now().Unix()))
 claimProfessionStarter(cur,owner)
}
func ProfessionStartState(owner address)string{
 if profileFor(owner)==nil{return "uncreated"}
 f:=farms.get(owner)
 if f==nil{return "v1|AVAILABLE||false"}
 state:="AVAILABLE"
 if f.profession!=""{state="SELECTED";if starterComplete(f){state="CLAIMED"}}
 return "v1|"+state+"|"+f.profession+"|"+strconv.FormatBool(starterComplete(f))
}
