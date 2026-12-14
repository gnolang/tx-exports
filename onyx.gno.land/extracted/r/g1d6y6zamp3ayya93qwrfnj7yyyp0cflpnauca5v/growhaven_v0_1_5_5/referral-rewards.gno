package growhaven_v0_1_5_5

import ("strconv";"time";"encoding/base64")

// Compile-time release gates. There is no admin or frontend toggle, and no
// Coin/GROW mint, budget or payout path. Enable only in an audited release.
const referralQualificationEnabled=true
const referralRewardEnabled=true
type referralRewardsV013 struct{
 valid int
 week int64
 weekly int
 points int
 achievements int
 cosmetics [2]int
}
func referralCosmeticKind(kind string)bool{return kind=="referral_banner"||kind=="referral_crest"}
func referralCosmeticIndex(kind string)int{
 switch kind{case "referral_banner":return 0;case "referral_crest":return 1}
 return -1
}
func referralMilestone(kind string)int{
 switch kind{case "referral_banner":return 10;case "referral_crest":return 25}
 return 0
}
// Reviewed nonmonetary transition. The only
// invitee that can request qualification is the direct character wallet.
func qualifyReferralV013(owner address,now int64)string{
 p:=profileFor(owner);f:=farms.get(owner)
 if p==nil||!referralEvidenceReady(f)||now<=0{return "referral evidence incomplete"}
 rec:=referralRecord(p.id)
 if rec==nil||rec.parent<=0||rec.parent>=p.id||rec.qualifiedAt!=0||rec.rewarded{return "referral unavailable"}
 if !reviewFresh(p.id,now){return "fresh referral risk review required"}
 parent:=characterOwners.get(rec.parent);a:=farms.get(parent)
 if parent==owner||!starterComplete(a)||profileFor(parent)==nil{return "referrer unavailable"}
 v:=&a.v013.referralRewards
 if v.valid>=maxBalance||v.points>=maxBalance{return "referral count limit"}
 week:=epoch(now);if v.week!=week{v.week=week;v.weekly=0}
 rec.qualifiedAt=now
 v.valid++;v.weekly++;v.points++
 if v.valid>=5{v.achievements|=1}
 setRankV013(a,7,week,int64(v.weekly));setRankV013(a,8,0,int64(v.valid))
 // One non-spendable point is the per-referral reward. Atomic transition.
 rec.rewarded=true
 return ""
}
func QualifyReferral(cur realm){
 owner:=profileActor(cur)
 if !referralQualificationEnabled{panic("referral qualification pending audit")}
 must(qualifyReferralV013(owner,time.Now().Unix()))
}
// Public read separates registered invites, verified referrals, and points.
func ReferralRewards(owner address)string{
 p:=profileFor(owner);if p==nil{return "uncreated"}
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 v:=f.v013.referralRewards;weekly:=0;if v.week==epoch(time.Now().Unix()){weekly=v.weekly}
 return "v1|"+strconv.Itoa(v.valid)+"|"+strconv.Itoa(weekly)+"|"+strconv.Itoa(v.points)+"|"+strconv.FormatBool(v.achievements&1!=0)+"|"+strconv.Itoa(v.cosmetics[0])+"|"+strconv.Itoa(v.cosmetics[1])+"|"+strconv.FormatBool(RankedWins(owner,"Weekly Referral")>0)+"|"+strconv.FormatBool(referralQualificationEnabled)+"|"+strconv.FormatBool(referralRewardEnabled)
}
func hasReferralCosmetic(owner address,kind string)bool{
 f:=farms.get(owner);i:=referralCosmeticIndex(kind)
 if f==nil||i<0{return false}
 id:=f.v013.referralRewards.cosmetics[i]
 return id>0&&propertyOwner(id)==owner&&propertyKinds.get(id)==kind
}
func mintReferralCosmetic(owner address,kind string)(int,string){
 f:=farms.get(owner);i:=referralCosmeticIndex(kind)
 if !starterComplete(f)||i<0||propertyLedger==nil||propertySequence>=maxBalance{return 0,"cosmetic unavailable"}
 v:=&f.v013.referralRewards
 if v.valid<referralMilestone(kind)||v.cosmetics[i]!=0{return 0,"milestone unavailable"}
 id:=propertySequence+1
 if e:=propertyLedger.Mint(owner,assetID(id));e!=nil{return 0,e.Error()}
 propertySequence=id;propertyKinds.set(id,kind);v.cosmetics[i]=id
 return id,""
}
func ClaimReferralCosmetic(cur realm,kind string)int{
 owner:=profileActor(cur)
 if !referralQualificationEnabled||!referralRewardEnabled{panic("referral rewards pending audit")}
 initProperty(cur);id,e:=mintReferralCosmetic(owner,kind);must(e);return id
}
func referralCosmeticRows(owner address,f *farm)string{
 out:=""
 for i,id:=range f.v013.referralRewards.cosmetics{
  if id==0{continue}
  kind:="referral_banner";if i==1{kind="referral_crest"}
  if !hasReferralCosmetic(owner,kind){panic("referral cosmetic index inconsistent")}
  out+="|"+strconv.Itoa(id)+","+kind+",0"
 }
 return out
}
func referralCosmeticState(owner address,id int,kind string)string{
 if !hasReferralCosmetic(owner,kind)||farms.get(owner).v013.referralRewards.cosmetics[referralCosmeticIndex(kind)]!=id{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|"+kind+"|"+string(owner)+"|0|true"
}
func referralCosmeticMetadata(tid,kind string)string{
 title,color:="Referral Banner","#73915b"
 if kind=="referral_crest"{title="Exclusive Referral Crest";color="#b98b48"}
 svg:=`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 320 320"><rect width="320" height="320" rx="24" fill="#e9dfc4"/><path d="M96 55H224V218L160 260L96 218Z" fill="`+color+`" stroke="#6b4a2b" stroke-width="8"/><path d="M160 86L173 124L213 124L181 148L193 187L160 163L127 187L139 148L107 124L147 124Z" fill="#f5d684"/><text x="160" y="291" font-family="sans-serif" text-anchor="middle" font-size="17" fill="#61492e">GROWHAVEN</text></svg>`
 return `{"name":"Growhaven `+title+` #`+tid+`","description":"Non-transferable referral achievement cosmetic. No gameplay bonus.","image":"data:image/svg+xml;base64,`+base64.StdEncoding.EncodeToString([]byte(svg))+`","properties":{"schema":"growhaven.property.v1","collection":"GH_PROPERTY","token_id":"`+tid+`"},"attributes":[{"trait_type":"Kind","value":"`+kind+`"},{"trait_type":"Capacity units","value":0}]}`
}
