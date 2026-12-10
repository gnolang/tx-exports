package growhaven_v0_1_4

import ("strconv"; grow "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow")

var convertedCoin int64

func conversionDebit(f *farm,coins int)string{
 if f==nil||!f.tutorialHarvested||!f.tutorialSold||f.profession==""||coins<=0||coins>1000000||f.coins<coins{return "conversion debit unavailable"}
 if convertedCoin>9223372036854775807-int64(coins)||spentCoin>9223372036854775807-int64(coins)||f.conversionSpent>9223372036854775807-int64(coins)||f.cashFlows[0].investment>9223372036854775807-int64(coins){return "conversion accounting limit"}
 f.coins-=coins
 syncWealthRank(f)
 spendCoin(coins)
 convertedCoin+=int64(coins)
 f.conversionSpent+=int64(coins)
 // Acquisition of an external token is a General investment outflow,
 // not NPC consumption or income. Historical cash-flow wire format stays v1.
 f.cashFlows[0].investment+=int64(coins)
 return ""
}
// Historical Coin conversion entry point. Immediate caller owns the farm
// and receives GROW. If settlement panics, the entire transaction rolls back,
// including Coin supply, investment and conversion counters.
func ConvertCoin(cur realm,season,coins int,expectedGrow int64)int64{
 owner:=caller(cur)
 if season<1||season>60||expectedGrow<=0||expectedGrow>10000000{panic("invalid conversion quote")}
 must(conversionDebit(requireFarm(owner),coins))
 n:=grow.SettleConversion(cross(cur),season,owner,coins,expectedGrow)
 if n!=expectedGrow{panic("conversion settlement mismatch")}
 return n
}
func CoinConversionState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+strconv.FormatInt(f.conversionSpent,10)+"|"+strconv.FormatInt(convertedCoin,10)
}

// Cosmetics are nontransferable entitlements under GDD sections 07/09/11.
// No random paid draw, extra NFT supply, production effect or Coin reward.
// Existing GROW premium ownership is the only authority for paid cosmetics.
func cosmeticAvailable(owner address,item string)bool{
 f:=farms.get(owner);if f==nil{return false}
 switch item{
 case "default":return true
 case "harvest_badge":return f.achievements&1!=0
 case "referral_banner","referral_crest":return hasReferralCosmetic(owner,item)
 case "referral_weekly_badge":return RankedWins(owner,"Weekly Referral")>0
 case "garden_theme","farm_banner","festival_decor":return grow.OwnsPremium(owner,item)
 }
 return false
}
func selectCosmetic(owner address,item string)string{
 if !cosmeticAvailable(owner,item){return "cosmetic unavailable"}
 farms.get(owner).selectedCosmetic=item;return ""
}
func SelectCosmetic(cur realm,item string){must(selectCosmetic(caller(cur),item))}
func CosmeticState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 active:=f.selectedCosmetic;if active==""||!cosmeticAvailable(owner,active){active="default"}
 out:="v1|"+active
 for _,item:=range [8]string{"default","harvest_badge","garden_theme","farm_banner","festival_decor","referral_banner","referral_crest","referral_weekly_badge"}{if cosmeticAvailable(owner,item){out+="|"+item}}
 return out
}

// The funded candidate pool uses the same canonical debit and accounting.
// The immutable historical GROW conversion authority is not changed.
func MarketDebitConversion(cur realm,owner address,coins int){
 if !cur.IsCurrent()||cur.PkgPath()!=growMarketWorld||cur.Previous().PkgPath()!=growMarketRealm{panic("unauthorized GROW market")}
 must(conversionDebit(requireFarm(owner),coins))
}
