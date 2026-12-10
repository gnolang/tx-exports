package growhaven_v0_1_5

import ("strconv";"time")

// A menu is a price quote on canonical Warehouse stock, not a second inventory.
// Every successful sale consumes one real prepared dish. No free NPC goods.
var cafeItems=[24]string{"breakfast","bread","soup","pancake","omelette","tomatoSoup","cabbageRolls","carrotSoup","gardenSalad","stuffedPepper","pumpkinPie","cornSoup","pizza","sandwich","mineralWater","freshMilk","carrotJuice","tomatoJuice","vegetableSmoothie","pumpkinMilkshake","cornMilk","herbalTea","coffeeDrink","honeyDrink"}
type cafeState struct{
 open bool
 prices [24]int
 day,nextNPC int64
 npcCount,npcRevenue,reputation int
 playerOrders int64
 revenue int64
 seatSequence int
 nextArrival int64
 seats [12]cafeSeat
}
const cafeNPCDailyLimit=6
const cafeNPCDailyCoinLimit=60
const cafeGlobalDailyBudget=240
const cafeNPCInterval int64=120
const cafeMaxMenuPrice=100
var cafeBudgetDay int64
var cafeBudgetPaid int
func cafeItemIndex(item string)int{
 for i:=0;i<len(cafeItems);i++{if cafeItems[i]==item{return i}}
 return -1
}
func cafeNPCPriceCap(item string)int{
 // Provisional demand ceilings; water alone is low-value.
 switch item{
 case "mineralWater":return 2
 case "freshMilk","herbalTea","coffeeDrink","honeyDrink":return 8
 case "carrotJuice","tomatoJuice","cornMilk","pumpkinMilkshake","vegetableSmoothie":return 10
 case "bread","omelette","gardenSalad":return 10
 case "breakfast","pizza","pumpkinPie","sandwich","pancake":return 18
 }
 if cafeItemIndex(item)>=0{return 14}
 return 0
}
func setCafeOpen(f *farm,open bool)string{
 requireStarterProperty(f,"Chef")
 if f.profession!="Chef"||f.cafe.open==open{return "cafe state unavailable"}
 f.cafe.open=open;return ""
}
func SetCafeOpen(cur realm,open bool){must(setCafeOpen(requireFarm(caller(cur)),open))}
func setCafeMenu(f *farm,item string,price int)string{
 i:=cafeItemIndex(item)
 if f.profession!="Chef"||i<0||price<0||price>cafeMaxMenuPrice{return "invalid cafe menu"}
 f.cafe.prices[i]=price;return ""
}
func SetCafeMenu(cur realm,item string,price int){must(setCafeMenu(requireFarm(caller(cur)),item,price))}
func cafeQuote(f *farm,item string,price int)(*int,string){
 i:=cafeItemIndex(item)
 if f==nil||f.profession!="Chef"||!f.cafe.open||i<0||price<1||price!=f.cafe.prices[i]{return nil,"cafe closed or stale price"}
 n:=stock(f,item);if n==nil||*n<1{return nil,"menu sold out"}
 return n,""
}
func cafeSale(f *farm,price int,npc bool){
 f.coins+=price;f.cafe.revenue+=int64(price);syncWealthRank(f);recordOperatingCash(f,int64(price),rankNow())
 if npc{f.cashFlows[3].npcSales+=int64(price)}else{f.cashFlows[3].playerSales+=int64(price);f.cafe.playerOrders++}
 // Reputation grows only from bounded NPC visits; player self-dealing is not a shortcut.
 if npc&&f.cafe.reputation<100{f.cafe.reputation++}
}
func buyCafeMeal(buyer,chef address,item string,price int)string{
 a,b:=farms.get(chef),farms.get(buyer)
 if a==nil||b==nil||buyer==chef{return "invalid cafe buyer"}
 n,e:=cafeQuote(a,item,price);if e!=""{return e}
 out:=stock(b,item)
 if b.coins<price||a.coins+a.locked>maxBalance-price||out==nil||*out>=maxBalance||!canStore(b,1){return "cafe purchase unavailable"}
 *n--;*out++;b.coins-=price;b.cashFlows[3].playerPurchases+=int64(price);syncWealthRank(b);recordOperatingCash(b,-int64(price),rankNow());cafeSale(a,price,false);recordProfessionTrade(b,a,item);return ""
}
func BuyCafeMeal(cur realm,chef address,item string,price int){must(buyCafeMeal(caller(cur),chef,item,price))}
// NPC demand is deterministic and manually served, not unattended accrual.
// Global and per-owner caps are checked before any stock or Coin changes.
func serveCafeNPC(f *farm,item string,price int,now int64)string{
 n,e:=cafeQuote(f,item,price);if e!=""{return e}
 day:=now/86400+1;count,revenue:=f.cafe.npcCount,f.cafe.npcRevenue
 if f.cafe.day!=day{count=0;revenue=0}
 paid:=cafeBudgetPaid;if cafeBudgetDay!=day{paid=0}
 if now<f.cafe.nextNPC||count>=cafeNPCDailyLimit||price>cafeNPCPriceCap(item)||revenue+price>cafeNPCDailyCoinLimit||paid+price>cafeGlobalDailyBudget||f.coins+f.locked>maxBalance-price{return "NPC cafe demand unavailable"}
 *n--;cafeBudgetDay=day;cafeBudgetPaid=paid+price
 f.cafe.day=day;f.cafe.npcCount=count+1;f.cafe.npcRevenue=revenue+price;f.cafe.nextNPC=now+cafeNPCInterval
 issueCoin(price);cafeSale(f,price,true);return ""
}
// Old direct NPC service ABI is retained only as an explicit rejection.
func ServeCafeNPC(cur realm,item string,price int){panic("use queued Cafe ticket")}
func CafeState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 now:=time.Now().Unix();day:=now/86400+1;count,revenue:=f.cafe.npcCount,f.cafe.npcRevenue
 if f.cafe.day!=day{count=0;revenue=0}
 return "v1|"+strconv.FormatBool(f.cafe.open)+"|"+strconv.Itoa(f.cafe.reputation)+"|"+strconv.FormatInt(f.cafe.revenue,10)+"|"+strconv.FormatInt(f.cafe.playerOrders,10)+"|"+strconv.Itoa(count)+"|"+strconv.Itoa(revenue)+"|"+strconv.FormatInt(f.cafe.nextNPC,10)
}
func CafeMenu(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1"
 for i:=0;i<len(cafeItems);i++{item:=cafeItems[i];price:=f.cafe.prices[i];if price==0{continue};n:=stock(f,item);out+="|"+item+","+strconv.Itoa(price)+","+strconv.Itoa(*n)+","+strconv.Itoa(cafeNPCPriceCap(item))}
 return out
}
func CafeDemand()string{
 day:=time.Now().Unix()/86400+1;paid:=cafeBudgetPaid;if cafeBudgetDay!=day{paid=0}
 return "v1|"+strconv.Itoa(cafeNPCDailyLimit)+"|"+strconv.Itoa(cafeNPCDailyCoinLimit)+"|"+strconv.Itoa(cafeGlobalDailyBudget-paid)+"|"+strconv.FormatInt(cafeNPCInterval,10)
}
// Full catalog: 14 foods then 10 drinks; ingredient water is not a menu item.
func ChefMenuCatalog()string{
 out:="v1"
 for i:=0;i<len(cafeItems);i++{kind:="food";if i>=14{kind="drink"};out+="|"+cafeItems[i]+","+kind+","+strconv.Itoa(cafeNPCPriceCap(cafeItems[i]))}
 return out
}

// Chef Estate uses existing GH_PROPERTY land and Chef facility rights.
// Each kitchen facility supports two cafe seats. The existing warehouse is shared.
func ChefEstateState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 if f.profession!="Chef"{return "not-chef"}
 slots:=facility(f,"Chef")
 return "v1|"+strconv.Itoa(landSize(f))+"|"+strconv.Itoa(slots)+"|"+strconv.Itoa(cafeSeatCapacity(f))+"|"+strconv.Itoa(capacity(f))+"|"+strconv.Itoa(inventoryUsed(f))
}


// Fixed 12-seat table; timestamps expire lazily without a background job.
// NPC tickets are unpaid quotes. Dine-in seats represent completed player sales.
type cafeSeat struct{
 id int
 guest address
 item string
 price int
 ready,until int64
 served bool
}
const cafeArrivalInterval int64=30
const cafeOrderWait int64=15
const cafeTicketTTL int64=600
const cafeDiningDuration int64=60
func cafeFreeSeat(f *farm,now int64)int{
 seatCapacity:=cafeSeatCapacity(f)
 active:=0;free:=-1
 for i:=0;i<len(f.cafe.seats);i++{
  if f.cafe.seats[i].until>now{active++}else if i<seatCapacity&&free<0{free=i}
 }
 if active>=seatCapacity{return -1};return free
}
func queueCafeNPC(f *farm,item string,price int,now int64)(int,string){
 _,e:=cafeQuote(f,item,price);if e!=""{return 0,e}
 slot:=cafeFreeSeat(f,now)
 day:=now/86400+1;count:=f.cafe.npcCount;if f.cafe.day!=day{count=0}
 if slot<0||now<f.cafe.nextArrival||count>=cafeNPCDailyLimit||price>cafeNPCPriceCap(item)||f.cafe.seatSequence>=maxBalance{return 0,"NPC queue unavailable"}
 // Only one pending ticket per dish is permitted; stock is checked again at service.
 for i:=0;i<len(f.cafe.seats);i++{q:=f.cafe.seats[i];if q.until>now&&!q.served&&q.item==item{return 0,"dish already queued"}}
 f.cafe.seatSequence++;id:=f.cafe.seatSequence
 f.cafe.seats[slot]=cafeSeat{id:id,item:item,price:price,ready:now+cafeOrderWait,until:now+cafeTicketTTL}
 f.cafe.nextArrival=now+cafeArrivalInterval;return id,""
}
func QueueCafeNPC(cur realm,item string,price int)int{id,e:=queueCafeNPC(requireFarm(caller(cur)),item,price,time.Now().Unix());must(e);return id}
func cafeTicketSlot(f *farm,id int,now int64)int{
 if id<1{return -1}
 for i:=0;i<len(f.cafe.seats);i++{q:=f.cafe.seats[i];if q.id==id&&q.until>now{return i}}
 return -1
}
func serveCafeTicket(f *farm,id int,now int64)string{
 slot:=cafeTicketSlot(f,id,now)
 // Capacity limits new admissions; a valid existing ticket survives a later property reduction.
 if f.profession!="Chef"||slot<0{return "cafe ticket unavailable"}
 q:=f.cafe.seats[slot];if q.served||q.guest!=address("")||now<q.ready{return "cafe ticket not ready"}
 if e:=serveCafeNPC(f,q.item,q.price,now);e!=""{return e}
 q.served=true;q.until=now+cafeDiningDuration;f.cafe.seats[slot]=q;return ""
}
func ServeCafeTicket(cur realm,id int){must(serveCafeTicket(requireFarm(caller(cur)),id,time.Now().Unix()))}
func cancelCafeTicket(f *farm,id int,now int64)string{
 slot:=cafeTicketSlot(f,id,now);if f.profession!="Chef"||slot<0||f.cafe.seats[slot].served{return "cafe cancellation unavailable"}
 f.cafe.seats[slot]=cafeSeat{};return ""
}
func CancelCafeTicket(cur realm,id int){must(cancelCafeTicket(requireFarm(caller(cur)),id,time.Now().Unix()))}
func dineAtCafe(buyer,chef address,item string,price int,now int64)string{
 a,b:=farms.get(chef),farms.get(buyer)
 if a==nil||b==nil||buyer==chef||now<b.cafeDiningUntil{return "invalid or already dining customer"}
 n,e:=cafeQuote(a,item,price);if e!=""{return e}
 slot:=cafeFreeSeat(a,now)
 if slot<0||a.cafe.seatSequence>=maxBalance||b.coins<price||a.coins+a.locked>maxBalance-price{return "cafe dine-in unavailable"}
 if e:=applyMealNeeds(b,item);e!=""{return e}
 *n--;b.coins-=price;b.cashFlows[3].playerPurchases+=int64(price);syncWealthRank(b);recordOperatingCash(b,-int64(price),rankNow());cafeSale(a,price,false);recordProfessionTrade(b,a,item)
 a.cafe.seatSequence++;b.cafeDiningUntil=now+cafeDiningDuration
 a.cafe.seats[slot]=cafeSeat{id:a.cafe.seatSequence,guest:buyer,item:item,price:price,ready:now,until:b.cafeDiningUntil,served:true};return ""
}
func DineAtCafe(cur realm,chef address,item string,price int){must(dineAtCafe(caller(cur),chef,item,price,time.Now().Unix()))}
// v1|capacity|occupied|nextArrival|seat,id,guest,item,price,ready,until,served...
func CafeQueue(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"};if f.profession!="Chef"{return "not-chef"}
 now:=time.Now().Unix();active:=0;rows:=""
 for i:=0;i<len(f.cafe.seats);i++{q:=f.cafe.seats[i];if q.until<=now{continue};active++
 rows+="|"+strconv.Itoa(i)+","+strconv.Itoa(q.id)+","+string(q.guest)+","+q.item+","+strconv.Itoa(q.price)+","+strconv.FormatInt(q.ready,10)+","+strconv.FormatInt(q.until,10)+","+strconv.FormatBool(q.served)}
 return "v1|"+strconv.Itoa(cafeSeatCapacity(f))+"|"+strconv.Itoa(active)+"|"+strconv.FormatInt(f.cafe.nextArrival,10)+rows
}

// GROW player meals do not touch the NPC Coin menu or revenue counters.
func GrowCafeEligible(owner address,item string)bool{
 f:=farms.get(owner);return f!=nil&&f.profession=="Chef"&&cafeItemIndex(item)>=0
}
func MarketServeCafe(cur realm,buyer,chef address,item string,dine bool){
 if !cur.IsCurrent()||cur.PkgPath()!=growMarketWorld||cur.Previous().PkgPath()!=growMarketRealm{panic("unauthorized GROW market")}
 a,b:=farms.get(chef),farms.get(buyer)
 if buyer==chef||b==nil||!GrowCafeEligible(chef,item)||!a.cafe.open{panic("GROW cafe unavailable")}
 n:=stock(a,item);if n==nil||*n<1{panic("GROW cafe sold out")}
 if !dine{
  out:=stock(b,item);if out==nil||*out>=maxBalance||!canStore(b,1){panic("GROW cafe capacity unavailable")}
  *n--;*out++;return
 }
 now:=time.Now().Unix();slot:=cafeFreeSeat(a,now)
 if slot<0||now<b.cafeDiningUntil||a.cafe.seatSequence>=maxBalance{panic("GROW cafe seat unavailable")}
 must(applyMealNeeds(b,item));*n--
 a.cafe.seatSequence++;b.cafeDiningUntil=now+cafeDiningDuration
 // Zero Coin price denotes a paid GROW seat; actual GROW price is logged
 // in the settlement realm, never in Coin-denominated CafeQueue.
 a.cafe.seats[slot]=cafeSeat{id:a.cafe.seatSequence,guest:buyer,item:item,ready:now,until:b.cafeDiningUntil,served:true}
}
