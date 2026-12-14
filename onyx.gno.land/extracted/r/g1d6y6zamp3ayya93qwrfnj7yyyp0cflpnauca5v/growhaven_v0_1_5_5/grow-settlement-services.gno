package growhaven_v0_1_5_5

import (
 "strconv"
 "time"
 "gno.land/p/nt/avl/v0"
 grow "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow"
)

// Bounded offers: one repair offer or one per known Cafe menu item per
// provider. Renewals and cancellation advance a monotonic revision.
type growSettlementServiceOffer struct{amount,deadline,revision int64}
var growSettlementServiceOffers avl.Tree
func growSettlementServiceKey(provider address,item string)string{return string(provider)+"|"+item}
func growSettlementOffer(provider address,item string)growSettlementServiceOffer{
 v:=growSettlementServiceOffers.Get(growSettlementServiceKey(provider,item));if v==nil{return growSettlementServiceOffer{}};return v.(growSettlementServiceOffer)
}
func growSettlementSetOffer(cur realm,item string,amount,ttl int64){
 provider:=growSettlementWallet(cur)
 eligible:=GrowCafeEligible(provider,item)
 if item=="repair"{eligible=GrowRepairEligible(provider)}
 if !eligible||amount<0||amount>growSettlementMaxListingAmount||(amount==0&&ttl!=0)||(amount>0&&(ttl<60||ttl>604800)){panic("invalid GROW service offer")}
 old:=growSettlementOffer(provider,item);if old.revision>=9223372036854775807{panic("service revision exhausted")}
 deadline:=int64(0);if amount>0{deadline=time.Now().Unix()+ttl}
 growSettlementServiceOffers.Set(growSettlementServiceKey(provider,item),growSettlementServiceOffer{amount:amount,deadline:deadline,revision:old.revision+1})
 growSettlementActor=cur.Address()
}
func SetGrowCafeMenu(cur realm,item string,amount,ttl int64){
 if item=="repair"{panic("invalid Cafe item")};growSettlementSetOffer(cur,item,amount,ttl)
}
func SetGrowRepairOffer(cur realm,amount,ttl int64){growSettlementSetOffer(cur,"repair",amount,ttl)}
// v1|amountMicroGrow|deadline|revision
func GrowServiceOffer(provider address,item string)string{
 o:=growSettlementOffer(provider,item)
 return "v1|"+strconv.FormatInt(o.amount,10)+"|"+strconv.FormatInt(o.deadline,10)+"|"+strconv.FormatInt(o.revision,10)
}
func growSettlementPayService(cur realm,buyer,provider address,item string,amount,deadline,revision int64){
 o:=growSettlementOffer(provider,item)
 if buyer==provider||amount<1||o.amount!=amount||o.deadline!=deadline||o.revision!=revision||time.Now().Unix()>=deadline{panic("GROW service quote unavailable")}
 if grow.Allowance(buyer,cur.Address())!=amount||grow.BalanceOf(buyer)<amount{panic("exact GROW allowance required")}
 grow.TransferFrom(cross(cur),buyer,provider,amount)
}
func BuyGrowCafeMeal(cur realm,chef address,item string,dine bool,amount,deadline,revision int64){
 buyer:=growSettlementWallet(cur);if item=="repair"{panic("invalid Cafe item")}
 growSettlementPayService(cur,buyer,chef,item,amount,deadline,revision)
 settleGrowServeCafe(buyer,chef,item,dine)
 growSettlementRecordGrowTrade(buyer,chef,amount,2)
}
func BuyGrowRepair(cur realm,maker address,id int,snapshot string,amount,deadline,revision int64){
 buyer:=growSettlementWallet(cur)
 growSettlementPayService(cur,buyer,maker,"repair",amount,deadline,revision)
 settleGrowRepairTool(buyer,maker,id,snapshot)
 growSettlementRecordGrowTrade(buyer,maker,amount,3)
}
