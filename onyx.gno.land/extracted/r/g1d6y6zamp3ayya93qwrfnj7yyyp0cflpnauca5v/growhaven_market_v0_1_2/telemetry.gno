package growhaven_market_v0_1_2

import ("strconv";"gno.land/p/nt/avl/v0")
// Actual gross settled GROW cashflows, separate from Coin, conversion and
// unsold stock. Not profit, not reward eligibility, not DEX volume.
type growFlow struct{purchases,sales [4]int64}
var growFlows avl.Tree
func flow(owner address)growFlow{
 v:=growFlows.Get(string(owner));if v==nil{return growFlow{}};return v.(growFlow)
}
func recordGrowTrade(buyer,seller address,amount int64,kind int){
 if buyer==seller||amount<1||kind<0||kind>=4{panic("invalid GROW telemetry")}
 b,s:=flow(buyer),flow(seller)
 if b.purchases[kind]>9223372036854775807-amount||s.sales[kind]>9223372036854775807-amount{panic("GROW telemetry limit")}
 b.purchases[kind]+=amount;s.sales[kind]+=amount
 growFlows.Set(string(buyer),b);growFlows.Set(string(seller),s)
}
// v1|commodity purchases,sales|NFT purchases,sales|cafe purchases,sales|repair purchases,sales
func GrowTradeCashFlow(owner address)string{
 f:=flow(owner);out:="v1"
 for i:=0;i<4;i++{out+="|"+strconv.FormatInt(f.purchases[i],10)+","+strconv.FormatInt(f.sales[i],10)}
 return out
}
