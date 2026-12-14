package growhaven_v0_1_5_5

import (
 "strconv"
 "time"
 "gno.land/p/nt/avl/v0"
 grow "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow"
)

// Conservative TESTNET candidate terms, not a market exchange rate or
// guaranteed redemption. Never deploy unchanged without policy review.
// 1000 Coin -> 0.1 GROW; at most 1 GROW per wallet and 100 GROW globally
// per fixed UTC 30-day epoch. Claims require available, voluntarily funded
// GROW; no mint, vault access, admin sweep, reverse conversion or IOU.
const growSettlementConversionStepCoins=1000
const growSettlementConversionStepGrow int64=100000
const growSettlementConversionWalletCap int64=1000000
const growSettlementConversionPeriodCap int64=100000000
const growSettlementConversionPoolCap int64=100000000
const growSettlementConversionPeriodSeconds int64=2592000
type growSettlementConversionUsage struct{period,paid int64}
var growSettlementConversionWallets avl.Tree
var growSettlementConversionBudget growSettlementConversionUsage
var growSettlementConversionPool int64
var growSettlementConversionFunded int64
var growSettlementConversionPaid int64
func ConversionPeriod()int64{return time.Now().Unix()/growSettlementConversionPeriodSeconds}
func growSettlementCurrentUsed(u growSettlementConversionUsage,period int64)int64{
 if u.period!=period{return 0};return u.paid
}
func growSettlementWalletUsage(owner address,period int64)int64{
 v:=growSettlementConversionWallets.Get(string(owner))
 if v==nil{return 0}
 return growSettlementCurrentUsed(v.(growSettlementConversionUsage),period)
}
func growSettlementConversionAmount(coins int)int64{
 if coins<growSettlementConversionStepCoins||coins>10000||coins%growSettlementConversionStepCoins!=0{return 0}
 return int64(coins/growSettlementConversionStepCoins)*growSettlementConversionStepGrow
}
// Irrevocable, explicit sponsorship of the pool. Unsolicited transfers
// never increase tracked funding or create any claim or admin entitlement.
const unifiedConversionApproved=false
func UnifiedConversionEnabled()bool{return unifiedConversionApproved}
func FundConversion(cur realm,amount int64){
 if !unifiedConversionApproved{panic("conversion policy unavailable")}
 sponsor:=growSettlementWallet(cur)
 if amount<1||amount>growSettlementConversionPoolCap-growSettlementConversionPool||growSettlementConversionFunded>9223372036854775807-amount{panic("invalid conversion funding")}
 if grow.Allowance(sponsor,cur.Address())!=amount||grow.BalanceOf(sponsor)<amount{panic("exact GROW allowance required")}
 growSettlementRequireCustody(cur.Address())
 grow.TransferFrom(cross(cur),sponsor,cur.Address(),amount)
 growSettlementActor=cur.Address()
 growSettlementConversionPool+=amount;growSettlementConversionFunded+=amount
 growSettlementRequireCustody(growSettlementActor)
}
// Explicit expected epoch, amount and previously used quota prevent stale
// or duplicate quotes. No mutation survives a failed cross-realm transfer.
func ConvertCoinV01(cur realm,coins int,expectedGrow,expectedPeriod,expectedUsed int64){
 if !unifiedConversionApproved{panic("conversion policy unavailable")}
 owner:=growSettlementWallet(cur)
 period:=ConversionPeriod();amount:=growSettlementConversionAmount(coins)
 used:=growSettlementWalletUsage(owner,period);paid:=growSettlementCurrentUsed(growSettlementConversionBudget,period)
 if amount==0||expectedGrow!=amount||expectedPeriod!=period||expectedUsed!=used{panic("conversion quote unavailable")}
 if amount>growSettlementConversionWalletCap-used||amount>growSettlementConversionPeriodCap-paid{panic("conversion quota unavailable")}
 if amount>growSettlementConversionPool||!growSettlementCustodyValid(cur.Address()){panic("conversion pool unavailable")}
 if growSettlementConversionPaid>9223372036854775807-amount{panic("conversion accounting limit")}
 settleGrowDebitConversion(owner,coins)
 growSettlementConversionWallets.Set(string(owner),growSettlementConversionUsage{period:period,paid:used+amount})
 growSettlementConversionBudget=growSettlementConversionUsage{period:period,paid:paid+amount}
 growSettlementConversionPool-=amount;growSettlementConversionPaid+=amount
 grow.Transfer(cross(cur),owner,amount)
 growSettlementRequireCustody(cur.Address())
}
// v1|period|trackedAvailable|globalRemaining|lifetimeFunded|lifetimePaid
func ConversionPoolState()string{
 if !unifiedConversionApproved{return "v1|"+strconv.FormatInt(ConversionPeriod(),10)+"|"+strconv.FormatInt(growSettlementConversionPool,10)+"|0|"+strconv.FormatInt(growSettlementConversionFunded,10)+"|"+strconv.FormatInt(growSettlementConversionPaid,10)}
 period:=ConversionPeriod()
 return "v1|"+strconv.FormatInt(period,10)+"|"+strconv.FormatInt(growSettlementConversionPool,10)+"|"+strconv.FormatInt(growSettlementConversionPeriodCap-growSettlementCurrentUsed(growSettlementConversionBudget,period),10)+"|"+strconv.FormatInt(growSettlementConversionFunded,10)+"|"+strconv.FormatInt(growSettlementConversionPaid,10)
}
// v1|period|walletUsed|walletRemaining|minCoin|minMicroGrow
func ConversionWalletState(owner address)string{
 if !unifiedConversionApproved{return "v1|"+strconv.FormatInt(ConversionPeriod(),10)+"|"+strconv.FormatInt(growSettlementWalletUsage(owner,ConversionPeriod()),10)+"|0|"+strconv.Itoa(growSettlementConversionStepCoins)+"|"+strconv.FormatInt(growSettlementConversionStepGrow,10)}
 period:=ConversionPeriod();used:=growSettlementWalletUsage(owner,period)
 return "v1|"+strconv.FormatInt(period,10)+"|"+strconv.FormatInt(used,10)+"|"+strconv.FormatInt(growSettlementConversionWalletCap-used,10)+"|"+strconv.Itoa(growSettlementConversionStepCoins)+"|"+strconv.FormatInt(growSettlementConversionStepGrow,10)
}
