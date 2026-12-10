package growhaven_v0_1_3

import ("strconv";"time")

// Evidence, not rewards or final ranking weights. A bounded primary-production
// counter is updated at the terminal action, once per successfully completed job.
// Only work performed after claiming the matching profession title is counted.
type productionActivityV013 struct{
 completed int
 week int64
 weekly int
 tradePeers [2]int
 tradePeerCount int
}
func starterComplete(f *farm)bool{
 if f==nil||!f.tutorialHarvested||!f.tutorialSold||!validRole(f.profession)||!hasStarterProperty(f){return false}
 owner:=propertyOwner(f.workshop.starterLand)
 v:=starterClaims.Get(string(owner));return v!=nil&&v.(string)==f.profession
}
func recordPrimaryProduction(f *farm,role string,now int64){
 if f==nil||f.profession!=role||!starterComplete(f){return}
 a:=&f.v013.activityV013
 if a.completed<maxBalance{a.completed++}
 week:=epoch(now)
 if a.week!=week{a.week=week;a.weekly=0}
 if a.weekly<maxBalance{a.weekly++}
 if role=="Chef"||role=="Craftsman"{kind:=3;if role=="Craftsman"{kind=4};points:=a.weekly;if points>scoreLimit{points=scoreLimit};setRankV013(f,kind,week,int64(points))}
}
// Prevent direct referral relationships and siblings from supplying candidate
// trade evidence. This does not establish unique humans or rule out collusion.
func independentReferralPeers(a,b int)bool{
 if a<=0||b<=0||a==b{return false}
 x,y:=referralRecord(a),referralRecord(b)
 if x==nil||y==nil{return false}
 if x.parent==b||y.parent==a{return false}
 return x.parent==0||x.parent!=y.parent
}
func recordDistinctReferralPeer(a *productionActivityV013,id int){
 if id<=0||a.tradePeerCount>=len(a.tradePeers){return}
 for i:=0;i<a.tradePeerCount;i++{if a.tradePeers[i]==id{return}}
 a.tradePeers[a.tradePeerCount]=id;a.tradePeerCount++
}
// Called only from a completed escrowed Coin order, seller-side. No direct
// transfers, NPC purchases, barter, or GROW volume counts here. A matching
// commodity role is necessary, but fungible stock provenance is not proven.
func recordReferralOrder(buyer,seller address,b,s *farm,item string,quantity,reward int){
 if buyer==seller||quantity<1||reward<1||!starterComplete(b)||!starterComplete(s)||s.v013.activityV013.completed<1||commodityRole(item)!=roleIndex(s.profession){return}
 sp,bp:=profileFor(seller),profileFor(buyer)
 if sp==nil||bp==nil{return}
 rec:=referralRecord(sp.id)
 if rec==nil||rec.parent==0||!independentReferralPeers(sp.id,bp.id){return}
 recordDistinctReferralPeer(&s.v013.activityV013,bp.id)
}
// Read-only progress. The two distinct peers are a provisional evidence
// threshold, not authorization to qualify or issue points.
func referralEvidenceReady(f *farm)bool{
 return starterComplete(f)&&f.v013.activityV013.completed>0&&f.v013.activityV013.tradePeerCount==2
}
func ReferralActivity(owner address)string{
 p:=profileFor(owner);if p==nil{return "uncreated"}
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 a:=f.v013.activityV013
 return "v1|"+strconv.FormatBool(f.tutorialHarvested&&f.tutorialSold)+"|"+f.profession+"|"+strconv.FormatBool(starterComplete(f))+"|"+strconv.Itoa(a.completed)+"|"+strconv.Itoa(a.tradePeerCount)+"|"+strconv.FormatBool(referralEvidenceReady(f))
}
// Raw completed primary jobs for Chef/Craftsman and other roles. Separate
// versioned read leaves legacy Scores ABI unchanged. Not leaderboard ranks.
func PrimaryProductionActivity(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 a:=f.v013.activityV013;week:=epoch(time.Now().Unix());n:=0;if a.week==week{n=a.weekly}
 return "v1|"+f.profession+"|"+strconv.FormatInt(week,10)+"|"+strconv.Itoa(n)+"|"+strconv.Itoa(a.completed)
}
