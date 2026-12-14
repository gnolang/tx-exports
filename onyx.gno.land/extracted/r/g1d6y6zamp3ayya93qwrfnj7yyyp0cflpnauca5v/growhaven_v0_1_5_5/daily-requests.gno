package growhaven_v0_1_5_5

import ("strconv";"time")

// The daily request shares the normal daily quest claim and NPC sale quotas.
// Evidence is bounded to one UTC day. No raw receipt list or new Coin issuer.
type dailyNPCState struct{
 day int64
 produced bool
 traded bool
}
func dailyNPCProgress(f *farm,now int64)*dailyNPCState{
 s:=&f.v013.dailyNPC
 day:=now/86400+1
 if s.day!=day{*s=dailyNPCState{day:day}}
 return s
}
func recordDailyNPCProduction(f *farm,now int64){
 dailyNPCProgress(f,now).produced=true
}
// Called only after the existing settled, cross-profession Coin trade checks.
func recordDailyNPCTrade(b,s *farm){
 now:=time.Now().Unix()
 dailyNPCProgress(b,now).traded=true
 dailyNPCProgress(s,now).traded=true
}
// A completed paid repair is a real cross-profession service, consuming a
// part and restoring durability. Self repair and same-role service do not
// qualify. No new task payout or bypass of production evidence.
func recordDailyRepairTrade(b,s *farm){
 if !starterComplete(b)||!starterComplete(s)||b.profession==s.profession||s.profession!="Craftsman"{return}
 recordDailyNPCTrade(b,s)
}
func dailyNPCItem(role string,day int64,offset int)string{
 var goods []string
 switch role{
 case "Farmer":goods=[]string{"wheat","corn","vegetables"}
 case "Rancher":goods=[]string{"eggs","milk"}
 case "Chef":goods=[]string{"bread","breakfast","soup"}
 case "Craftsman":goods=[]string{"parts","fence","furniture"}
 default:return ""
 }
 return goods[(int(day%int64(len(goods)))+offset%len(goods))%len(goods)]
}
func dailyNPCRequestReady(f *farm,now int64)bool{
 s:=f.v013.dailyNPC
 return s.day==now/86400+1&&s.produced&&s.traded&&dailyWorkProgress(f,now)>=dailyWorkRequired&&f.dailyQuestDay!=now/86400+1
}
func dailyNPCRequestError(f *farm,item string,offset int,now int64)string{
 if !dailyNPCRequestReady(f,now){return "daily request evidence incomplete or claimed"}
 if item==""||item!=dailyNPCItem(f.profession,now/86400+1,offset){return "daily request item changed"}
 price:=npcPrice(item,false);n:=stock(f,item)
 _,sold:=quotas(f,now)
 if price<=0||n==nil||*n<1||sold>=npcSaleLimit(f)||price>npcCoinRemaining(f,now){return "daily request stock or NPC quota unavailable"}
 if f.coins+f.locked>maxBalance-price{return "daily request balance limit"}
 return ""
}
func completeDailyNPCRequest(f *farm,item string,offset int,now int64)string{
 if err:=dailyNPCRequestError(f,item,offset,now);err!=""{return err}
 // Register normal reward entitlement; canonical NPC sale pays immediately.
 // Any later panic rolls back both changes in the signed call.
 if err:=completeQuest(f,"daily",now);err!=""{return err}
 must(sellProduce(f,item,1,now))
 return ""
}
// v1|UTC day id|requested item|quantity|sale Coin|quest Coin|production|trade|ready|claimed
func DailyNPCRequest(owner address)string{
 f:=farms.get(owner)
 if !starterComplete(f){return "unclaimed"}
 p:=profileFor(owner);if p==nil{return "unclaimed"}
 now:=time.Now().Unix();day:=now/86400+1
 item:=dailyNPCItem(f.profession,day,p.id)
 s:=f.v013.dailyNPC
 return "v1|"+strconv.FormatInt(day,10)+"|"+item+"|1|"+strconv.Itoa(npcPrice(item,false))+"|3|"+strconv.FormatBool(s.day==day&&s.produced)+"|"+strconv.FormatBool(s.day==day&&s.traded)+"|"+strconv.FormatBool(dailyNPCRequestError(f,item,p.id,now)=="")+"|"+strconv.FormatBool(f.dailyQuestDay==day)
}
func questPaidForNPC(day int64)int{if questDay!=day{return 0};return questPaid}
func CompleteDailyNPCRequest(cur realm,expectedDay int64,item string){
 owner:=caller(cur);f:=requireFarm(owner);p:=profileFor(owner)
 if !starterComplete(f)||p==nil{panic("claim profession starter first")}
 now:=time.Now().Unix()
 if expectedDay!=now/86400+1{panic("daily request expired")}
 must(completeDailyNPCRequest(f,item,p.id,now))
 applyStakeDailyBonus(owner,f,now)
}
