package growhaven_v0_1_5_5

import ("strconv";"time";"gno.land/p/nt/avl/v0")

// Closed-day normal reward ledger. Reserve recycled funding at day close;
// credit Coin only on redemption through the canonical quest credit helper.
type deferredDailyRecord struct{
 day int64
 root,paid *rankNodeV013
 closed,compacted bool
 allocation dailyAllocation
 remaining int
}
type deferredDailyBook struct{
 days avl.Tree
 latest int64
 reservedRecycled int64
 outstanding int64
}
func deferredRecord(b *deferredDailyBook,day int64)*deferredDailyRecord{
 v:=b.days.Get(strconv.FormatInt(day,10))
 if v==nil{return nil}
 return v.(*deferredDailyRecord)
}
func closeDeferredDay(b *deferredDailyBook,r *deferredDailyRecord,nowDay,allowance int64)string{
 if r==nil||nowDay<=r.day{return "daily period still open"}
 if r.closed{return ""}
 if allowance<b.reservedRecycled||b.reservedRecycled<0||b.outstanding<0{return "daily reserve invariant"}
 budget:=dailyRewardCeiling(r.day)
 available:=allowance-b.reservedRecycled
 if available<int64(budget-questDailyBudget){budget=questDailyBudget+int(available)}
 a:=makeDailyAllocation(r.day,rankSizeV013(r.root),budget)
 recycled:=a.budget-questDailyBudget;if recycled<0{recycled=0}
 if b.outstanding>9223372036854775807-int64(a.budget){return "daily outstanding limit"}
 b.reservedRecycled+=int64(recycled)
 b.outstanding+=int64(a.budget)
 r.allocation=a;r.remaining=a.budget;r.closed=true
 return ""
}
func registerDeferredDay(b *deferredDailyBook,owner address,day int64,allowance int64)string{
 if !owner.IsValid()||day<=0||day<b.latest{return "invalid daily participant"}
 r:=deferredRecord(b,day)
 if r==nil{
  if b.latest>0{
   if err:=closeDeferredDay(b,deferredRecord(b,b.latest),day,allowance);err!=""{return err}
  }
  r=&deferredDailyRecord{day:day}
  b.days.Set(strconv.FormatInt(day,10),r);b.latest=day
 }
 if r.closed{return "daily period closed"}
 if rankPositionV013(r.root,rankKeyV013{owner:owner,points:0})!=0{return "daily participant already registered"}
 if rankSizeV013(r.root)>=maxBalance{return "daily participant limit"}
 r.root=addDailyParticipant(r.root,owner)
 return ""
}
// Read/claim of an already closed day. A zero award is also terminal.
// Caller must atomically credit Coin and issue exactly the returned amount
// on success; no minting occurs within the staged book itself.
func deferredEntitlement(b *deferredDailyBook,owner address,day int64)(int,string){
 r:=deferredRecord(b,day)
 if r==nil||!r.closed{return 0,"daily reward pending"}
 if r.compacted{return 0,"daily reward day settled"}
 key:=rankKeyV013{owner:owner,points:0}
 if rankPositionV013(r.root,key)==0{return 0,"daily participant missing"}
 if rankPositionV013(r.paid,key)!=0{return 0,"daily reward already claimed"}
 return dailyParticipantAward(r.allocation,r.root,owner),""
}
func claimDeferredDay(b *deferredDailyBook,owner address,day,nowDay int64,balanceRoom int)(int,string){
 if day>=nowDay{return 0,"daily period still open"}
 reward,err:=deferredEntitlement(b,owner,day)
 if err!=""{return 0,err}
 r:=deferredRecord(b,day)
 if balanceRoom<reward{return 0,"daily reward balance limit"}
 if reward>r.remaining||int64(reward)>b.outstanding{return 0,"daily reserve invariant"}
 r.paid=addDailyParticipant(r.paid,owner)
 r.remaining-=reward;b.outstanding-=int64(reward)
 // Cumulative recycled reservation is never reused after payout.
 return reward,""
}

// Retain every unclaimed entitlement indefinitely. Only compact an entire
// closed day after every participant (including zero awards) has claimed.
// A small permanent tombstone prevents replay and distinguishes settled days.
// No promise of immediate VM storage fee recovery from dereferencing trees.
const dailyRetentionDays int64=30
func compactDeferredDay(b *deferredDailyBook,day,nowDay int64)string{
 r:=deferredRecord(b,day)
 if r==nil||!r.closed||day<=0||nowDay<=day||nowDay-day<dailyRetentionDays{return "daily reward retention period"}
 if r.compacted{return "daily reward day settled"}
 if r.remaining!=0||rankSizeV013(r.paid)!=r.allocation.participants||rankSizeV013(r.root)!=r.allocation.participants{return "daily reward claims outstanding"}
 r.root=nil;r.paid=nil;r.compacted=true
 return ""
}
func CompactDailyRewardDay(cur realm,day int64){
 _=growSettlementWallet(cur)
 must(compactDeferredDay(&normalDailyBook,day,dailyRewardClock()/86400+1))
}

var normalDailyBook deferredDailyBook
var normalDailyPaid int64
func dailyRewardClock()int64{return time.Now().Unix()}
func normalDailyAllowance()int64{return recycleAvailable(normalDailyRecycleShare,0)}
// All eligible spending goes through spendCoin, before the spending counter
// changes. Conversion increments its excluded counter after spendCoin.
// Registration and claims also checkpoint, so delayed close cannot include
// later-day spending. Empty days have no allocation.
func checkpointDailyRewards(now int64){
 checkpointStakeRewards(now)
 day:=now/86400+1
 if normalDailyBook.latest==0||normalDailyBook.latest>=day{return}
 r:=deferredRecord(&normalDailyBook,normalDailyBook.latest)
 if r.closed{return}
 must(closeDeferredDay(&normalDailyBook,r,day,normalDailyAllowance()))
 dailyRecycled=normalDailyBook.reservedRecycled
}
func registerNormalQuest(f *farm,now int64)string{
 day:=now/86400+1
 if f.dailyQuestDay==day||dailyWorkProgress(f,now)<dailyWorkRequired{return "daily work incomplete or already claimed"}
 owner:=f.v013.rankingOwner
 if !owner.IsValid(){return "daily participant identity missing"}
 checkpointDailyRewards(now)
 if err:=registerDeferredDay(&normalDailyBook,owner,day,normalDailyAllowance());err!=""{return err}
 f.dailyQuestDay=day
 return ""
}
// v1|day|missing/pending/closable/ready/paid/settled|amount. A settled
// day is a global tombstone, not individual proof of payment or membership.
// Amount is final only for ready/paid records. No read mutates state.
func DailyRewardState(owner address,day int64)string{return deferredRewardState(&normalDailyBook,owner,day)}
func deferredRewardState(book *deferredDailyBook,owner address,day int64)string{
 r:=deferredRecord(book,day)
 key:=rankKeyV013{owner:owner,points:0}
 prefix:="v1|"+strconv.FormatInt(day,10)+"|"
 if r!=nil&&r.compacted{return prefix+"settled|0"}
 if r==nil||rankPositionV013(r.root,key)==0{return prefix+"missing|0"}
 if !r.closed{
  if dailyRewardClock()/86400+1>day{return prefix+"closable|0"}
  return prefix+"pending|0"
 }
 amount:=dailyParticipantAward(r.allocation,r.root,owner)
 status:="ready";if rankPositionV013(r.paid,key)!=0{status="paid"}
 return prefix+status+"|"+strconv.Itoa(amount)
}
func ClaimDailyReward(cur realm,day int64){
 owner:=caller(cur);f:=requireFarm(owner);now:=dailyRewardClock()
 checkpointDailyRewards(now)
 reward,err:=claimDeferredDay(&normalDailyBook,owner,day,now/86400+1,maxBalance-f.coins-f.locked)
 must(err)
 if reward>0{
  if normalDailyPaid>9223372036854775807-int64(reward){panic("daily paid limit")}
  creditQuestReward(f,reward)
  normalDailyPaid+=int64(reward)
 }
}
// v1|last registered day|cumulative reserved recycled|outstanding|paid
func DailyRewardAccounting()string{
 return "v1|"+strconv.FormatInt(normalDailyBook.latest,10)+"|"+strconv.FormatInt(normalDailyBook.reservedRecycled,10)+"|"+strconv.FormatInt(normalDailyBook.outstanding,10)+"|"+strconv.FormatInt(normalDailyPaid,10)
}
