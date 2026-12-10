package growhaven_market_v0_1_3

import (
 "strconv"
 "time"
 "gno.land/p/nt/avl/v0"
 grow "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow"
 world "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/growhaven_v0_1_3"
)

// Bounded offers: one repair offer or one per known Cafe menu item per
// provider. Renewals and cancellation advance a monotonic revision.
type serviceOffer struct{amount,deadline,revision int64}
var serviceOffers avl.Tree
func serviceKey(provider address,item string)string{return string(provider)+"|"+item}
func offer(provider address,item string)serviceOffer{
 v:=serviceOffers.Get(serviceKey(provider,item));if v==nil{return serviceOffer{}};return v.(serviceOffer)
}
func setOffer(cur realm,item string,amount,ttl int64){
 provider:=wallet(cur)
 eligible:=world.GrowCafeEligible(provider,item)
 if item=="repair"{eligible=world.GrowRepairEligible(provider)}
 if !eligible||amount<0||amount>maxListingAmount||(amount==0&&ttl!=0)||(amount>0&&(ttl<60||ttl>604800)){panic("invalid GROW service offer")}
 old:=offer(provider,item);if old.revision>=9223372036854775807{panic("service revision exhausted")}
 deadline:=int64(0);if amount>0{deadline=time.Now().Unix()+ttl}
 serviceOffers.Set(serviceKey(provider,item),serviceOffer{amount:amount,deadline:deadline,revision:old.revision+1})
 actor=cur.Address()
}
func SetGrowCafeMenu(cur realm,item string,amount,ttl int64){
 if item=="repair"{panic("invalid Cafe item")};setOffer(cur,item,amount,ttl)
}
func SetGrowRepairOffer(cur realm,amount,ttl int64){setOffer(cur,"repair",amount,ttl)}
// v1|amountMicroGrow|deadline|revision
func GrowServiceOffer(provider address,item string)string{
 o:=offer(provider,item)
 return "v1|"+strconv.FormatInt(o.amount,10)+"|"+strconv.FormatInt(o.deadline,10)+"|"+strconv.FormatInt(o.revision,10)
}
func payService(cur realm,buyer,provider address,item string,amount,deadline,revision int64){
 o:=offer(provider,item)
 if buyer==provider||amount<1||o.amount!=amount||o.deadline!=deadline||o.revision!=revision||time.Now().Unix()>=deadline{panic("GROW service quote unavailable")}
 if grow.Allowance(buyer,cur.Address())!=amount||grow.BalanceOf(buyer)<amount{panic("exact GROW allowance required")}
 grow.TransferFrom(cross(cur),buyer,provider,amount)
}
func BuyGrowCafeMeal(cur realm,chef address,item string,dine bool,amount,deadline,revision int64){
 buyer:=wallet(cur);if item=="repair"{panic("invalid Cafe item")}
 payService(cur,buyer,chef,item,amount,deadline,revision)
 world.MarketServeCafe(cross(cur),buyer,chef,item,dine)
 recordGrowTrade(buyer,chef,amount,2)
}
func BuyGrowRepair(cur realm,maker address,id int,snapshot string,amount,deadline,revision int64){
 buyer:=wallet(cur)
 payService(cur,buyer,maker,"repair",amount,deadline,revision)
 world.MarketRepairTool(cross(cur),buyer,maker,id,snapshot)
 recordGrowTrade(buyer,maker,amount,3)
}
