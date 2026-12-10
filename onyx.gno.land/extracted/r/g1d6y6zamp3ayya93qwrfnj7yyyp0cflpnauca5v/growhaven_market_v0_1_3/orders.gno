package growhaven_market_v0_1_3

import (
 "strconv"
 "time"
 "gno.land/p/nt/avl/v0"
 grow "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow"
 world "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/growhaven_v0_1_3"
)
// Separate GROW escrow and conversion reserve, one custody address.
// No administrator withdrawal or spending of unsolicited deposits.
const maxOrderLiability int64=100000000000000
type growOrder struct{buyer,seller address;item string;quantity int;amount,deadline int64;status string;workshop bool}
type growOrderIndex struct{buy [10]int;sell [3]int}
var growOrders avl.Tree
var growOrderIndexes avl.Tree
var growOrderSequence int
var orderLiability int64
func custodyValid(a address)bool{
 return conversionPool>=0&&orderLiability>=0&&orderLiability<=maxOrderLiability-conversionPool&&grow.BalanceOf(a)>=conversionPool+orderLiability
}
func requireCustody(a address){if !custodyValid(a){panic("GROW custody invariant")}}
func orderIndex(a address)growOrderIndex{
 v:=growOrderIndexes.Get(string(a));if v==nil{return growOrderIndex{}};return v.(growOrderIndex)
}
func storeOrderIndex(a address,i growOrderIndex){growOrderIndexes.Set(string(a),i)}
func freeOrderSlot(ids []int)bool{for _,id:=range ids{if id==0{return true}};return false}
func addOrderID(ids []int,id int){
 for _,v:=range ids{if v==id{panic("duplicate GROW order index")}}
 for i,v:=range ids{if v==0{ids[i]=id;return}}
 panic("GROW order index full")
}
func removeOrderID(ids []int,id int){for i,v:=range ids{if v==id{ids[i]=0;return}};panic("GROW order index missing")}
func getGrowOrder(id int)*growOrder{
 if id<1||id>growOrderSequence{return nil}
 v:=growOrders.Get(strconv.Itoa(id));if v==nil{return nil};return v.(*growOrder)
}
func CreateGrowOrder(cur realm,item string,quantity int,amount,ttl int64,workshop bool)int{
 buyer:=wallet(cur);i:=orderIndex(buyer)
 if growOrderSequence>=maxListingID||amount<1||amount>maxListingAmount||ttl<60||ttl>604800||!freeOrderSlot(i.buy[:])||!world.GrowOrderTermsValid(item,quantity,workshop)||amount>maxOrderLiability-conversionPool-orderLiability{panic("invalid GROW order")}
 if grow.Allowance(buyer,cur.Address())!=amount||grow.BalanceOf(buyer)<amount{panic("exact GROW allowance required")}
 requireCustody(cur.Address())
 world.MarketReserveOrder(cross(cur),buyer,item,quantity,workshop)
 grow.TransferFrom(cross(cur),buyer,cur.Address(),amount)
 actor=cur.Address();growOrderSequence++;orderLiability+=amount
 growOrders.Set(strconv.Itoa(growOrderSequence),&growOrder{buyer:buyer,item:item,quantity:quantity,amount:amount,deadline:time.Now().Unix()+ttl,status:"OPEN",workshop:workshop})
 addOrderID(i.buy[:],growOrderSequence);storeOrderIndex(buyer,i)
 requireCustody(cur.Address())
 return growOrderSequence
}
func AcceptGrowOrder(cur realm,id int,buyer address,item string,quantity int,amount,deadline int64,workshop bool){
 seller:=wallet(cur);o:=getGrowOrder(id);i:=orderIndex(seller)
 if o==nil||o.status!="OPEN"||time.Now().Unix()>=o.deadline||seller==buyer||o.buyer!=buyer||o.item!=item||o.quantity!=quantity||o.amount!=amount||o.deadline!=deadline||o.workshop!=workshop||!freeOrderSlot(i.sell[:])||!world.GrowOrderSellerEligible(seller,workshop){panic("GROW order acceptance unavailable")}
 o.seller=seller;o.status="ACCEPTED";addOrderID(i.sell[:],id);storeOrderIndex(seller,i)
}
func ReleaseGrowOrder(cur realm,id int){
 seller:=wallet(cur);o:=getGrowOrder(id)
 if o==nil||o.status!="ACCEPTED"||o.seller!=seller||time.Now().Unix()>=o.deadline{panic("GROW order release unavailable")}
 i:=orderIndex(seller);removeOrderID(i.sell[:],id);storeOrderIndex(seller,i)
 o.seller=address("");o.status="OPEN"
}
func closeGrowOrder(id int,o *growOrder,status string){
 if o.amount<1||orderLiability<o.amount{panic("GROW escrow invariant")}
 b:=orderIndex(o.buyer);removeOrderID(b.buy[:],id);storeOrderIndex(o.buyer,b)
 if o.status=="ACCEPTED"{
  s:=orderIndex(o.seller);removeOrderID(s.sell[:],id);storeOrderIndex(o.seller,s)
 }
 orderLiability-=o.amount;o.status=status
}
func DeliverGrowOrder(cur realm,id int){
 seller:=wallet(cur);o:=getGrowOrder(id)
 if o==nil||o.status!="ACCEPTED"||o.seller!=seller||time.Now().Unix()>=o.deadline{panic("GROW order delivery unavailable")}
 requireCustody(cur.Address())
 world.MarketDeliverOrder(cross(cur),o.buyer,seller,o.item,o.quantity,o.workshop)
 closeGrowOrder(id,o,"COMPLETED")
 grow.Transfer(cross(cur),seller,o.amount)
 recordGrowTrade(o.buyer,seller,o.amount,0)
 requireCustody(cur.Address())
}
func refundGrowOrder(cur realm,id int,o *growOrder,status string){
 requireCustody(cur.Address())
 world.MarketReleaseOrder(cross(cur),o.buyer,o.quantity)
 closeGrowOrder(id,o,status)
 grow.Transfer(cross(cur),o.buyer,o.amount)
 requireCustody(cur.Address())
}
func CancelGrowOrder(cur realm,id int){
 buyer:=wallet(cur);o:=getGrowOrder(id)
 if o==nil||o.status!="OPEN"||o.buyer!=buyer||time.Now().Unix()>=o.deadline{panic("GROW order cancellation unavailable")}
 refundGrowOrder(cur,id,o,"CANCELLED")
}
func ExpireGrowOrder(cur realm,id int){
 _=wallet(cur);o:=getGrowOrder(id)
 if o==nil||(o.status!="OPEN"&&o.status!="ACCEPTED")||time.Now().Unix()<o.deadline{panic("GROW order expiry unavailable")}
 refundGrowOrder(cur,id,o,"EXPIRED")
}
func GrowOrderCount()int{return growOrderSequence}
func GrowOrder(id int)string{
 o:=getGrowOrder(id);if o==nil{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|"+o.status+"|"+string(o.buyer)+"|"+string(o.seller)+"|"+o.item+"|"+strconv.Itoa(o.quantity)+"|"+strconv.FormatInt(o.amount,10)+"|"+strconv.FormatInt(o.deadline,10)+"|"+strconv.FormatBool(o.workshop)
}
func GrowOrders(start,limit int)string{
 if start<1||start>maxListingID||limit<1||limit>25{return "invalid"}
 last:=start+limit-1;if last>growOrderSequence{last=growOrderSequence}
 next:=0;if last<growOrderSequence{next=last+1}
 out:="v1|"+strconv.Itoa(next);now:=time.Now().Unix()
 for id:=start;id<=last;id++{o:=getGrowOrder(id);if o!=nil&&o.status=="OPEN"&&now<o.deadline{out+="\n"+GrowOrder(id)}}
 return out
}
func orderIDs(ids []int)string{
 out:="";for _,id:=range ids{if id!=0{if out!=""{out+=","};out+=strconv.Itoa(id)}};return out
}
func ActiveGrowOrders(owner address)string{
 i:=orderIndex(owner);return "v1|"+orderIDs(i.buy[:])+"|"+orderIDs(i.sell[:])
}
// v1|conversion reserve|order liability|actual balance|unallocated surplus
func GrowCustodyState()string{
 balance:=int64(0);if actor.IsValid(){balance=grow.BalanceOf(actor)}
 return "v1|"+strconv.FormatInt(conversionPool,10)+"|"+strconv.FormatInt(orderLiability,10)+"|"+strconv.FormatInt(balance,10)+"|"+strconv.FormatInt(balance-conversionPool-orderLiability,10)
}
