// Package ring — Gate A: single-price batch clear for one lot type (ugnot).
// Sell locks LotSize ugnot as the "asset". Buy locks limit ugnot as max payment.
// Bell matches max volume at one clear price; settles or refunds.
package ring

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

const LotSize int64 = 100000 // one lot = 0.1 GNOT of "asset" ugnot

const (
	sideBuy  = 0
	sideSell = 1
)

type Order struct {
	ID     int
	Side   int
	Owner  address
	Limit  int64 // buy: max ugnot for one lot; sell: min ugnot for one lot
	Locked int64
	Live   bool
}

var (
	orders     []Order
	nextID     int
	cleared    bool
	clearPrice int64
	matchedBuy int
	matchedSell int
)

func PostBuy(cur realm, limitUgnot int64) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("only user-call")
	}
	if cleared {
		return "error: book closed"
	}
	if limitUgnot < 1 {
		return "error: bad limit"
	}
	sent := unsafe.OriginSend()
	amt := int64(sent.AmountOf("ugnot"))
	if amt < limitUgnot {
		return "error: need -send >= limit"
	}
	owner := cur.Previous().Address()
	// keep only limit in realm for this order; refund excess
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pkg := cur.Address()
	if amt > limitUgnot {
		bk.SendCoins(pkg, owner, chain.Coins{{"ugnot", amt - limitUgnot}})
	}
	nextID++
	orders = append(orders, Order{
		ID: nextID, Side: sideBuy, Owner: owner, Limit: limitUgnot, Locked: limitUgnot, Live: true,
	})
	return "buy:" + strconv.Itoa(nextID)
}

func PostSell(cur realm, limitUgnot int64) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("only user-call")
	}
	if cleared {
		return "error: book closed"
	}
	if limitUgnot < 1 {
		return "error: bad limit"
	}
	sent := unsafe.OriginSend()
	amt := int64(sent.AmountOf("ugnot"))
	if amt < LotSize {
		return "error: need -send >= LotSize asset"
	}
	owner := cur.Previous().Address()
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pkg := cur.Address()
	if amt > LotSize {
		bk.SendCoins(pkg, owner, chain.Coins{{"ugnot", amt - LotSize}})
	}
	nextID++
	orders = append(orders, Order{
		ID: nextID, Side: sideSell, Owner: owner, Limit: limitUgnot, Locked: LotSize, Live: true,
	})
	return "sell:" + strconv.Itoa(nextID)
}

// Bell runs a single-price clear once. Anyone may call.
func Bell(cur realm) string {
	runtime.AssertOriginCall()
	if cleared {
		return "error: already cleared"
	}
	var buys, sells []int // indices into orders
	for i, o := range orders {
		if !o.Live {
			continue
		}
		if o.Side == sideBuy {
			buys = append(buys, i)
		} else {
			sells = append(sells, i)
		}
	}
	// sort buys by limit desc (simple insertion)
	for i := 1; i < len(buys); i++ {
		j := i
		for j > 0 && orders[buys[j-1]].Limit < orders[buys[j]].Limit {
			buys[j-1], buys[j] = buys[j], buys[j-1]
			j--
		}
	}
	// sort sells by limit asc
	for i := 1; i < len(sells); i++ {
		j := i
		for j > 0 && orders[sells[j-1]].Limit > orders[sells[j]].Limit {
			sells[j-1], sells[j] = sells[j], sells[j-1]
			j--
		}
	}
	// largest k with buy[k-1].limit >= sell[k-1].limit
	k := 0
	for k < len(buys) && k < len(sells) && orders[buys[k]].Limit >= orders[sells[k]].Limit {
		k++
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pkg := cur.Address()
	if k == 0 {
		// refund everyone
		for i, o := range orders {
			if !o.Live {
				continue
			}
			bk.SendCoins(pkg, o.Owner, chain.Coins{{"ugnot", o.Locked}})
			orders[i].Live = false
			orders[i].Locked = 0
		}
		cleared = true
		clearPrice = 0
		return "cleared:no-match"
	}
	// clear price = min of matched buy limits that still >= max of matched sell limits
	// use classic: P = sell[k-1].Limit (uniform price at marginal sell)
	P := orders[sells[k-1]].Limit
	clearPrice = P
	matchedBuy = k
	matchedSell = k
	for i := 0; i < k; i++ {
		bi := buys[i]
		si := sells[i]
		b := orders[bi]
		s := orders[si]
		// buyer pays P to seller; buyer receives LotSize asset; buyer refund limit-P; seller keeps asset lock gone
		if b.Locked < P {
			// should not happen if matched
			return "error: invariant"
		}
		bk.SendCoins(pkg, s.Owner, chain.Coins{{"ugnot", P}})
		bk.SendCoins(pkg, b.Owner, chain.Coins{{"ugnot", LotSize}}) // asset to buyer
		refund := b.Locked - P
		if refund > 0 {
			bk.SendCoins(pkg, b.Owner, chain.Coins{{"ugnot", refund}})
		}
		orders[bi].Live = false
		orders[bi].Locked = 0
		orders[si].Live = false
		orders[si].Locked = 0
	}
	// unmatched refunds
	for i, o := range orders {
		if !o.Live {
			continue
		}
		bk.SendCoins(pkg, o.Owner, chain.Coins{{"ugnot", o.Locked}})
		orders[i].Live = false
		orders[i].Locked = 0
	}
	cleared = true
	return "cleared:price=" + strconv.FormatInt(P, 10) + ":matches=" + strconv.Itoa(k)
}

func Cleared() bool { return cleared }
func ClearPrice() int64 { return clearPrice }
func OrderCount() int { return len(orders) }

func Render(_ string) string {
	out := "# Ring\n\n"
	out += "Single-price batch for one lot type (**LotSize=" + strconv.FormatInt(LotSize, 10) + " ugnot asset**).\n\n"
	out += "- **Buy:** `-send >= limit` locks max payment for one lot.\n"
	out += "- **Sell:** `-send >= LotSize` locks one asset lot; `limit` = min proceeds.\n"
	out += "- **Bell:** one clear; matched buys pay **P** and receive the lot; rest refunded.\n\n"
	if cleared {
		out += "## Status: **CLEARED**\n\n"
		out += "- clear price: **" + strconv.FormatInt(clearPrice, 10) + "** ugnot per lot\n"
		out += "- matched pairs: **" + strconv.Itoa(matchedBuy) + "**\n\n"
	} else {
		out += "## Status: **OPEN**\n\n"
	}
	out += "## Orders (" + strconv.Itoa(len(orders)) + ")\n\n"
	if len(orders) == 0 {
		out += "_None._\n"
		return out
	}
	for _, o := range orders {
		side := "BUY"
		if o.Side == sideSell {
			side = "SELL"
		}
		live := "live"
		if !o.Live {
			live = "done"
		}
		out += "- #" + strconv.Itoa(o.ID) + " " + side + " limit=" + strconv.FormatInt(o.Limit, 10) +
			" locked=" + strconv.FormatInt(o.Locked, 10) + " `" + o.Owner.String() + "` (" + live + ")\n"
	}
	return out
}
