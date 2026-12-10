package growhaven_market_v0_1_3

import (
 "strconv"
 "time"
 "gno.land/p/nt/avl/v0"
 grow "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow"
 world "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/growhaven_v0_1_3"
)

// Conservative TESTNET candidate terms, not a market exchange rate or
// guaranteed redemption. Never deploy unchanged without policy review.
// 1000 Coin -> 0.1 GROW; at most 1 GROW per wallet and 100 GROW globally
// per fixed UTC 30-day epoch. Claims require available, voluntarily funded
// GROW; no mint, vault access, admin sweep, reverse conversion or IOU.
const conversionStepCoins=1000
const conversionStepGrow int64=100000
const conversionWalletCap int64=1000000
const conversionPeriodCap int64=100000000
const conversionPoolCap int64=100000000
const conversionPeriodSeconds int64=2592000
type conversionUsage struct{period,paid int64}
var conversionWallets avl.Tree
var conversionBudget conversionUsage
var conversionPool int64
var conversionFunded int64
var conversionPaid int64
func ConversionPeriod()int64{return time.Now().Unix()/conversionPeriodSeconds}
func currentUsed(u conversionUsage,period int64)int64{
 if u.period!=period{return 0};return u.paid
}
func walletUsage(owner address,period int64)int64{
 v:=conversionWallets.Get(string(owner))
 if v==nil{return 0}
 return currentUsed(v.(conversionUsage),period)
}
func conversionAmount(coins int)int64{
 if coins<conversionStepCoins||coins>10000||coins%conversionStepCoins!=0{return 0}
 return int64(coins/conversionStepCoins)*conversionStepGrow
}
// Irrevocable, explicit sponsorship of the pool. Unsolicited transfers
// never increase tracked funding or create any claim or admin entitlement.
func FundConversion(cur realm,amount int64){
 sponsor:=wallet(cur)
 if amount<1||amount>conversionPoolCap-conversionPool||conversionFunded>9223372036854775807-amount{panic("invalid conversion funding")}
 if grow.Allowance(sponsor,cur.Address())!=amount||grow.BalanceOf(sponsor)<amount{panic("exact GROW allowance required")}
 requireCustody(cur.Address())
 grow.TransferFrom(cross(cur),sponsor,cur.Address(),amount)
 actor=cur.Address()
 conversionPool+=amount;conversionFunded+=amount
 requireCustody(actor)
}
// Explicit expected epoch, amount and previously used quota prevent stale
// or duplicate quotes. No mutation survives a failed cross-realm transfer.
func ConvertCoinV01(cur realm,coins int,expectedGrow,expectedPeriod,expectedUsed int64){
 owner:=wallet(cur)
 period:=ConversionPeriod();amount:=conversionAmount(coins)
 used:=walletUsage(owner,period);paid:=currentUsed(conversionBudget,period)
 if amount==0||expectedGrow!=amount||expectedPeriod!=period||expectedUsed!=used{panic("conversion quote unavailable")}
 if amount>conversionWalletCap-used||amount>conversionPeriodCap-paid{panic("conversion quota unavailable")}
 if amount>conversionPool||!custodyValid(cur.Address()){panic("conversion pool unavailable")}
 if conversionPaid>9223372036854775807-amount{panic("conversion accounting limit")}
 world.MarketDebitConversion(cross(cur),owner,coins)
 conversionWallets.Set(string(owner),conversionUsage{period:period,paid:used+amount})
 conversionBudget=conversionUsage{period:period,paid:paid+amount}
 conversionPool-=amount;conversionPaid+=amount
 grow.Transfer(cross(cur),owner,amount)
 requireCustody(cur.Address())
}
// v1|period|trackedAvailable|globalRemaining|lifetimeFunded|lifetimePaid
func ConversionPoolState()string{
 period:=ConversionPeriod()
 return "v1|"+strconv.FormatInt(period,10)+"|"+strconv.FormatInt(conversionPool,10)+"|"+strconv.FormatInt(conversionPeriodCap-currentUsed(conversionBudget,period),10)+"|"+strconv.FormatInt(conversionFunded,10)+"|"+strconv.FormatInt(conversionPaid,10)
}
// v1|period|walletUsed|walletRemaining|minCoin|minMicroGrow
func ConversionWalletState(owner address)string{
 period:=ConversionPeriod();used:=walletUsage(owner,period)
 return "v1|"+strconv.FormatInt(period,10)+"|"+strconv.FormatInt(used,10)+"|"+strconv.FormatInt(conversionWalletCap-used,10)+"|"+strconv.Itoa(conversionStepCoins)+"|"+strconv.FormatInt(conversionStepGrow,10)
}
