package grow_v0_1_5_5

import (
 "time"
 "strconv"
 "gno.land/p/nt/avl/v0"
)

// Financing policy only. No payment collection or proof of receipt on-chain.
var investorRoundCaps = [5]int64{1000000*unit,2000000*unit,3000000*unit,2500000*unit,1500000*unit}
var investorRoundNames = [5]string{"Pre-Seed","Seed","Strategic Round A","Strategic Round B","Future Round"}

type investorRound struct {
 opens, closes int64
 assigned, paid int64
 closed bool
}
type investorGrant struct {
 amount, start, released int64
 paymentDigest string
}
var investorRounds [5]investorRound
var investorGrants [5]avl.Tree
var investorPaymentRefs avl.Tree
var investorTotalAssigned int64
var investorTotalPaid int64
var investorRegistrarPending address
var investorRegistrar address

func proposeInvestorRegistrar(who address)string{
 requireReady()
 if investorRegistrar!=address("")||!who.IsValid()||who==vault||who==controller{return "invalid registrar"}
 investorRegistrarPending=who
 return ""
}
func ProposeInvestorRegistrar(cur realm,who address){
 requireController(cur)
 if msg:=proposeInvestorRegistrar(who);msg!=""{panic(msg)}
}
func acceptInvestorRegistrar(who address)string{
 requireReady()
 if investorRegistrar!=address("")||investorRegistrarPending==address("")||who!=investorRegistrarPending{return "registrar acceptance denied"}
 investorRegistrar=who
 investorRegistrarPending=address("")
 return ""
}
func AcceptInvestorRegistrar(cur realm){
 if msg:=acceptInvestorRegistrar(caller(cur));msg!=""{panic(msg)}
}
func InvestorRegistrarState()string{return "v1|"+string(investorRegistrarPending)+"|"+string(investorRegistrar)}

func validInvestorRound(id int)bool{return id>0&&id<=len(investorRounds)}
func openInvestorRound(id int,opens,closes,now int64)string{
 requireReady()
 if !validInvestorRound(id)||investorRegistrar==address("")||now<=0||opens<now||closes<=opens{return "invalid round"}
 r:=&investorRounds[id-1]
 if r.opens!=0{return "round already configured"}
 r.opens=opens
 r.closes=closes
 return ""
}
func OpenInvestorRound(cur realm,id int,opens,closes int64){
 requireController(cur)
 if msg:=openInvestorRound(id,opens,closes,time.Now().Unix());msg!=""{panic(msg)}
}
func getInvestorGrant(id int,owner address)(investorGrant,bool){
 if !validInvestorRound(id){return investorGrant{},false}
 v:=investorGrants[id-1].Get(string(owner))
 if v==nil{return investorGrant{},false}
 return v.(investorGrant),true
}
func registerInvestorGrant(id int,owner address,amount,start,now int64,digest string)string{
 requireReady()
 if !validInvestorRound(id)||!owner.IsValid()||owner==vault||owner==investorRegistrar||amount<=0||now<=0||start<now||!validTokenomicsDigest(digest){return "invalid investor grant"}
 r:=&investorRounds[id-1]
 if r.opens==0||r.closed||now<r.opens||now>=r.closes{return "round unavailable"}
 if _,ok:=getInvestorGrant(id,owner);ok{return "wallet already assigned in round"}
 if investorPaymentRefs.Get(digest)!=nil{return "payment reference already registered"}
 i:=allocationIndex("private_investor")
 if amount>investorRoundCaps[id-1]-r.assigned||amount>allocations[i].amount-saleAssigned[i]-investorTotalAssigned{return "investor allocation exhausted"}
 investorGrants[id-1].Set(string(owner),investorGrant{amount:amount,start:start,paymentDigest:digest})
 investorPaymentRefs.Set(digest,true)
 r.assigned+=amount
 investorTotalAssigned+=amount
 return ""
}
func RegisterInvestorGrant(cur realm,id int,owner address,amount,start int64,digest string){
 if investorRegistrar==address("")||caller(cur)!=investorRegistrar{panic("unauthorized investor registrar")}
 if msg:=registerInvestorGrant(id,owner,amount,start,time.Now().Unix(),digest);msg!=""{panic(msg)}
}
func investorAvailable(g investorGrant,now int64)int64{
 a:=allocation{amount:g.amount,cliff:12*month,duration:36*month,enabled:true}
 return vested(a,g.start,now)-g.released
}
func claimInvestorGrant(id int,owner address,now int64)(int64,string){
 requireReady()
 if !validInvestorRound(id)||!owner.IsValid()||owner==vault{return 0,"invalid claim"}
 g,ok:=getInvestorGrant(id,owner)
 if !ok{return 0,"unknown grant"}
 n:=investorAvailable(g,now)
 if n<=0{return 0,"nothing releasable"}
 r:=&investorRounds[id-1]
 i:=allocationIndex("private_investor")
 pool:=&allocations[i]
 if n>r.assigned-r.paid||n>investorTotalAssigned-investorTotalPaid||n>pool.amount-pool.released{return 0,"investor accounting mismatch"}
 if err:=ledger.Transfer(vault,owner,n);err!=nil{return 0,err.Error()}
 g.released+=n
 investorGrants[id-1].Set(string(owner),g)
 r.paid+=n
 investorTotalPaid+=n
 pool.released+=n
 return n,""
}
func ClaimInvestorGrant(cur realm,id int)int64{
 n,msg:=claimInvestorGrant(id,caller(cur),time.Now().Unix())
 if msg!=""{panic(msg)}
 return n
}
func closeInvestorRound(id int,now int64)string{
 if !validInvestorRound(id){return "invalid round"}
 r:=&investorRounds[id-1]
 if r.opens==0||r.closed||now<r.closes{return "round not closable"}
 r.closed=true
 return ""
}
func CloseInvestorRound(cur realm,id int){
 caller(cur)
 if msg:=closeInvestorRound(id,time.Now().Unix());msg!=""{panic(msg)}
}
func InvestorRoundState(id int)string{
 if !validInvestorRound(id){return "missing"}
 r:=investorRounds[id-1]
 return "v1|"+investorRoundNames[id-1]+"|"+strconv.FormatInt(investorRoundCaps[id-1],10)+"|"+strconv.FormatInt(r.opens,10)+"|"+strconv.FormatInt(r.closes,10)+"|"+strconv.FormatInt(r.assigned,10)+"|"+strconv.FormatInt(r.paid,10)+"|"+strconv.FormatBool(r.closed)
}
func InvestorGrantState(id int,owner address)string{
 g,ok:=getInvestorGrant(id,owner)
 if !ok{return "missing"}
 return "v1|"+strconv.FormatInt(g.amount,10)+"|"+strconv.FormatInt(g.start,10)+"|"+strconv.FormatInt(12*month,10)+"|"+strconv.FormatInt(36*month,10)+"|"+strconv.FormatInt(g.released,10)+"|"+strconv.FormatInt(investorAvailable(g,time.Now().Unix()),10)
}
