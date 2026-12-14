package growhaven_v0_1_5_5

import ("strconv";"time";"gno.land/p/nt/avl/v0")

// Manual risk reviewer: existing Growhaven deployer. No OAuth identity attestation.
// The ledger contains a risk-review decision, not provider account identifiers,
// OAuth credentials, hashes of personal data, or proof of a unique human.
const referralReviewEnabled=true
const referralReviewAuthority="g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v"
const referralReviewTTL int64=86400
type referralReviewV013 struct{sequence int;expires int64;decision string}
var referralReviews avl.Tree
func referralReviewFor(id int)*referralReviewV013{
 v:=referralReviews.Get(strconv.Itoa(id));if v==nil{return nil};return v.(*referralReviewV013)
}
func reviewFresh(id int,now int64)bool{
 r:=referralReviewFor(id)
 return r!=nil&&r.decision=="approved"&&now>0&&r.expires>now
}
func recordReferralReview(id,sequence int,decision string,expires,now int64)string{
 rec:=referralRecord(id)
 if rec==nil||rec.parent<=0||rec.qualifiedAt!=0||rec.rewarded{return "referral review unavailable"}
 if sequence<1||sequence>maxBalance||now<=0{return "invalid review sequence"}
 old:=referralReviewFor(id);previous:=0
 if old!=nil{previous=old.sequence}
 if previous>=maxBalance||sequence!=previous+1{return "stale review sequence"}
 if decision=="approved"{
  if expires<=now||expires-now>referralReviewTTL{return "invalid review expiry"}
 }else if decision=="invalid"||decision=="pending"{
  if expires!=0{return "invalid review expiry"}
 }else{return "invalid review decision"}
 referralReviews.Set(strconv.Itoa(id),&referralReviewV013{sequence:sequence,expires:expires,decision:decision})
 return ""
}
func RecordReferralReview(cur realm,id,sequence int,decision string,expires int64){
 if !referralReviewEnabled||referralReviewAuthority==""{panic("referral review pending audit")}
 if !cur.IsCurrent()||!cur.Previous().IsUserCall()||caller(cur)!=address(referralReviewAuthority){panic("unauthorized referral reviewer")}
 must(recordReferralReview(id,sequence,decision,expires,time.Now().Unix()))
}
// Public, minimal decision only. No social identifiers or provider linkage.
func ReferralReview(owner address)string{
 p:=profileFor(owner);if p==nil{return "uncreated"}
 r:=referralReviewFor(p.id);if r==nil{return "v1|pending|0|0"}
 decision:=r.decision
 if decision=="approved"&&!reviewFresh(p.id,time.Now().Unix()){decision="pending"}
 return "v1|"+decision+"|"+strconv.Itoa(r.sequence)+"|"+strconv.FormatInt(r.expires,10)
}
