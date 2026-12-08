package growhaven_market_v0_1_2

import (
 "strconv"
 "time"
 "gno.land/p/nt/avl/v0"
 grow "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow"
 world "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/growhaven_v0_1_2"
)

// Candidate: manually authorized, fixed-price, whole-lot commodity sales.
// Commodity purchases use direct payment; conversion funding is separately
// accounted in conversion.gno. No mint, admin sweep or NFT settlement.
const maxListingID=1000000000
const maxListingAmount int64=1000000000000
const maxSellerListings=10
type listing struct{seller address;item string;quantity int;amount int64;deadline int64;status string}
var listings avl.Tree
var sellerCounts avl.Tree
var sequence int
var actor address
func wallet(cur realm)address{
 if !cur.IsCurrent()||!cur.Previous().IsUserCall(){panic("direct wallet required")}
 return cur.Previous().Address()
}
func get(id int)*listing{
 if id<1||id>sequence{return nil}
 v:=listings.Get(strconv.Itoa(id));if v==nil{return nil};return v.(*listing)
}
func active(owner address)int{
 v:=sellerCounts.Get(string(owner));if v==nil{return 0};return v.(int)
}
func end(o *listing,status string){
 n:=active(o.seller);if n<1||o.status!="OPEN"{panic("listing invariant")}
 sellerCounts.Set(string(o.seller),n-1);o.status=status
}
func ListCommodity(cur realm,item string,quantity int,amount,ttl int64)int{
 seller:=wallet(cur)
 if sequence>=maxListingID||active(seller)>=maxSellerListings||amount<1||amount>maxListingAmount||ttl<60||ttl>604800||!world.GrowCommodityAvailable(seller,item,quantity){panic("invalid GROW listing")}
 actor=cur.Address();sequence++
 listings.Set(strconv.Itoa(sequence),&listing{seller:seller,item:item,quantity:quantity,amount:amount,deadline:time.Now().Unix()+ttl,status:"OPEN"})
 sellerCounts.Set(string(seller),active(seller)+1)
 return sequence
}
func BuyCommodity(cur realm,id int,seller address,item string,quantity int,amount,deadline int64){
 buyer:=wallet(cur);o:=get(id)
 if o==nil||o.status!="OPEN"||time.Now().Unix()>=o.deadline||buyer==seller||o.seller!=seller||o.item!=item||o.quantity!=quantity||o.amount!=amount||o.deadline!=deadline{panic("GROW quote unavailable")}
 if grow.Allowance(buyer,cur.Address())!=amount||grow.BalanceOf(buyer)<amount{panic("exact GROW allowance required")}
 // Payment first, then authoritative goods transfer. A rejected callback
 // rolls back payment, allowance and listing state in the same transaction.
 grow.TransferFrom(cross(cur),buyer,seller,amount)
 world.MarketDeliverCommodity(cross(cur),buyer,seller,item,quantity)
 recordGrowTrade(buyer,seller,amount,0)
 end(o,"SOLD")
}
func CancelCommodity(cur realm,id int){
 seller:=wallet(cur);o:=get(id)
 if o==nil||o.seller!=seller||o.status!="OPEN"{panic("GROW cancellation unavailable")}
 end(o,"CANCELLED")
}
func ExpireCommodity(cur realm,id int){
 _=wallet(cur);o:=get(id)
 if o==nil||o.status!="OPEN"||time.Now().Unix()<o.deadline{panic("GROW expiry unavailable")}
 end(o,"EXPIRED")
}
// Public idempotent initialization only records the actual realm address.
func InitializeMarket(cur realm){
 _=wallet(cur)
 if actor.IsValid()&&actor!=cur.Address(){panic("market actor mismatch")}
 actor=cur.Address()
}
func MarketActor()string{return string(actor)}
func ListingCount()int{return sequence}
func ActiveListings(owner address)int{return active(owner)}
func Listing(id int)string{
 o:=get(id);if o==nil{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|"+o.status+"|"+string(o.seller)+"|"+o.item+"|"+strconv.Itoa(o.quantity)+"|"+strconv.FormatInt(o.amount,10)+"|"+strconv.FormatInt(o.deadline,10)
}
func Listings(start,limit int)string{
 if start<1||start>maxListingID||limit<1||limit>25{return "invalid"}
 last:=start+limit-1;if last>sequence{last=sequence}
 next:=0;if last<sequence{next=last+1}
 out:="v1|"+strconv.Itoa(next)
 now:=time.Now().Unix()
 for i:=start;i<=last;i++{o:=get(i);if o!=nil&&o.status=="OPEN"&&now<o.deadline{out+="\n"+Listing(i)}}
 return out
}
