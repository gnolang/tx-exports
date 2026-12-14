package grow_v0_1_5_5

import ("time";"strconv";"gno.land/p/nt/avl/v0")

// Provisional testnet cosmetic catalogue. None of these entitlements changes
// production, Coin income, rewards, capacity, or any competitive score.
// No real-money price guarantee; catalogue review is required before release.
const premiumCount = 3
type premiumItem struct {
 name string
 price int64
}
var premiumCatalog = [premiumCount]premiumItem{
 {name:"garden_theme",price:5*unit},
 {name:"farm_banner",price:10*unit},
 {name:"festival_decor",price:20*unit},
}
var premiumOwned avl.Tree
func premiumMask(owner address)int{
 v:=premiumOwned.Get(string(owner))
 if v==nil{return 0}
 return v.(int)
}
var premiumSold [premiumCount]int64
var premiumRevenue int64

func premiumIndex(item string)int{
 for i:=0;i<premiumCount;i++{if premiumCatalog[i].name==item{return i}}
 return -1
}
func PremiumPrice(item string)int64{
 i:=premiumIndex(item);if i<0{return 0}
 return premiumCatalog[i].price
}
func OwnsPremium(owner address,item string)bool{
 i:=premiumIndex(item)
 return i>=0&&(premiumMask(owner)&(1<<i))!=0
}
func buyPremium(owner address,item string,quote,now int64)string{
 requireReady()
 i:=premiumIndex(item)
 if launchAt<=0||now<launchAt||!owner.IsValid()||owner==vault||i<0||quote<=0{return "premium unavailable"}
 if quote!=premiumCatalog[i].price{return "price mismatch"}
 if OwnsPremium(owner,item){return "premium already owned"}
 // Keep cumulative telemetry within a signed 64-bit integer; check before
 // moving tokens. Purchase revenue is locked, not an extra reward budget.
 if premiumRevenue>9223372036854775807-quote||premiumSold[i]>=9223372036854775807{return "premium accounting limit"}
 if err:=ledger.Transfer(owner,vault,quote);err!=nil{return err.Error()}
 premiumOwned.Set(string(owner),premiumMask(owner)|(1<<i))
 premiumSold[i]++
 premiumRevenue+=quote
 return ""
}
// Payment and entitlement update are one atomic realm call. No arbitrary
// receiver, refund, burn, or withdrawal is exposed by this path.
func BuyPremium(cur realm,item string,expectedPrice int64){
 if msg:=buyPremium(caller(cur),item,expectedPrice,time.Now().Unix());msg!=""{panic(msg)}
}
func PremiumCatalog()string{
 out:="v1"
 for _,item:=range premiumCatalog{out+="|"+item.name+","+strconv.FormatInt(item.price,10)}
 return out
}
func PremiumPortfolio(owner address)string{
 out:="v1"
 for _,item:=range premiumCatalog{if OwnsPremium(owner,item.name){out+="|"+item.name}}
 return out
}
func PremiumRevenue()int64{return premiumRevenue}
func PremiumSales(item string)int64{
 i:=premiumIndex(item);if i<0{return 0};return premiumSold[i]
}
// Supply accounting is separate from cumulative revenue: returned tokens
// must not extend the original issuance/vesting budgets.
func VaultAccounting()string{
 released:=int64(0)
 for _,a:=range allocations{released+=a.released}
 return "v1|"+strconv.FormatInt(TotalSupply(),10)+"|"+strconv.FormatInt(released,10)+"|"+strconv.FormatInt(premiumRevenue,10)+"|"+strconv.FormatInt(BalanceOf(vault),10)
}

// Registered GRC20 transfers can send tokens to the vault outside BuyPremium.
// Such unsolicited deposits remain locked and never increase allocation caps.
// A negative discrepancy indicates a deficit, not available treasury revenue.
func VaultSurplus()int64{
 if token==nil{return 0}
 released:=int64(0)
 for _,a:=range allocations{released+=a.released}
 return BalanceOf(vault)-(maximumSupply-released+premiumRevenue)
}
