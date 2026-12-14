package growhaven_v0_1_5_5

import (
 "strconv"
 "time"
)

// Manure accrues only on successful settlement of paid-feed production.
// Bounded buffers transfer to the canonical inventory through collection.
const manureCapacity = 24
const compostBatchLimit = 6
const compostSeconds int64 = 60
func canAccrueManure(f *farm,hen,cow int)bool{
 if f.profession!="Rancher"{return true}
 return hen>=0&&cow>=0&&f.pendingHenManure<=manureCapacity-hen&&f.pendingCowManure<=manureCapacity-cow
}
func accrueManure(f *farm,hen,cow int){
 if f.profession!="Rancher"{return}
 if !canAccrueManure(f,hen,cow){panic("manure buffer full")}
 f.pendingHenManure+=hen;f.pendingCowManure+=cow
}
func collectManure(f *farm,kind string,amount int)string{
 if f.profession!="Rancher"{return "primary Rancher required"}
 if amount<1||amount>compostBatchLimit||!canStore(f,amount){return "manure collection unavailable"}
 var pending,stored *int
 switch kind {
 case "henManure":pending=&f.pendingHenManure;stored=&f.henManure
 case "cowManure":pending=&f.pendingCowManure;stored=&f.cowManure
 default:return "invalid manure kind"
 }
 if *pending<amount||*stored>maxBalance-amount{return "insufficient manure"}
 *pending-=amount;*stored+=amount;work(f)
 return ""
}
func CollectManure(cur realm,kind string,amount int){must(collectManure(requireFarm(caller(cur)),kind,amount))}

// Only the primary Rancher profession produces organic fertilizer.
func startCompost(f *farm,hen,cow int,now int64)string{
 if f.profession!="Rancher"{return "primary Rancher required"}
 if hen<0||cow<0||hen>compostBatchLimit||cow>compostBatchLimit||hen+cow<1||hen+cow>compostBatchLimit||f.compostReady!=0{return "compost unavailable"}
 if f.henManure<hen||f.cowManure<cow{return "insufficient manure"}
 f.henManure-=hen;f.cowManure-=cow
 f.compostAmount=hen+cow;f.compostReady=now+compostSeconds
 work(f)
 return ""
}
func collectCompost(f *farm,now int64)string{
 if f.profession!="Rancher"{return "primary Rancher required"}
 n:=f.compostAmount
 if n<1||n>compostBatchLimit||f.compostReady==0||now<f.compostReady||!canStore(f,n)||f.fertilizer>maxBalance-n{return "compost not ready or warehouse full"}
 f.compostAmount=0;f.compostReady=0;f.fertilizer+=n
 recordDailyWork(f,now);work(f)
 return ""
}
func StartCompost(cur realm,hen,cow int){must(startCompost(requireFarm(caller(cur)),hen,cow,time.Now().Unix()))}
func CollectCompost(cur realm){must(collectCompost(requireFarm(caller(cur)),time.Now().Unix()))}
func CompostState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+strconv.Itoa(f.pendingHenManure)+"|"+strconv.Itoa(f.pendingCowManure)+"|"+strconv.Itoa(f.henManure)+"|"+strconv.Itoa(f.cowManure)+"|"+strconv.FormatInt(f.compostReady,10)+"|"+strconv.Itoa(f.compostAmount)+"|"+strconv.Itoa(f.fertilizer)
}
