package growhaven_v0_1_4

import ("strconv"; "time")

const (
 openOrder = "OPEN"
 acceptedOrder = "ACCEPTED"
 completedOrder = "COMPLETED"
 cancelledOrder = "CANCELLED"
 expiredOrder = "EXPIRED"
 maxOrderQty = 100
 maxOrderReward = 100000
 maxOpenOrders = 10
 maxOrderID = 1000000000
)
type order struct {
 buyer address
 seller address
 item string
 quantity int
 reward int
 deadline int64
 status string
 workshop bool
}
var orders orderTable
var orderCount int

func CreateOrder(cur realm,item string,quantity int,reward int,ttl int64) int {
 id,err:=createOrder(caller(cur),item,quantity,reward,ttl,time.Now().Unix())
 must(err);return id
}
func AcceptOrder(cur realm,id int) { must(acceptOrder(caller(cur),id,time.Now().Unix())) }
func DeliverOrder(cur realm,id int) { must(deliverOrder(caller(cur),id,time.Now().Unix())) }
func CancelOrder(cur realm,id int) { must(cancelOrder(caller(cur),id,time.Now().Unix())) }
func ExpireOrder(cur realm,id int) { _=caller(cur);must(expireOrder(id,time.Now().Unix())) }

func createOrder(buyer address,item string,quantity,reward int,ttl,now int64) (int,string) {
 f:=farms.get(buyer)
 if f==nil { return 0,"claim first" }
 if !tradeItem(item)||quantity<1||quantity>maxOrderQty||reward<1||reward>maxOrderReward||ttl<60||ttl>604800 { return 0,"invalid order terms" }
 if f.coins<reward||!canStore(f,quantity)||countActiveIDs(f.buyerOrderIDs[:])>=maxOpenOrders||orderCount>=maxOrderID { return 0,"insufficient coin or order limit" }
 f.coins-=reward; f.locked+=reward;f.orderReserved+=quantity
 orderCount++
 insertActiveID(f.buyerOrderIDs[:],orderCount)
 orders.set(orderCount,&order{buyer:buyer,item:item,quantity:quantity,reward:reward,deadline:now+ttl,status:openOrder})
 marketStat(item).created++
 return orderCount,""
}
func acceptOrder(seller address,id int,now int64) string {
 o:=orders.get(id)
 if o==nil||o.status!=openOrder||now>=o.deadline||seller==o.buyer||farms.get(seller)==nil { return "accept unavailable" }
 f:=farms.get(seller)
 if o.workshop&&f.profession!="Craftsman"{return "primary Craftsman required"}
 if f.acceptedOrders>=3{return "accepted order limit"}
 insertActiveID(f.sellerOrderIDs[:],id)
 f.acceptedOrders++
 o.seller=seller;o.status=acceptedOrder
 return ""
}
func deliverOrder(seller address,id int,now int64) string {
 o:=orders.get(id)
 if o==nil||o.status!=acceptedOrder||o.seller!=seller||now>=o.deadline { return "delivery unavailable" }
 b:=farms.get(o.buyer);s:=farms.get(seller)
 if b==nil||s==nil { return "missing participant" }
 if o.workshop&&s.profession!="Craftsman"{return "primary Craftsman required"}
 from:=stock(s,o.item);to:=stock(b,o.item)
 if from==nil||to==nil||*from<o.quantity||b.orderReserved<o.quantity||inventoryUsed(b)>capacity(b)||s.acceptedOrders<1||*to>maxBalance-o.quantity||b.locked<o.reward||s.coins+s.locked>maxBalance-o.reward { return "insufficient stock or balance limit" }
 // All validation precedes any mutation. Settlement changes neither total Coin nor item supply.
 *from-=o.quantity;*to+=o.quantity
 b.locked-=o.reward;b.orderReserved-=o.quantity;s.coins+=o.reward;s.acceptedOrders--
 category:=commodityRole(o.item)
 b.cashFlows[category].playerPurchases+=int64(o.reward);s.cashFlows[category].playerSales+=int64(o.reward)
 removeActiveID(b.buyerOrderIDs[:],id);removeActiveID(s.sellerOrderIDs[:],id)
 o.status=completedOrder
 recordMarketSale(o)
 syncWealthRank(b);syncWealthRank(s);recordOperatingCash(b,-int64(o.reward),now);recordOperatingCash(s,int64(o.reward),now)
 recordReferralOrder(o.buyer,seller,b,s,o.item,o.quantity,o.reward)
 recordProfessionTrade(b,s,o.item)
 scoreTradeWithFarms(o.buyer,seller,b,s,now)
 return ""
}
func refund(id int,o *order,status string) string {
 b:=farms.get(o.buyer)
 if b==nil||b.locked<o.reward||b.orderReserved<o.quantity||b.coins>maxBalance-o.reward { return "invalid escrow" }
 if o.status==acceptedOrder{
  s:=farms.get(o.seller);if s==nil||s.acceptedOrders<1{return "invalid accepted order"}
  removeActiveID(s.sellerOrderIDs[:],id);s.acceptedOrders--
 }
 removeActiveID(b.buyerOrderIDs[:],id)
 b.locked-=o.reward;b.coins+=o.reward;b.orderReserved-=o.quantity
 o.status=status
 s:=marketStat(o.item)
 if status==cancelledOrder{s.cancelled++}else if status==expiredOrder{s.expired++}
 return ""
}
func cancelOrder(buyer address,id int,now int64) string {
 o:=orders.get(id)
 if o==nil||o.buyer!=buyer||o.status!=openOrder||now>=o.deadline { return "cancel unavailable" }
 return refund(id,o,cancelledOrder)
}
func expireOrder(id int,now int64) string {
 o:=orders.get(id)
 if o==nil||(o.status!=openOrder&&o.status!=acceptedOrder)||now<o.deadline { return "expire unavailable" }
 return refund(id,o,expiredOrder)
}
func OrderCount() int { return orderCount }
func Order(id int) string {
 o:=orders.get(id);if o==nil{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|"+o.status+"|"+string(o.buyer)+"|"+string(o.seller)+"|"+o.item+"|"+strconv.Itoa(o.quantity)+"|"+strconv.Itoa(o.reward)+"|"+strconv.FormatInt(o.deadline,10)
}

func releaseAcceptance(seller address,id int,now int64)string{
 o:=orders.get(id);s:=farms.get(seller)
 if o==nil||s==nil||o.status!=acceptedOrder||o.seller!=seller||now>=o.deadline||s.acceptedOrders<1{return "release unavailable"}
 removeActiveID(s.sellerOrderIDs[:],id);s.acceptedOrders--;o.seller=address("");o.status=openOrder
 return ""
}
func ReleaseAcceptance(cur realm,id int){must(releaseAcceptance(caller(cur),id,time.Now().Unix()))}
func OrderCapacity(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+strconv.Itoa(f.orderReserved)+"|"+strconv.Itoa(countActiveIDs(f.buyerOrderIDs[:]))+"|"+strconv.Itoa(f.acceptedOrders)
}

// Bounded per-commodity telemetry: lifetime terminal counts and volume,
// plus a rolling sample of the nine most recent settled order unit prices.
// Prices are integer milli-Coin per unit, not a price oracle.
type marketMetrics struct {
 created int
 completed int
 cancelled int
 expired int
 quantity int64
 volume int64
 prices [9]int64
 sampleCount int
 cursor int
}
var marketMetricsByItem=make(map[string]*marketMetrics)

func marketStat(item string)*marketMetrics{
 s:=marketMetricsByItem[item]
 if s==nil{s=&marketMetrics{};marketMetricsByItem[item]=s}
 return s
}
func recordMarketSale(o *order){
 s:=marketStat(o.item)
 s.completed++
 s.quantity+=int64(o.quantity);s.volume+=int64(o.reward)
 s.prices[s.cursor]=int64(o.reward)*1000/int64(o.quantity)
 s.cursor=(s.cursor+1)%len(s.prices)
 if s.sampleCount<len(s.prices){s.sampleCount++}
}
func medianMarketPrice(s *marketMetrics)int64{
 n:=s.sampleCount
 if n==0{return 0}
 prices:=s.prices
 for i:=1;i<n;i++{
  value:=prices[i];j:=i
  for j>0&&prices[j-1]>value{prices[j]=prices[j-1];j--}
  prices[j]=value
 }
 if n%2==1{return prices[n/2]}
 return (prices[n/2-1]+prices[n/2])/2
}
// MarketStats: v1|created,completed,cancelled,expired,active|units,coinVolume|medianMilliCoin,sampleCount.
// Active includes elapsed but not yet explicitly expired orders. No read mutates state.
// Barter is deliberately excluded because it has no Coin-denominated price.
func MarketStats(item string)string{
 if !tradeItem(item){return "invalid"}
 s:=marketMetricsByItem[item]
 if s==nil{return "v1|0,0,0,0,0|0,0|0,0"}
 active:=s.created-s.completed-s.cancelled-s.expired
 return "v1|"+strconv.Itoa(s.created)+","+strconv.Itoa(s.completed)+","+strconv.Itoa(s.cancelled)+","+strconv.Itoa(s.expired)+","+strconv.Itoa(active)+"|"+strconv.FormatInt(s.quantity,10)+","+strconv.FormatInt(s.volume,10)+"|"+strconv.FormatInt(medianMarketPrice(s),10)+","+strconv.Itoa(s.sampleCount)
}

// Market pages scan a bounded range of IDs, not an unbounded search for
// matching rows. Cursor zero means end. Active pages omit elapsed offers;
// owner pages include terminal/elapsed records for history and refunds.
// Each record uses the same fields as Order, comma-delimited within a row.
const maxMarketPage = 25
func pageRange(start,limit,count int)(int,int,bool){
 if start<1||start>maxOrderID||limit<1||limit>maxMarketPage{return 0,0,false}
 if start>count{return 0,0,true}
 end:=start+limit-1;if end>count{end=count}
 next:=0;if end<count{next=end+1};return end,next,true
}
func orderPage(start,limit int,item string,owner address,now int64)string{return orderLedgerPage(start,limit,item,owner,now,false)}
func orderLedgerPage(start,limit int,item string,owner address,now int64,all bool)string{
 if item!=""&&!tradeItem(item){return "invalid"}
 end,next,ok:=pageRange(start,limit,orderCount);if !ok{return "invalid"}
 out:="v1|"+strconv.Itoa(next)
 for id:=start;id<=end;id++{
  o:=orders.get(id);if o==nil||(item!=""&&o.item!=item){continue}
  if !all{
   if owner==address(""){if o.status!=openOrder||now>=o.deadline{continue}}else if o.buyer!=owner&&o.seller!=owner{continue}
  }
  out+="|"+strconv.Itoa(id)+","+o.status+","+string(o.buyer)+","+string(o.seller)+","+o.item+","+strconv.Itoa(o.quantity)+","+strconv.Itoa(o.reward)+","+strconv.FormatInt(o.deadline,10)
 }
 return out
}
func MarketOrders(start,limit int,item string)string{return orderPage(start,limit,item,address(""),time.Now().Unix())}
func OwnerOrders(owner address,start,limit int)string{
 if !owner.IsValid(){return "invalid"}
 return orderPage(start,limit,"",owner,time.Now().Unix())
}
func MarketTerms()string{
 return "v1|"+strconv.Itoa(maxOrderQty)+"|"+strconv.Itoa(maxOrderReward)+"|"+strconv.Itoa(maxOpenOrders)+"|3|60|604800|"+strconv.Itoa(maxMarketPage)
}


// Fixed-size live indexes per farm; never scan global historical IDs for
// current obligations. Every insertion/removal accompanies the escrow update.
// An inconsistent index panics (transaction rolls back), rather than dropping
// an obligation or silently making a second entry.
func insertActiveID(ids []int,id int){
 if id<1{panic("invalid active ID")}
 empty:=-1
 for i:=0;i<len(ids);i++{if ids[i]==id{panic("duplicate active ID")};if ids[i]==0&&empty<0{empty=i}}
 if empty<0{panic("active index full")};ids[empty]=id
}
func removeActiveID(ids []int,id int){
 for i:=0;i<len(ids);i++{if ids[i]==id{ids[i]=0;return}}
 panic("active ID missing")
}
// Live slots are the sole source of active-count truth (at most ten).
func countActiveIDs(ids []int)int{
 n:=0
 for i:=0;i<len(ids);i++{if ids[i]>0{n++}}
 return n
}
func activeIDString(ids []int)string{
 out:=""
 for i:=0;i<len(ids);i++{if ids[i]>0{if out!=""{out+=","};out+=strconv.Itoa(ids[i])}}
 return out
}
// v1|buyer order IDs|seller accepted IDs|maker barter IDs.
// Includes elapsed-but-unrefunded obligations, so they remain discoverable.
func ActiveTradeIDs(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+activeIDString(f.buyerOrderIDs[:])+"|"+activeIDString(f.sellerOrderIDs[:])+"|"+activeIDString(f.makerBarterIDs[:])
}
func activeTradeRows(owner address,now int64)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1"
 for i:=0;i<len(f.buyerOrderIDs);i++{id:=f.buyerOrderIDs[i];if id>0{o:=orders.get(id);if o==nil||o.buyer!=owner||(o.status!=openOrder&&o.status!=acceptedOrder){panic("buyer index invariant")};out+="|buy,"+strconv.Itoa(id)+","+o.status+","+strconv.FormatBool(now>=o.deadline)}}
 for i:=0;i<len(f.sellerOrderIDs);i++{id:=f.sellerOrderIDs[i];if id>0{o:=orders.get(id);if o==nil||o.seller!=owner||o.status!=acceptedOrder{panic("seller index invariant")};out+="|sell,"+strconv.Itoa(id)+","+o.status+","+strconv.FormatBool(now>=o.deadline)}}
 for i:=0;i<len(f.makerBarterIDs);i++{id:=f.makerBarterIDs[i];if id>0{b:=barters.get(id);if b==nil||b.maker!=owner||b.status!="OPEN"{panic("barter index invariant")};out+="|barter,"+strconv.Itoa(id)+","+b.status+","+strconv.FormatBool(now>=b.deadline)}}
 return out
}
func ActiveTradeState(owner address)string{return activeTradeRows(owner,time.Now().Unix())}
// Permissionless cleanup of at most three elapsed obligations per call,
// restricted to the indexed owner's actual escrow. No caller-chosen refunds.
func expireActiveTrades(owner address,limit int,now int64)int{
 if limit<1||limit>3{panic("invalid cleanup limit")}
 f:=farms.get(owner);if f==nil{return 0}
 n:=0
 for i:=0;i<len(f.buyerOrderIDs)&&n<limit;i++{id:=f.buyerOrderIDs[i];if id>0&&orders.get(id).deadline<=now{must(expireOrder(id,now));n++}}
 for i:=0;i<len(f.sellerOrderIDs)&&n<limit;i++{id:=f.sellerOrderIDs[i];if id>0&&orders.get(id).deadline<=now{must(expireOrder(id,now));n++}}
 for i:=0;i<len(f.makerBarterIDs)&&n<limit;i++{id:=f.makerBarterIDs[i];if id>0&&barters.get(id).deadline<=now{must(closeBarter(owner,id,now,true));n++}}
 return n
}
func ExpireActiveTrades(cur realm,owner address,limit int)int{_=caller(cur);return expireActiveTrades(owner,limit,time.Now().Unix())}

// Full bounded ledger page for a read-only external indexer, including terminal rows.
func OrderLedgerPage(start,limit int)string{return orderLedgerPage(start,limit,"",address(""),0,true)}

// V0.1-only callback. The manual GROW market is the sole authorized caller;
// never grant a gameplay session access to that separate realm. Legacy Coin
// records and statistics are not used for GROW settlement.
const growMarketRealm = "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/growhaven_market_v0_1_4"
const growMarketWorld = "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/growhaven_v0_1_4"
func marketDeliverCommodity(buyer,seller address,item string,quantity int)string{
 if buyer==seller||!tradeItem(item)||quantity<1||quantity>maxOrderQty{return "invalid GROW goods"}
 b,s:=farms.get(buyer),farms.get(seller)
 if b==nil||s==nil{return "claim first"}
 from,to:=stock(s,item),stock(b,item)
 if from==nil||to==nil||*from<quantity||*to>maxBalance-quantity||!canStore(b,quantity){return "GROW goods or capacity unavailable"}
 *from-=quantity;*to+=quantity
 return ""
}
func MarketDeliverCommodity(cur realm,buyer,seller address,item string,quantity int){
 if !cur.IsCurrent()||cur.PkgPath()!=growMarketWorld||cur.Previous().PkgPath()!=growMarketRealm{panic("unauthorized GROW market")}
 must(marketDeliverCommodity(buyer,seller,item,quantity))
}
func GrowCommodityAvailable(owner address,item string,quantity int)bool{
 f:=farms.get(owner)
 if f==nil||!tradeItem(item)||quantity<1||quantity>maxOrderQty{return false}
 n:=stock(f,item);return n!=nil&&*n>=quantity
}

// GROW custom orders share warehouse capacity, not Coin escrow or Coin IDs.
// Only the authenticated settlement realm can change these reservations.
func GrowOrderTermsValid(item string,quantity int,workshop bool)bool{
 return tradeItem(item)&&quantity>=1&&quantity<=maxOrderQty&&(!workshop||(quantity<=maxBusinessBatch&&recipeFor(item).role=="Craftsman"))
}
func GrowOrderSellerEligible(owner address,workshop bool)bool{
 f:=farms.get(owner);return f!=nil&&(!workshop||f.profession=="Craftsman")
}
func MarketReserveOrder(cur realm,buyer address,item string,quantity int,workshop bool){
 if !cur.IsCurrent()||cur.PkgPath()!=growMarketWorld||cur.Previous().PkgPath()!=growMarketRealm{panic("unauthorized GROW market")}
 f:=farms.get(buyer)
 if f==nil||!GrowOrderTermsValid(item,quantity,workshop)||!canStore(f,quantity){panic("GROW order capacity unavailable")}
 f.orderReserved+=quantity
}
func MarketReleaseOrder(cur realm,buyer address,quantity int){
 if !cur.IsCurrent()||cur.PkgPath()!=growMarketWorld||cur.Previous().PkgPath()!=growMarketRealm{panic("unauthorized GROW market")}
 f:=farms.get(buyer);if f==nil||quantity<1||f.orderReserved<quantity{panic("GROW order reservation unavailable")}
 f.orderReserved-=quantity
}
func MarketDeliverOrder(cur realm,buyer,seller address,item string,quantity int,workshop bool){
 if !cur.IsCurrent()||cur.PkgPath()!=growMarketWorld||cur.Previous().PkgPath()!=growMarketRealm{panic("unauthorized GROW market")}
 b,s:=farms.get(buyer),farms.get(seller)
 if buyer==seller||b==nil||s==nil||!GrowOrderTermsValid(item,quantity,workshop)||!GrowOrderSellerEligible(seller,workshop)||b.orderReserved<quantity{panic("GROW order delivery unavailable")}
 // Release exactly this order's capacity before canonical stock transfer.
 // A failure rolls back the reservation and all cross-realm writes.
 b.orderReserved-=quantity
 must(marketDeliverCommodity(buyer,seller,item,quantity))
}
