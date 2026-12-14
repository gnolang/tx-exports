package growhaven_v0_1_5_5

import (
 "strconv"
 "time"
 "gno.land/p/nt/avl/v0"
 grow "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow"
)

// Candidate: manually authorized, fixed-price, whole-lot commodity sales.
// Commodity purchases use direct payment; conversion funding is separately
// accounted in conversion.gno. No mint, admin sweep or NFT settlement.
const growSettlementMaxListingID=1000000000
const growSettlementMaxListingAmount int64=1000000000000
const growSettlementMaxSellerListings=10
type growSettlementListing struct{seller address;item string;quantity int;amount int64;deadline int64;status string}
var growSettlementListings avl.Tree
var growSettlementSellerCounts avl.Tree
var growSettlementSequence int
var growSettlementActor address
func growSettlementWallet(cur realm)address{
 if !cur.IsCurrent()||!cur.Previous().IsUserCall(){panic("direct wallet required")}
 return cur.Previous().Address()
}
func growSettlementGet(id int)*growSettlementListing{
 if id<1||id>growSettlementSequence{return nil}
 v:=growSettlementListings.Get(strconv.Itoa(id));if v==nil{return nil};return v.(*growSettlementListing)
}
func growSettlementActive(owner address)int{
 v:=growSettlementSellerCounts.Get(string(owner));if v==nil{return 0};return v.(int)
}
func growSettlementEnd(o *growSettlementListing,status string){
 n:=growSettlementActive(o.seller);if n<1||o.status!="OPEN"{panic("listing invariant")}
 growSettlementSellerCounts.Set(string(o.seller),n-1);o.status=status
}
func ListCommodity(cur realm,item string,quantity int,amount,ttl int64)int{
 seller:=growSettlementWallet(cur)
 if growSettlementSequence>=growSettlementMaxListingID||growSettlementActive(seller)>=growSettlementMaxSellerListings||amount<1||amount>growSettlementMaxListingAmount||ttl<60||ttl>604800||!GrowCommodityAvailable(seller,item,quantity){panic("invalid GROW listing")}
 growSettlementActor=cur.Address();growSettlementSequence++
 growSettlementListings.Set(strconv.Itoa(growSettlementSequence),&growSettlementListing{seller:seller,item:item,quantity:quantity,amount:amount,deadline:time.Now().Unix()+ttl,status:"OPEN"})
 growSettlementSellerCounts.Set(string(seller),growSettlementActive(seller)+1)
 return growSettlementSequence
}
func BuyCommodity(cur realm,id int,seller address,item string,quantity int,amount,deadline int64){
 buyer:=growSettlementWallet(cur);o:=growSettlementGet(id)
 if o==nil||o.status!="OPEN"||time.Now().Unix()>=o.deadline||buyer==seller||o.seller!=seller||o.item!=item||o.quantity!=quantity||o.amount!=amount||o.deadline!=deadline{panic("GROW quote unavailable")}
 if grow.Allowance(buyer,cur.Address())!=amount||grow.BalanceOf(buyer)<amount{panic("exact GROW allowance required")}
 // Payment first, then authoritative goods transfer. A rejected callback
 // rolls back payment, allowance and listing state in the same transaction.
 grow.TransferFrom(cross(cur),buyer,seller,amount)
 settleGrowDeliverCommodity(buyer,seller,item,quantity)
 growSettlementRecordGrowTrade(buyer,seller,amount,0)
 growSettlementEnd(o,"SOLD")
}
func CancelCommodity(cur realm,id int){
 seller:=growSettlementWallet(cur);o:=growSettlementGet(id)
 if o==nil||o.seller!=seller||o.status!="OPEN"{panic("GROW cancellation unavailable")}
 growSettlementEnd(o,"CANCELLED")
}
func ExpireCommodity(cur realm,id int){
 _=growSettlementWallet(cur);o:=growSettlementGet(id)
 if o==nil||o.status!="OPEN"||time.Now().Unix()<o.deadline{panic("GROW expiry unavailable")}
 growSettlementEnd(o,"EXPIRED")
}
// Public idempotent initialization only records the actual realm address.
func InitializeMarket(cur realm){
 _=growSettlementWallet(cur)
 if growSettlementActor.IsValid()&&growSettlementActor!=cur.Address(){panic("market actor mismatch")}
 growSettlementActor=cur.Address()
}
func MarketActor()string{return string(growSettlementActor)}
func ListingCount()int{return growSettlementSequence}
func ActiveListings(owner address)int{return growSettlementActive(owner)}
func Listing(id int)string{
 o:=growSettlementGet(id);if o==nil{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|"+o.status+"|"+string(o.seller)+"|"+o.item+"|"+strconv.Itoa(o.quantity)+"|"+strconv.FormatInt(o.amount,10)+"|"+strconv.FormatInt(o.deadline,10)
}
func Listings(start,limit int)string{
 if start<1||start>growSettlementMaxListingID||limit<1||limit>25{return "invalid"}
 last:=start+limit-1;if last>growSettlementSequence{last=growSettlementSequence}
 next:=0;if last<growSettlementSequence{next=last+1}
 out:="v1|"+strconv.Itoa(next)
 now:=time.Now().Unix()
 for i:=start;i<=last;i++{o:=growSettlementGet(i);if o!=nil&&o.status=="OPEN"&&now<o.deadline{out+="\n"+Listing(i)}}
 return out
}
