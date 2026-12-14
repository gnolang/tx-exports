package growhaven_v0_1_5_5

import ("strconv";"time";"gno.land/p/nt/avl/v0")

// Public game profile only. Never store emails, OAuth IDs, secrets or real names.
const usernameCooldown int64 = 30*86400
type characterProfile struct{
 id int
 username,normalized,gender string
 appearance int
 createdAt,renamedAt int64
}
var characterProfiles avl.Tree
var characterNames avl.Tree
var characterOwners farmOrdinalTable
var characterCount int

func profileFor(owner address)*characterProfile{
 v:=characterProfiles.Get(string(owner));if v==nil{return nil};return v.(*characterProfile)
}
func normalizedUsername(raw string)string{
 if len(raw)<3||len(raw)>20{return ""}
 out:=""
 for i:=0;i<len(raw);i++{
  b:=raw[i]
  if b>='A'&&b<='Z'{b+=32}
  if !(b>='a'&&b<='z'||b>='0'&&b<='9'||b=='_'){return ""}
  out+=string(rune(b))
 }
 // Reserve official identity labels without a privileged registration path.
 switch out{case "admin","administrator","growhaven","moderator","support","system","official":return ""}
 return out
}
func nameOwner(key string)address{
 v:=characterNames.Get(key);if v==nil{return address("")};return v.(address)
}
func profileActor(cur realm)address{
 if !cur.IsCurrent()||!cur.Previous().IsUserCall(){panic("direct character wallet required")}
 owner:=caller(cur);if !owner.IsValid(){panic("invalid character owner")}
 return owner
}
func CreateCharacter(cur realm,username,gender string,appearance int){
 createCharacterWithReferral(cur,profileActor(cur),username,gender,appearance,"")
}
func CreateCharacterWithReferral(cur realm,username,gender string,appearance int,code string){
 createCharacterWithReferral(cur,profileActor(cur),username,gender,appearance,code)
}
func createCharacterWithReferral(cur realm,owner address,username,gender string,appearance int,code string){
 if profileFor(owner)!=nil{panic("character already created")}
 key:=normalizedUsername(username)
 if key==""{panic("invalid username")}
 if nameOwner(key)!=address(""){panic("username unavailable")}
 // The existing avatar renderer exposes exactly male/female model presets.
 // Appearance 1 is the current model revision; other IDs are unsupported.
 if (gender!="male"&&gender!="female")||appearance!=1{panic("invalid character appearance")}
 if characterCount>=maxBalance{panic("character limit")}
 parent:=referralParent(code,characterCount+1)
 characterCount++
 now:=time.Now().Unix()
 p:=&characterProfile{id:characterCount,username:username,normalized:key,gender:gender,appearance:appearance,createdAt:now,renamedAt:now}
 characterProfiles.Set(string(owner),p);characterNames.Set(key,owner);characterOwners.set(p.id,owner);registerReferral(p.id,parent,now);mintCharacterNFT(cur,owner,p.id)
}
func RenameCharacter(cur realm,username string){
 owner:=profileActor(cur);p:=profileFor(owner)
 if p==nil{panic("create character first")}
 key:=normalizedUsername(username)
 if key==""{panic("invalid username")}
 if key==p.normalized||nameOwner(key)!=address(""){panic("username unavailable")}
 now:=time.Now().Unix()
 if now-p.renamedAt<usernameCooldown{panic("username cooldown")}
 if nameOwner(p.normalized)!=owner{panic("character name index inconsistent")}
 characterNames.Remove(p.normalized)
 characterNames.Set(key,owner);p.username=username;p.normalized=key;p.renamedAt=now
}
func requireCharacter(owner address){
 if profileFor(owner)==nil{panic("create character first")}
}
func CharacterCount()int{return characterCount}
func CharacterOwner(id int)address{return characterOwners.get(id)}
func UsernameOwner(username string)address{
 key:=normalizedUsername(username);if key==""{return address("")};return nameOwner(key)
}
func UsernameAvailable(username string)bool{
 key:=normalizedUsername(username);return key!=""&&nameOwner(key)==address("")
}
// v1|playerID|owner|username|gender|appearance|createdAt|renameAvailableAt
func CharacterProfile(owner address)string{
 p:=profileFor(owner);if p==nil{return "uncreated"}
 return "v1|"+strconv.Itoa(p.id)+"|"+string(owner)+"|"+p.username+"|"+p.gender+"|"+strconv.Itoa(p.appearance)+"|"+strconv.FormatInt(p.createdAt,10)+"|"+strconv.FormatInt(p.renamedAt+usernameCooldown,10)
}
func CharacterTerms()string{return "v1|3|20|male,female|1|2592000"}
