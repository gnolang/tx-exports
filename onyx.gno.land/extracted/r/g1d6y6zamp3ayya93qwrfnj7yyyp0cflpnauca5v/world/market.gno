package world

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
}
var orders=make(map[int]*order)
var orderCount int
var activeOrders=make(map[address]int)

func CreateOrder(cur realm,item string,quantity int,reward int,ttl int64) int {
 id,err:=createOrder(caller(cur),item,quantity,reward,ttl,time.Now().Unix())
 must(err);return id
}
func AcceptOrder(cur realm,id int) { must(acceptOrder(caller(cur),id,time.Now().Unix())) }
func DeliverOrder(cur realm,id int) { must(deliverOrder(caller(cur),id,time.Now().Unix())) }
func CancelOrder(cur realm,id int) { must(cancelOrder(caller(cur),id,time.Now().Unix())) }
func ExpireOrder(cur realm,id int) { _=caller(cur);must(expireOrder(id,time.Now().Unix())) }

func createOrder(buyer address,item string,quantity,reward int,ttl,now int64) (int,string) {
 f:=farms[buyer]
 if f==nil { return 0,"claim first" }
 if !tradeItem(item)||quantity<1||quantity>maxOrderQty||reward<1||reward>maxOrderReward||ttl<60||ttl>604800 { return 0,"invalid order terms" }
 if f.coins<reward||activeOrders[buyer]>=maxOpenOrders||orderCount>=maxOrderID { return 0,"insufficient coin or order limit" }
 f.coins-=reward; f.locked+=reward
 orderCount++
 orders[orderCount]=&order{buyer:buyer,item:item,quantity:quantity,reward:reward,deadline:now+ttl,status:openOrder}
 activeOrders[buyer]++
 return orderCount,""
}
func acceptOrder(seller address,id int,now int64) string {
 o:=orders[id]
 if o==nil||o.status!=openOrder||now>=o.deadline||seller==o.buyer||farms[seller]==nil { return "accept unavailable" }
 o.seller=seller;o.status=acceptedOrder
 return ""
}
func deliverOrder(seller address,id int,now int64) string {
 o:=orders[id]
 if o==nil||o.status!=acceptedOrder||o.seller!=seller||now>=o.deadline { return "delivery unavailable" }
 b:=farms[o.buyer];s:=farms[seller]
 if b==nil||s==nil { return "missing participant" }
 from:=stock(s,o.item);to:=stock(b,o.item)
 if from==nil||to==nil||*from<o.quantity||*to>maxBalance-o.quantity||b.locked<o.reward||s.coins+s.locked>maxBalance-o.reward { return "insufficient stock or balance limit" }
 // All validation precedes any mutation. Settlement changes neither total Coin nor item supply.
 *from-=o.quantity;*to+=o.quantity
 b.locked-=o.reward;s.coins+=o.reward
 o.status=completedOrder;activeOrders[o.buyer]--
 scoreTrade(o.buyer,seller,now)
 return ""
}
func refund(o *order,status string) string {
 b:=farms[o.buyer]
 if b==nil||b.locked<o.reward||b.coins>maxBalance-o.reward { return "invalid escrow" }
 b.locked-=o.reward;b.coins+=o.reward
 o.status=status;activeOrders[o.buyer]--
 return ""
}
func cancelOrder(buyer address,id int,now int64) string {
 o:=orders[id]
 if o==nil||o.buyer!=buyer||o.status!=openOrder||now>=o.deadline { return "cancel unavailable" }
 return refund(o,cancelledOrder)
}
func expireOrder(id int,now int64) string {
 o:=orders[id]
 if o==nil||(o.status!=openOrder&&o.status!=acceptedOrder)||now<o.deadline { return "expire unavailable" }
 return refund(o,expiredOrder)
}
func OrderCount() int { return orderCount }
func Order(id int) string {
 o:=orders[id];if o==nil{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|"+o.status+"|"+string(o.buyer)+"|"+string(o.seller)+"|"+o.item+"|"+strconv.Itoa(o.quantity)+"|"+strconv.Itoa(o.reward)+"|"+strconv.FormatInt(o.deadline,10)
}
