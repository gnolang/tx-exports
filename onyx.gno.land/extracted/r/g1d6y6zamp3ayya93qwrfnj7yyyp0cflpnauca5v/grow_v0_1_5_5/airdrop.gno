package grow_v0_1_5_5

import (
 "time"
 "strconv"
 "gno.land/p/nt/avl/v0"
)

// Direct grants only. A snapshot digest commits to the off-chain eligibility
// rules/data; it does not prove identity, gameplay or a Merkle entitlement.
const airdropCampaignLimit = 256
var airdropCategoryCaps = [5]int64{2000000*unit,1000000*unit,750000*unit,750000*unit,500000*unit}
// Reserved includes amounts already paid; closing returns only unused budget.
var airdropCategoryReserved [5]int64
var airdropCategoryPaid [5]int64

type airdropCampaign struct {
 category int
 budget, walletLimit, opens, closes int64
 snapshot string
 assigned, paid int64
 closed bool
}
type airdropGrant struct { amount int64; claimed bool }
var airdropCampaigns [airdropCampaignLimit]airdropCampaign
var airdropGrants [airdropCampaignLimit]avl.Tree
var airdropCount int

func validTokenomicsDigest(s string)bool{
 if len(s)!=64{return false}
 nonzero:=false
 for i:=0;i<len(s);i++{
  b:=s[i]
  if !(b>='0'&&b<='9'||b>='a'&&b<='f'){return false}
  if b!='0'{nonzero=true}
 }
 return nonzero
}
func createAirdrop(category int,budget,limit,opens,closes,now int64,snapshot string)(int,string){
 requireReady()
 if category<0||category>=len(airdropCategoryCaps)||airdropCount>=airdropCampaignLimit||launchAt<=0||opens<launchAt||opens<=now||closes<=opens||budget<=0||limit<=0||limit>budget||!validTokenomicsDigest(snapshot){return 0,"invalid campaign"}
 if budget>airdropCategoryCaps[category]-airdropCategoryReserved[category]{return 0,"category budget exceeded"}
 i:=airdropCount
 airdropCampaigns[i]=airdropCampaign{category:category,budget:budget,walletLimit:limit,opens:opens,closes:closes,snapshot:snapshot}
 airdropCategoryReserved[category]+=budget
 airdropCount++
 return i+1,""
}
func CreateAirdrop(cur realm,category int,budget,limit,opens,closes int64,snapshot string)int{
 requireController(cur)
 id,msg:=createAirdrop(category,budget,limit,opens,closes,time.Now().Unix(),snapshot)
 if msg!=""{panic(msg)}
 return id
}
func validAirdrop(id int)bool{return id>0&&id<=airdropCount}
func getAirdropGrant(id int,owner address)(airdropGrant,bool){
 if !validAirdrop(id){return airdropGrant{},false}
 v:=airdropGrants[id-1].Get(string(owner))
 if v==nil{return airdropGrant{},false}
 return v.(airdropGrant),true
}
// Individual registrations are irrevocable and freeze automatically at opens.
func registerAirdrop(id int,owner address,amount,now int64)string{
 requireReady()
 if !validAirdrop(id)||!owner.IsValid()||owner==vault||amount<=0{return "invalid grant"}
 c:=&airdropCampaigns[id-1]
 if c.closed||now>=c.opens||amount>c.walletLimit||amount>c.budget-c.assigned{return "grant unavailable"}
 if _,ok:=getAirdropGrant(id,owner);ok{return "grant already assigned"}
 airdropGrants[id-1].Set(string(owner),airdropGrant{amount:amount})
 c.assigned+=amount
 return ""
}
func RegisterAirdropGrant(cur realm,id int,owner address,amount int64){
 requireController(cur)
 if msg:=registerAirdrop(id,owner,amount,time.Now().Unix());msg!=""{panic(msg)}
}
func claimAirdrop(id int,owner address,now int64)(int64,string){
 requireReady()
 if !validAirdrop(id)||!owner.IsValid()||owner==vault{return 0,"invalid claim"}
 c:=&airdropCampaigns[id-1]
 if c.closed||now<c.opens||now>=c.closes{return 0,"claim window closed"}
 g,ok:=getAirdropGrant(id,owner)
 if !ok||g.claimed||g.amount<=0{return 0,"grant unavailable"}
 pool:=&allocations[allocationIndex("airdrop")]
 if g.amount>c.assigned-c.paid||g.amount>c.budget-c.paid||g.amount>pool.amount-pool.released||g.amount>airdropCategoryReserved[c.category]-airdropCategoryPaid[c.category]{return 0,"airdrop accounting limit"}
 if err:=ledger.Transfer(vault,owner,g.amount);err!=nil{return 0,err.Error()}
 g.claimed=true
 airdropGrants[id-1].Set(string(owner),g)
 c.paid+=g.amount
 pool.released+=g.amount
 airdropCategoryPaid[c.category]+=g.amount
 return g.amount,""
}
func ClaimAirdrop(cur realm,id int)int64{
 n,msg:=claimAirdrop(id,caller(cur),time.Now().Unix())
 if msg!=""{panic(msg)}
 return n
}
func closeAirdrop(id int,now int64)string{
 if !validAirdrop(id){return "invalid campaign"}
 c:=&airdropCampaigns[id-1]
 if c.closed||now<c.closes{return "campaign not closable"}
 unused:=c.budget-c.paid
 if unused<0||unused>airdropCategoryReserved[c.category]-airdropCategoryPaid[c.category]{return "reservation accounting error"}
 airdropCategoryReserved[c.category]-=unused
 c.closed=true
 return ""
}
func CloseAirdrop(cur realm,id int){
 caller(cur)
 if msg:=closeAirdrop(id,time.Now().Unix());msg!=""{panic(msg)}
}
func AirdropCount()int{return airdropCount}
func AirdropCategory(category int)string{
 if category<0||category>=len(airdropCategoryCaps){return "missing"}
 return "v1|"+strconv.FormatInt(airdropCategoryCaps[category],10)+"|"+strconv.FormatInt(airdropCategoryReserved[category],10)+"|"+strconv.FormatInt(airdropCategoryPaid[category],10)
}
func AirdropStatus(id int)string{
 if !validAirdrop(id){return "missing"}
 c:=airdropCampaigns[id-1]
 return "v1|direct|"+strconv.Itoa(c.category)+"|"+strconv.FormatInt(c.budget,10)+"|"+strconv.FormatInt(c.walletLimit,10)+"|"+strconv.FormatInt(c.opens,10)+"|"+strconv.FormatInt(c.closes,10)+"|"+strconv.FormatInt(c.assigned,10)+"|"+strconv.FormatInt(c.paid,10)+"|"+strconv.FormatBool(c.closed)+"|"+c.snapshot
}
func AirdropGrant(id int,owner address)string{
 g,ok:=getAirdropGrant(id,owner)
 if !ok{return "missing"}
 return "v1|"+strconv.FormatInt(g.amount,10)+"|"+strconv.FormatBool(g.claimed)
}
