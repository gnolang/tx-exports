package growhaven_v0_1_5_5

import (
 "strconv"
 "time"
 "gno.land/p/nt/avl/v0"
 grow "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow"
)
// Separate GROW escrow and conversion reserve, one custody address.
// No administrator withdrawal or spending of unsolicited deposits.
const growSettlementMaxOrderLiability int64=100000000000000
type growSettlementGrowOrder struct{buyer,seller address;item string;quantity int;amount,deadline int64;status string;workshop bool}
type growSettlementGrowOrderIndex struct{buy [10]int;sell [3]int}
var growSettlementGrowOrders avl.Tree
var growSettlementGrowOrderIndexes avl.Tree
var growSettlementGrowOrderSequence int
var growSettlementOrderLiability int64
func growSettlementCustodyValid(a address)bool{
 total,ok:=combinedGrowLiability(growSettlementConversionPool,growSettlementOrderLiability,growStakePrincipal)
 return ok&&grow.BalanceOf(a)>=total
}
func growSettlementRequireCustody(a address){if !growSettlementCustodyValid(a){panic("GROW custody invariant")}}
func growSettlementOrderIndex(a address)growSettlementGrowOrderIndex{
 v:=growSettlementGrowOrderIndexes.Get(string(a));if v==nil{return growSettlementGrowOrderIndex{}};return v.(growSettlementGrowOrderIndex)
}
func growSettlementStoreOrderIndex(a address,i growSettlementGrowOrderIndex){growSettlementGrowOrderIndexes.Set(string(a),i)}
func growSettlementFreeOrderSlot(ids []int)bool{for _,id:=range ids{if id==0{return true}};return false}
func growSettlementAddOrderID(ids []int,id int){
 for _,v:=range ids{if v==id{panic("duplicate GROW order index")}}
 for i,v:=range ids{if v==0{ids[i]=id;return}}
 panic("GROW order index full")
}
func growSettlementRemoveOrderID(ids []int,id int){for i,v:=range ids{if v==id{ids[i]=0;return}};panic("GROW order index missing")}
func growSettlementGetGrowOrder(id int)*growSettlementGrowOrder{
 if id<1||id>growSettlementGrowOrderSequence{return nil}
 v:=growSettlementGrowOrders.Get(strconv.Itoa(id));if v==nil{return nil};return v.(*growSettlementGrowOrder)
}
func CreateGrowOrder(cur realm,item string,quantity int,amount,ttl int64,workshop bool)int{
 buyer:=growSettlementWallet(cur);i:=growSettlementOrderIndex(buyer)
 if growSettlementGrowOrderSequence>=growSettlementMaxListingID||amount<1||amount>growSettlementMaxListingAmount||ttl<60||ttl>604800||!growSettlementFreeOrderSlot(i.buy[:])||!GrowOrderTermsValid(item,quantity,workshop)||amount>growSettlementMaxOrderLiability-growSettlementConversionPool-growSettlementOrderLiability-growStakePrincipal{panic("invalid GROW order")}
 if grow.Allowance(buyer,cur.Address())!=amount||grow.BalanceOf(buyer)<amount{panic("exact GROW allowance required")}
 growSettlementRequireCustody(cur.Address())
 settleGrowReserveOrder(buyer,item,quantity,workshop)
 grow.TransferFrom(cross(cur),buyer,cur.Address(),amount)
 growSettlementActor=cur.Address();growSettlementGrowOrderSequence++;growSettlementOrderLiability+=amount
 growSettlementGrowOrders.Set(strconv.Itoa(growSettlementGrowOrderSequence),&growSettlementGrowOrder{buyer:buyer,item:item,quantity:quantity,amount:amount,deadline:time.Now().Unix()+ttl,status:"OPEN",workshop:workshop})
 growSettlementAddOrderID(i.buy[:],growSettlementGrowOrderSequence);growSettlementStoreOrderIndex(buyer,i)
 growSettlementRequireCustody(cur.Address())
 return growSettlementGrowOrderSequence
}
func AcceptGrowOrder(cur realm,id int,buyer address,item string,quantity int,amount,deadline int64,workshop bool){
 seller:=growSettlementWallet(cur);o:=growSettlementGetGrowOrder(id);i:=growSettlementOrderIndex(seller)
 if o==nil||o.status!="OPEN"||time.Now().Unix()>=o.deadline||seller==buyer||o.buyer!=buyer||o.item!=item||o.quantity!=quantity||o.amount!=amount||o.deadline!=deadline||o.workshop!=workshop||!growSettlementFreeOrderSlot(i.sell[:])||!GrowOrderSellerEligible(seller,workshop){panic("GROW order acceptance unavailable")}
 o.seller=seller;o.status="ACCEPTED";growSettlementAddOrderID(i.sell[:],id);growSettlementStoreOrderIndex(seller,i)
}
func ReleaseGrowOrder(cur realm,id int){
 seller:=growSettlementWallet(cur);o:=growSettlementGetGrowOrder(id)
 if o==nil||o.status!="ACCEPTED"||o.seller!=seller||time.Now().Unix()>=o.deadline{panic("GROW order release unavailable")}
 i:=growSettlementOrderIndex(seller);growSettlementRemoveOrderID(i.sell[:],id);growSettlementStoreOrderIndex(seller,i)
 o.seller=address("");o.status="OPEN"
}
func growSettlementCloseGrowOrder(id int,o *growSettlementGrowOrder,status string){
 if o.amount<1||growSettlementOrderLiability<o.amount{panic("GROW escrow invariant")}
 b:=growSettlementOrderIndex(o.buyer);growSettlementRemoveOrderID(b.buy[:],id);growSettlementStoreOrderIndex(o.buyer,b)
 if o.status=="ACCEPTED"{
  s:=growSettlementOrderIndex(o.seller);growSettlementRemoveOrderID(s.sell[:],id);growSettlementStoreOrderIndex(o.seller,s)
 }
 growSettlementOrderLiability-=o.amount;o.status=status
}
func DeliverGrowOrder(cur realm,id int){
 seller:=growSettlementWallet(cur);o:=growSettlementGetGrowOrder(id)
 if o==nil||o.status!="ACCEPTED"||o.seller!=seller||time.Now().Unix()>=o.deadline{panic("GROW order delivery unavailable")}
 growSettlementRequireCustody(cur.Address())
 settleGrowDeliverOrder(o.buyer,seller,o.item,o.quantity,o.workshop)
 growSettlementCloseGrowOrder(id,o,"COMPLETED")
 grow.Transfer(cross(cur),seller,o.amount)
 growSettlementRecordGrowTrade(o.buyer,seller,o.amount,0)
 growSettlementRequireCustody(cur.Address())
}
func growSettlementRefundGrowOrder(cur realm,id int,o *growSettlementGrowOrder,status string){
 growSettlementRequireCustody(cur.Address())
 settleGrowReleaseOrder(o.buyer,o.quantity)
 growSettlementCloseGrowOrder(id,o,status)
 grow.Transfer(cross(cur),o.buyer,o.amount)
 growSettlementRequireCustody(cur.Address())
}
func CancelGrowOrder(cur realm,id int){
 buyer:=growSettlementWallet(cur);o:=growSettlementGetGrowOrder(id)
 if o==nil||o.status!="OPEN"||o.buyer!=buyer||time.Now().Unix()>=o.deadline{panic("GROW order cancellation unavailable")}
 growSettlementRefundGrowOrder(cur,id,o,"CANCELLED")
}
func ExpireGrowOrder(cur realm,id int){
 _=growSettlementWallet(cur);o:=growSettlementGetGrowOrder(id)
 if o==nil||(o.status!="OPEN"&&o.status!="ACCEPTED")||time.Now().Unix()<o.deadline{panic("GROW order expiry unavailable")}
 growSettlementRefundGrowOrder(cur,id,o,"EXPIRED")
}
func GrowOrderCount()int{return growSettlementGrowOrderSequence}
func GrowOrder(id int)string{
 o:=growSettlementGetGrowOrder(id);if o==nil{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|"+o.status+"|"+string(o.buyer)+"|"+string(o.seller)+"|"+o.item+"|"+strconv.Itoa(o.quantity)+"|"+strconv.FormatInt(o.amount,10)+"|"+strconv.FormatInt(o.deadline,10)+"|"+strconv.FormatBool(o.workshop)
}
func GrowOrders(start,limit int)string{
 if start<1||start>growSettlementMaxListingID||limit<1||limit>25{return "invalid"}
 last:=start+limit-1;if last>growSettlementGrowOrderSequence{last=growSettlementGrowOrderSequence}
 next:=0;if last<growSettlementGrowOrderSequence{next=last+1}
 out:="v1|"+strconv.Itoa(next);now:=time.Now().Unix()
 for id:=start;id<=last;id++{o:=growSettlementGetGrowOrder(id);if o!=nil&&o.status=="OPEN"&&now<o.deadline{out+="\n"+GrowOrder(id)}}
 return out
}
func growSettlementOrderIDs(ids []int)string{
 out:="";for _,id:=range ids{if id!=0{if out!=""{out+=","};out+=strconv.Itoa(id)}};return out
}
func ActiveGrowOrders(owner address)string{
 i:=growSettlementOrderIndex(owner);return "v1|"+growSettlementOrderIDs(i.buy[:])+"|"+growSettlementOrderIDs(i.sell[:])
}
// v1|conversion reserve|order liability|actual balance|unallocated surplus
func GrowCustodyState()string{
 balance:=int64(0);if growSettlementActor.IsValid(){balance=grow.BalanceOf(growSettlementActor)}
 return "v1|"+strconv.FormatInt(growSettlementConversionPool,10)+"|"+strconv.FormatInt(growSettlementOrderLiability,10)+"|"+strconv.FormatInt(balance,10)+"|"+strconv.FormatInt(balance-growSettlementConversionPool-growSettlementOrderLiability-growStakePrincipal,10)
}
