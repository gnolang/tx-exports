package growhaven_v0_1_5_5

import ("strconv"; "gno.land/p/nt/avl/v0")

// Registration and read-only activity evidence. Qualification and rewards
// remain disabled until production, trade, identity and anti-abuse policies are audited.
// Character IDs increase monotonically; a parent must already exist.
type referralRegistration struct {
 parent int
 registeredAt int64
 qualifiedAt int64
 rewarded bool
}
var referralRegistrations avl.Tree
var referralChildren avl.Tree
var referralCounts avl.Tree

func referralCode(id int)string{
 if id<=0{return ""}
 return "GH-"+strconv.Itoa(id)
}
func referralCodeID(code string)int{
 if len(code)<4||len(code)>16||code[:3]!="GH-"{return 0}
 id,err:=strconv.Atoi(code[3:]);if err!=nil||id<=0||id>maxBalance||referralCode(id)!=code{return 0}
 return id
}
func referralParent(code string,nextID int)int{
 if code==""{return 0}
 id:=referralCodeID(code)
 if id==0||id>=nextID||characterOwners.get(id)==address(""){panic("invalid referrer")}
 return id
}
func referralRecord(id int)*referralRegistration{
 v:=referralRegistrations.Get(strconv.Itoa(id));if v==nil{return nil}
 return v.(*referralRegistration)
}
func referralCount(id int)int{
 v:=referralCounts.Get(strconv.Itoa(id));if v==nil{return 0};return v.(int)
}
func referralChildKey(parent,index int)string{return strconv.Itoa(parent)+":"+strconv.Itoa(index)}
// Called only by the character creation transaction, never exposed as a
// mutation after creation. One record for every player, even without a parent.
func registerReferral(id,parent int,now int64){
 if id<=0||parent<0||parent>=id||referralRecord(id)!=nil{panic("invalid referral registration")}
 referralRegistrations.Set(strconv.Itoa(id),&referralRegistration{parent:parent,registeredAt:now})
 if parent==0{return}
 n:=referralCount(parent)+1
 referralChildren.Set(referralChildKey(parent,n),id)
 referralCounts.Set(strconv.Itoa(parent),n)
}
func referralStatus(id int)string{
 rec:=referralRecord(id);if rec==nil{return "unregistered"}
 if rec.rewarded{return "Rewarded"}
 if rec.qualifiedAt>0{return "Qualified"}
 if review:=referralReviewFor(id);review!=nil&&review.decision=="invalid"{return "Invalid"}
 if farms.get(characterOwners.get(id))==nil{return "Registered"}
 return "Pending"
}
// v1|playerID|code|referrerID|status|invitedCount
// invitedCount counts registrations, NOT qualified or rewarded referrals.
func ReferralProfile(owner address)string{
 p:=profileFor(owner);if p==nil{return "uncreated"}
 rec:=referralRecord(p.id);if rec==nil{return "unregistered"}
 return "v1|"+strconv.Itoa(p.id)+"|"+referralCode(p.id)+"|"+strconv.Itoa(rec.parent)+"|"+referralStatus(p.id)+"|"+strconv.Itoa(referralCount(p.id))
}
// Stable 1-based ordinal history, capped at 25 entries per read.
// v1|total|nextCursor|playerID,status,registeredAt...
func ReferralHistory(owner address,cursor,limit int)string{
 p:=profileFor(owner);if p==nil{return "uncreated"}
 if cursor<0||limit<1||limit>25{panic("invalid referral page")}
 total:=referralCount(p.id)
 if cursor>total{panic("invalid referral cursor")}
 end:=cursor+limit;if end>total{end=total}
 next:=end;if end==total{next=0}
 out:="v1|"+strconv.Itoa(total)+"|"+strconv.Itoa(next)
 for i:=cursor+1;i<=end;i++{
  id:=referralChildren.Get(referralChildKey(p.id,i)).(int)
  rec:=referralRecord(id)
  out+="|"+strconv.Itoa(id)+","+referralStatus(id)+","+strconv.FormatInt(rec.registeredAt,10)
 }
 return out
}
