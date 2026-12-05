package grow

import (
 "time"
 "strconv"
 "chain"
 "chain/banker"
 "chain/runtime"
 "chain/runtime/unsafe"
 "gno.land/p/nt/grc20/v0"
 "gno.land/p/nt/avl/v0"
 "gno.land/r/nt/grc20reg/v0"
)

// Separate token realm. Game Coin is never a minting authority.
// All amounts are integer base units (six decimal places).
const growName = "Growhaven"
const growSymbol = "GROW"
const growDecimals = 6
const unit int64 = 1000000
const maximumSupply int64 = 100000000 * unit
const month int64 = 30 * 86400
const controller = address("g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v")

type allocation struct {
 name string
 amount int64
 initialPercent int64
 cliff int64
 duration int64
 enabled bool
 beneficiary address
 released int64
}
var allocations = [8]allocation{
 {name:"player_rewards",amount:40000000*unit,duration:60*month,enabled:true},
 {name:"public_presale",amount:15000000*unit,initialPercent:10,cliff:3*month,duration:12*month,enabled:true},
 {name:"developer",amount:10000000*unit,cliff:12*month,duration:36*month,enabled:true},
 {name:"liquidity",amount:10000000*unit},
 {name:"marketing",amount:10000000*unit,initialPercent:5,duration:36*month,enabled:true},
 {name:"private_investor",amount:5000000*unit,initialPercent:5,cliff:6*month,duration:24*month,enabled:true},
 {name:"treasury",amount:5000000*unit},
 {name:"partnership",amount:5000000*unit,cliff:6*month,duration:24*month,enabled:true},
}
var token *grc20.Token
var ledger *grc20.PrivateLedger
var vault address
var launchAt int64
// Sale rights are irrevocable per-address grants, not a transferable balance.
// A fixed-size pool index and one lookup per claim avoid a buyer-wide scan.
type saleGrant struct { amount int64; released int64 }
var saleGrants [8]avl.Tree
func getSaleGrant(name string,buyer address)(saleGrant,bool){
 i:=allocationIndex(name)
 if i<0||!isSalePool(name){return saleGrant{},false}
 v:=saleGrants[i].Get(string(buyer))
 if v==nil{return saleGrant{},false}
 return v.(saleGrant),true
}
var saleAssigned [8]int64

func caller(cur realm)address{
 if !cur.IsCurrent(){panic("invalid realm")}
 return cur.Previous().Address()
}
func requireController(cur realm){
 if caller(cur)!=controller{panic("unauthorized controller")}
}
func check(err error){if err!=nil{panic(err.Error())}}
func initialize(cur realm){
 if !cur.IsCurrent()||token!=nil{panic("already initialized or invalid realm")}
 vault=cur.Address()
 if !vault.IsValid(){panic("invalid vault")}
 sum:=int64(0)
 for _,a:=range allocations{sum+=a.amount}
 if sum!=maximumSupply{panic("allocation mismatch")}
 token,ledger=grc20.NewToken(growName,growSymbol,growDecimals,0,cur)
 check(ledger.Mint(vault,maximumSupply))
}
// Exactly one initialization. No public mint, burn, vault withdrawal or ledger pointer.
func Initialize(cur realm){requireController(cur);initialize(cur)}
func GetName()string{return growName}
func GetSymbol()string{return growSymbol}
func GetDecimals()int{return growDecimals}
func MaxSupply()int64{return maximumSupply}
func TotalSupply()int64{if token==nil{return 0};return token.TotalSupply()}
func ID()string{if token==nil{return ""};return token.ID()}
// Registration is explicit and one-time; never expose the private ledger.
// The registry returns realm-path.SYMBOL, not the sequenced Token.ID().
var registryKey string
func RegisterGROW(cur realm){
 requireController(cur)
 registerGROW(cur)
}
func registerGROW(cur realm){
 requireReady()
 if registryKey!=""{panic("GROW already registered")}
 key:=grc20reg.Register(cross(cur),token,"growhaven")
 if key!=cur.PkgPath()+"."+growSymbol{panic("registry key mismatch")}
 registryKey=key
}
func RegistryKey()string{return registryKey}

func BalanceOf(owner address)int64{if token==nil{return 0};return token.BalanceOf(owner)}
func Allowance(owner,spender address)int64{if token==nil{return 0};return token.Allowance(owner,spender)}
func Vault()address{return vault}
func LaunchAt()int64{return launchAt}
func requireReady(){if token==nil{panic("not initialized")}}
func Transfer(cur realm,to address,amount int64){
 from:=caller(cur);requireReady()
 if from==vault||to==vault||amount<=0{panic("invalid transfer")}
 check(ledger.Transfer(from,to,amount))
}
func Approve(cur realm,spender address,amount int64){
 owner:=caller(cur);requireReady()
 if owner==vault||spender==vault||amount<0{panic("invalid approval")}
 check(ledger.Approve(owner,spender,amount))
}
func TransferFrom(cur realm,owner,to address,amount int64){
 spender:=caller(cur);requireReady()
 if owner==vault||to==vault||spender==vault||amount<=0{panic("invalid transfer")}
 check(ledger.TransferFrom(owner,spender,to,amount))
}
func allocationIndex(name string)int{
 for i:=0;i<len(allocations);i++{if allocations[i].name==name{return i}}
 return -1
}
func configure(name string,beneficiary address){
 requireReady()
 i:=allocationIndex(name)
 if i<0||isIndividualPool(name)||!allocations[i].enabled||allocations[i].beneficiary!=address("")||!beneficiary.IsValid()||beneficiary==vault{panic("invalid allocation configuration")}
 allocations[i].beneficiary=beneficiary
}
// One-time pool recipient. A pool's distributor/multisig is a separate audit.
func ConfigureAllocation(cur realm,name string,beneficiary address){requireController(cur);configure(name,beneficiary)}
func schedule(at,now int64){
 requireReady()
 if launchAt!=0||at<=now||at>now+365*86400{panic("invalid launch time")}
 launchAt=at
}
func SetLaunch(cur realm,at int64){requireController(cur);schedule(at,time.Now().Unix())}
func vested(a allocation,at,now int64)int64{
 if !a.enabled||at<=0||now<at{return 0}
 initial:=a.amount*a.initialPercent/100
 elapsed:=now-at
 if elapsed<a.cliff{return initial}
 elapsed-=a.cliff
 if elapsed>=a.duration{return a.amount}
 remaining:=a.amount-initial
 // Quotient/remainder avoids multiplying a large base-unit balance by time.
 return initial+(remaining/a.duration)*elapsed+(remaining%a.duration)*elapsed/a.duration
}
func releasable(i int,now int64)int64{
 a:=allocations[i]
 if isIndividualPool(a.name)||a.beneficiary==address(""){return 0}
 return vested(a,launchAt,now)-a.released
}
func release(name string,now int64)int64{
 requireReady()
 i:=allocationIndex(name);if i<0{panic("unknown allocation")}
 n:=releasable(i,now);if n<=0{panic("nothing releasable")}
 check(ledger.Transfer(vault,allocations[i].beneficiary,n))
 allocations[i].released+=n
 return n
}
// Permissionless execution can only pay the immutable configured recipient.
func Release(cur realm,name string)int64{caller(cur);return release(name,time.Now().Unix())}
func Allocation(name string)string{
 i:=allocationIndex(name);if i<0{return "missing"}
 a:=allocations[i]
 return "v1|"+a.name+"|"+strconv.FormatInt(a.amount,10)+"|"+strconv.FormatInt(a.initialPercent,10)+"|"+strconv.FormatInt(a.cliff,10)+"|"+strconv.FormatInt(a.duration,10)+"|"+strconv.FormatBool(a.enabled)+"|"+string(a.beneficiary)+"|"+strconv.FormatInt(a.released,10)+"|"+strconv.FormatInt(releasable(i,time.Now().Unix()),10)
}


// A sale allocation can only leave the vault through individual vesting.
// Registration represents an externally verified allocation, not a payment.
func isSalePool(name string)bool{return name=="public_presale"||name=="private_investor"}
func isIndividualPool(name string)bool{return isSalePool(name)||name=="player_rewards"}
func registerSale(name string,buyer address,amount,now int64)string{
 requireReady()
 i:=allocationIndex(name)
 if i<0||!isSalePool(name)||!buyer.IsValid()||buyer==vault||amount<=0{return "invalid sale grant"}
 if launchAt!=0&&now>=launchAt{return "sale grants frozen at launch"}
 if amount>allocations[i].amount-saleAssigned[i]{return "sale allocation exhausted"}
 if _,exists:=getSaleGrant(name,buyer);exists{return "sale grant already registered"}
 saleGrants[i].Set(string(buyer),saleGrant{amount:amount})
 saleAssigned[i]+=amount
 return ""
}
func RegisterSaleGrant(cur realm,name string,buyer address,amount int64){
 requireController(cur)
 if name=="public_presale"&&presalePrice>0{panic("paid presale only")}
 if msg:=registerSale(name,buyer,amount,time.Now().Unix());msg!=""{panic(msg)}
}
func saleAvailable(name string,buyer address,now int64)int64{
 if !isSalePool(name){return 0}
 if name=="public_presale"&&presalePrice>0&&presaleDecision(now)!=1{return 0}
 grant,exists:=getSaleGrant(name,buyer)
 if !exists{return 0}
 a:=allocations[allocationIndex(name)]
 a.amount=grant.amount
 return vested(a,launchAt,now)-grant.released
}
func claimSale(name string,buyer address,now int64)(int64,string){
 requireReady()
 i:=allocationIndex(name)
 if i<0||!isSalePool(name){return 0,"invalid sale pool"}
 n:=saleAvailable(name,buyer,now)
 if n<=0{return 0,"nothing releasable"}
 if n>saleAssigned[i]-allocations[i].released{return 0,"sale accounting mismatch"}
 if err:=ledger.Transfer(vault,buyer,n);err!=nil{return 0,err.Error()}
 grant,_:=getSaleGrant(name,buyer)
 grant.released+=n
 saleGrants[i].Set(string(buyer),grant)
 allocations[i].released+=n
 return n,""
}
func ClaimSale(cur realm,name string)int64{
 n,msg:=claimSale(name,caller(cur),time.Now().Unix())
 if msg!=""{panic(msg)}
 return n
}
func SaleGrant(name string,buyer address)string{
 if !isSalePool(name){return "missing"}
 g,exists:=getSaleGrant(name,buyer)
 if !exists{return "missing"}
 return "v1|"+strconv.FormatInt(g.amount,10)+"|"+strconv.FormatInt(g.released,10)+"|"+strconv.FormatInt(saleAvailable(name,buyer,time.Now().Unix()),10)
}
func SalePool(name string)string{
 if !isSalePool(name){return "missing"}
 i:=allocationIndex(name);a:=allocations[i]
 return "v1|"+strconv.FormatInt(a.amount,10)+"|"+strconv.FormatInt(saleAssigned[i],10)+"|"+strconv.FormatInt(a.released,10)+"|"+strconv.FormatInt(a.amount-saleAssigned[i],10)
}

// Reserve custody is independent of ordinary vesting. These two pools remain
// disabled in Release/ConfigureAllocation; only the accepted fixed recipient
// can receive a capped monthly tranche through ReleaseReserve.
// Candidate policy: no TGE release, 24 months liquidity / 36 months treasury.
// A recipient must independently accept; this does not attest multisig custody.
type reserveCustody struct {
 pending address
 recipient address
 acceptedAt int64
}
var reserveCustodies [2]reserveCustody
func reserveIndex(name string)int{
 if name=="liquidity"{return 0}
 if name=="treasury"{return 1}
 return -1
}
func reserveMonths(i int)int64{
 if i==0{return 24}
 if i==1{return 36}
 return 0
}
func proposeReserve(name string,recipient address)string{
 requireReady()
 i:=reserveIndex(name)
 if i<0||!recipient.IsValid()||recipient==vault||recipient==controller{return "invalid reserve recipient"}
 s:=&reserveCustodies[i]
 if s.recipient!=address(""){return "reserve already accepted"}
 s.pending=recipient
 return ""
}
func ProposeReserve(cur realm,name string,recipient address){
 requireController(cur)
 if msg:=proposeReserve(name,recipient);msg!=""{panic(msg)}
}
func acceptReserve(name string,recipient address,now int64)string{
 requireReady()
 i:=reserveIndex(name)
 if i<0||now<=0{return "invalid reserve acceptance"}
 s:=&reserveCustodies[i]
 if s.recipient!=address("")||s.pending==address("")||s.pending!=recipient{return "reserve acceptance denied"}
 s.recipient=recipient
 s.acceptedAt=now
 s.pending=address("")
 return ""
}
func AcceptReserve(cur realm,name string){
 if msg:=acceptReserve(name,caller(cur),time.Now().Unix());msg!=""{panic(msg)}
}
func reserveAvailable(name string,now int64)int64{
 i:=reserveIndex(name)
 if i<0||launchAt<=0{return 0}
 s:=reserveCustodies[i]
 if s.recipient==address("")||s.acceptedAt<=0{return 0}
 start:=launchAt
 if s.acceptedAt>start{start=s.acceptedAt}
 if now<start{return 0}
 periods:=(now-start)/month
 duration:=reserveMonths(i)
 if periods>duration{periods=duration}
 a:=allocations[allocationIndex(name)]
 n:=a.amount*periods/duration-a.released
 if n<0{return 0}
 return n
}
func releaseReserve(name string,now int64)(int64,string){
 requireReady()
 i:=reserveIndex(name)
 if i<0{return 0,"invalid reserve pool"}
 n:=reserveAvailable(name,now)
 if n<=0{return 0,"nothing releasable"}
 a:=&allocations[allocationIndex(name)]
 if n>a.amount-a.released{return 0,"reserve accounting mismatch"}
 if err:=ledger.Transfer(vault,reserveCustodies[i].recipient,n);err!=nil{return 0,err.Error()}
 a.released+=n
 return n,""
}
// Permissionless trigger, no recipient/amount override and no vault allowance.
func ReleaseReserve(cur realm,name string)int64{
 caller(cur)
 n,msg:=releaseReserve(name,time.Now().Unix())
 if msg!=""{panic(msg)}
 return n
}
func ReserveState(name string)string{
 i:=reserveIndex(name)
 if i<0{return "missing"}
 s:=reserveCustodies[i]
 a:=allocations[allocationIndex(name)]
 return "v1|"+strconv.FormatInt(a.amount,10)+"|"+strconv.FormatInt(reserveMonths(i),10)+"|"+string(s.pending)+"|"+string(s.recipient)+"|"+strconv.FormatInt(s.acceptedAt,10)+"|"+strconv.FormatInt(a.released,10)+"|"+strconv.FormatInt(reserveAvailable(name,time.Now().Unix()),10)
}


// Paid public presale candidate: testnet only, disabled until configured.
// No arbitrary proceeds withdrawal, manual grant bypass or mainnet sale.
// Prices are integer ugnot per whole GROW, not an exchange-rate promise.
const presaleChain = "onyx-1"
var presalePrice int64
var presaleWalletLimit int64
var presaleCloses int64
var presaleProceeds int64
func configurePresale(price,limit,closes,now int64)string{
 requireReady()
 i:=allocationIndex("public_presale")
 if !presaleCouncilReady()||!presaleTreasuryAccepted||presalePrice!=0||saleAssigned[i]!=0||launchAt<=now||closes<=now||closes>=launchAt||price<=0||limit<=0||limit>allocations[i].amount/unit{return "invalid presale configuration"}
 // Bound total possible proceeds; avoid overflowing multiplication.
 if price>9223372036854775807/(allocations[i].amount/unit){return "presale price overflow"}
 presalePrice=price;presaleWalletLimit=limit;presaleCloses=closes
 return ""
}
func ConfigurePresale(cur realm,price,limit,closes int64){
 requireController(cur)
 if runtime.ChainID()!=presaleChain{panic("presale testnet only")}
 if msg:=configurePresale(price,limit,closes,time.Now().Unix());msg!=""{panic(msg)}
}
func presaleQuote(whole,now int64)int64{
 if presalePrice<=0||presaleOutcome!=0||now>=presaleCloses||launchAt<=now||whole<=0||whole>presaleWalletLimit{return 0}
 i:=allocationIndex("public_presale")
 if whole>(allocations[i].amount-saleAssigned[i])/unit{return 0}
 return whole*presalePrice
}
func PresaleQuote(whole int64)int64{return presaleQuote(whole,time.Now().Unix())}
func PresaleState()string{
 return "v1|"+strconv.FormatInt(presalePrice,10)+"|"+strconv.FormatInt(presaleWalletLimit,10)+"|"+strconv.FormatInt(presaleCloses,10)+"|"+strconv.FormatInt(presaleProceeds,10)
}
func BuyPresale(cur realm,whole,expectedPayment int64){
 buyer:=caller(cur)
 if runtime.ChainID()!=presaleChain{panic("presale testnet only")}
 // These two checks are inseparable: an intermediary or MsgRun can
 // consume OriginSend before calling us. Only direct MsgCall guarantees
 // the attached native coins were actually received by this realm.
 if !cur.Previous().IsUserCall(){panic("direct wallet call required")}
 quote:=presaleQuote(whole,time.Now().Unix())
 if quote<=0||expectedPayment!=quote{panic("invalid presale quote")}
 sent:=unsafe.OriginSend()
 if len(sent)!=1||sent.AmountOf("ugnot")!=quote{panic("incorrect presale payment")}
 if presaleProceeds>9223372036854775807-quote{panic("presale proceeds overflow")}
 if msg:=registerSale("public_presale",buyer,whole*unit,time.Now().Unix());msg!=""{panic(msg)}
 presaleProceeds+=quote
 if PresaleNativeBalance()<presaleProceeds-presaleRefunded{panic("presale native balance deficit")}
}


// Sale-specific 2-of-3 decision council. All members must independently
// accept before a paid sale is enabled. The bootstrap controller cannot
// participate; no replacement, delegate, or generic
// arbitrary-call authority. The actual independence of keys is off-chain.
var presaleCouncil [3]address
var presaleAccepted [3]bool
var presaleVotes [3]int
var presaleOutcome int // 0 pending, 1 finalized, 2 canceled
var presaleRefunded int64
var presaleRefundFlags avl.Tree
func councilIndex(member address)int{
 for i:=0;i<3;i++{if presaleCouncil[i]==member&&member!=address(""){return i}}
 return -1
}
func presaleCouncilReady()bool{return presaleAccepted[0]&&presaleAccepted[1]&&presaleAccepted[2]}
func ConfigurePresaleCouncil(cur realm,a,b,c address){
 requireController(cur);requireReady()
 if runtime.ChainID()!=presaleChain||presaleCouncil[0]!=address("")||presalePrice!=0||!a.IsValid()||!b.IsValid()||!c.IsValid()||a==b||a==c||b==c||a==vault||b==vault||c==vault||a==controller||b==controller||c==controller{panic("invalid presale council")}
 presaleCouncil=[3]address{a,b,c}
}
func AcceptPresaleCouncil(cur realm){
 member:=caller(cur);i:=councilIndex(member)
 if runtime.ChainID()!=presaleChain||!cur.Previous().IsUserCall()||i<0||presaleAccepted[i]||presalePrice!=0{panic("council acceptance denied")}
 presaleAccepted[i]=true
}
func presaleDecision(now int64)int{
 if presaleOutcome!=0{return presaleOutcome}
 if presalePrice>0&&launchAt>0&&now>=launchAt{return 2}
 return 0
}
func VotePresale(cur realm,finalize bool){
 i:=councilIndex(caller(cur));now:=time.Now().Unix()
 if runtime.ChainID()!=presaleChain||!cur.Previous().IsUserCall()||i<0||!presaleAccepted[i]||presalePrice<=0||presaleDecision(now)!=0||presaleVotes[i]!=0{panic("presale vote denied")}
 if finalize&&now<presaleCloses{panic("presale still open")}
 vote:=2
 if finalize{vote=1}
 presaleVotes[i]=vote
 count:=0
 for _,v:=range presaleVotes{if v==vote{count++}}
 if count>=2{presaleOutcome=vote}
}
func PresaleDecision()int{return presaleDecision(time.Now().Unix())}
func PresaleCouncilState()string{
 out:="v1"
 for i:=0;i<3;i++{out+="|"+string(presaleCouncil[i])+","+strconv.FormatBool(presaleAccepted[i])+","+strconv.Itoa(presaleVotes[i])}
 return out+"|"+strconv.Itoa(PresaleDecision())
}
func PresaleNativeBalance()int64{
 if token==nil{return 0}
 return banker.NewReadonlyBanker().GetCoin(vault,"ugnot")
}
func PresaleRefunded()int64{return presaleRefunded}
func refundablePresale(buyer address,now int64)int64{
 if presalePrice<=0||presaleDecision(now)!=2||presaleRefundFlags.Get(string(buyer))!=nil{return 0}
 g,ok:=getSaleGrant("public_presale",buyer)
 if !ok||g.released!=0||g.amount<=0||g.amount%unit!=0{return 0}
 return g.amount/unit*presalePrice
}
func PresaleRefundable(buyer address)int64{return refundablePresale(buyer,time.Now().Unix())}
func RefundPresale(cur realm){
 buyer:=caller(cur)
 if runtime.ChainID()!=presaleChain||!cur.Previous().IsUserCall(){panic("direct wallet call required")}
 n:=refundablePresale(buyer,time.Now().Unix())
 if n<=0||n>presaleProceeds-presaleRefunded{panic("nothing refundable")}
 if PresaleNativeBalance()<presaleProceeds-presaleRefunded{panic("presale native balance deficit")}
 presaleRefundFlags.Set(string(buyer),true)
 presaleRefunded+=n
 banker.NewBanker(banker.BankerTypeRealmSend,cur).SendCoins(vault,buyer,chain.Coins{chain.NewCoin("ugnot",n)})
}
// Refunds do not recycle grants or re-open a canceled sale.


// Candidate Onyx proceeds custody. Recipient is fixed before purchases,
// accepts independently, and is included in the terms the council finalizes.
// No arbitrary transfer target, withdrawal amount or controller override.
// External multisig/key independence must still be independently verified.
const presaleReleaseDelay int64 = 7*86400
var presaleTreasury address
var presaleTreasuryAccepted bool
var presaleWithdrawn int64
func ProposePresaleTreasury(cur realm,recipient address){
 requireController(cur);requireReady()
 if runtime.ChainID()!=presaleChain||!presaleCouncilReady()||presalePrice!=0||presaleTreasury!=address("")||!recipient.IsValid()||recipient==vault||recipient==controller||councilIndex(recipient)>=0{panic("invalid presale treasury")}
 presaleTreasury=recipient
}
func AcceptPresaleTreasury(cur realm){
 owner:=caller(cur)
 if runtime.ChainID()!=presaleChain||!cur.Previous().IsUserCall()||owner!=presaleTreasury||presaleTreasury==address("")||presaleTreasuryAccepted||presalePrice!=0{panic("presale treasury acceptance denied")}
 presaleTreasuryAccepted=true
}
func presaleProceedsAvailable(now int64)int64{
 if !presaleTreasuryAccepted||presalePrice<=0||presaleDecision(now)!=1||launchAt<=0||now<launchAt||now-launchAt<presaleReleaseDelay||presaleRefunded!=0||presaleWithdrawn!=0{return 0}
 return presaleProceeds
}
func PresaleProceedsAvailable()int64{return presaleProceedsAvailable(time.Now().Unix())}
func PresaleCustodyState()string{
 return "v1|"+string(presaleTreasury)+"|"+strconv.FormatBool(presaleTreasuryAccepted)+"|"+strconv.FormatInt(presaleReleaseDelay,10)+"|"+strconv.FormatInt(presaleWithdrawn,10)+"|"+strconv.FormatInt(PresaleProceedsAvailable(),10)
}
func ReleasePresaleProceeds(cur realm)int64{
 caller(cur)
 if runtime.ChainID()!=presaleChain||!cur.Previous().IsUserCall(){panic("direct wallet call required")}
 n:=PresaleProceedsAvailable()
 if n<=0{panic("nothing releasable")}
 if PresaleNativeBalance()<n{panic("presale native balance deficit")}
 presaleWithdrawn=n
 banker.NewBanker(banker.BankerTypeRealmSend,cur).SendCoins(vault,presaleTreasury,chain.Coins{chain.NewCoin("ugnot",n)})
 return n
}
