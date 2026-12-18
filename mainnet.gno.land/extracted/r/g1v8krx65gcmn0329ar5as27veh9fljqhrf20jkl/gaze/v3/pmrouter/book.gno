package pmrouter

import (
	"chain"
	"encoding/binary"
	"encoding/hex"
	"math/bits"
	"strconv"
	"strings"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
)

// Bounds of the live order index and of the walks that read it.
const (
	// DefaultRouteFills is the number of resting orders a route fills at most
	// when its limit is zero.
	DefaultRouteFills = 50
	// MaxRouteFills is the largest fill limit a route accepts.
	MaxRouteFills = 50
	// MaxRouteScan is the number of index entries a route reads at most: the
	// orders it fills, skips or removes as expired, and the first order beyond
	// its price limit.
	MaxRouteScan = 100
	// DefaultViewOrders is the page size of a view called with zero or less.
	DefaultViewOrders = 50
	// MaxViewOrders is the largest page size of a view.
	MaxViewOrders = 100
	// MaxViewScan is the number of index entries one page visits at most,
	// counting the expired orders it skips.
	MaxViewScan = 400
	// MaxPruneScan is the number of index entries one PruneExpiredOrders call
	// visits at most.
	MaxPruneScan = 100
)

// The reasons a route stops walking the book, which QuoteOrderFills reports.
const (
	StopAmount = "amount" // the amount is used up
	StopLimit  = "limit"  // the fill limit is reached
	StopScan   = "scan"   // MaxRouteScan entries were visited
	StopPrice  = "price"  // the next order is beyond the price limit
	StopEnd    = "end"    // no listed order is left
)

// The live index keeps one tree per side and direction of a market. It lists
// the orders that are neither filled nor cancelled, keyed by price and then by
// position in the market, so a walk from the start meets them in the order a
// taker fills them. An expired order stays listed until a route reaches it,
// its maker cancels it, or PruneExpiredOrders removes it.
func bookKey(marketId string, isYes, isBuy bool) string {
	side := "/no"
	if isYes {
		side = "/yes"
	}
	if isBuy {
		return marketId + side + "/buy"
	}
	return marketId + side + "/sell"
}

func bookOf(marketId string, isYes, isBuy bool) *avl.Tree {
	v := books.Get(bookKey(marketId, isYes, isBuy))
	if v == nil {
		return nil
	}
	return v.(*avl.Tree)
}

// padIndex writes a non-negative integer with 19 digits, enough for any int64,
// so that keys sort in numeric order.
func padIndex(i int) string {
	s := strconv.Itoa(i)
	return strings.Repeat("0", 19-len(s)) + s
}

// priceKey places an order in its book: by exact price, collateral per share,
// best price first, then by position in the market.
//
// The price part is floor(collateral * 2^128 / shares) in 48 hex digits.
// Amounts enter as int64, so both are below 2^63, two different prices differ
// by more than 2^-126, and their scaled floors differ by more than four. Equal
// price parts therefore mean equal prices. A buy order inverts the bits so that
// the highest bid comes first.
func priceKey(o *Order) string {
	shares := o.Shares.Uint64()
	collateral := o.Collateral.Uint64()
	q2, r := collateral/shares, collateral%shares
	q1, r := bits.Div64(r, 0, shares)
	q0, _ := bits.Div64(r, 0, shares)
	if o.IsBuy {
		q2, q1, q0 = ^q2, ^q1, ^q0
	}
	var buf [32]byte
	binary.BigEndian.PutUint64(buf[0:8], q2)
	binary.BigEndian.PutUint64(buf[8:16], q1)
	binary.BigEndian.PutUint64(buf[16:24], q0)
	binary.BigEndian.PutUint64(buf[24:32], uint64(o.Index))
	return hex.EncodeToString(buf[:24]) + "/" + hex.EncodeToString(buf[24:])
}

// list adds a new order to the live index of its side and direction.
func list(o *Order) {
	b := bookOf(o.MarketId, o.IsYes, o.IsBuy)
	if b == nil {
		b = avl.NewTree()
		books.Set(bookKey(o.MarketId, o.IsYes, o.IsBuy), b)
	}
	b.Set(priceKey(o), o)
}

// unlist removes an order from the live index. Every order was listed when it
// was placed, and an order that is no longer listed stays unchanged.
func unlist(o *Order) {
	bookOf(o.MarketId, o.IsYes, o.IsBuy).Remove(priceKey(o))
}

// unlistExpired removes expired orders of one book and reports the removal.
func unlistExpired(marketId string, isYes, isBuy bool, expired []*Order) {
	if len(expired) == 0 {
		return
	}
	for _, o := range expired {
		unlist(o)
	}
	chain.Emit("OrdersPruned", "marketId", marketId, "isYes", boolString(isYes),
		"isBuy", boolString(isBuy), "count", itoa(len(expired)))
}

// PruneExpiredOrders visits up to limit entries of one side and direction of a
// market after cursor, removes the expired orders among them from the live
// index, and returns how many it removed with the cursor of the next call. A
// limit of zero visits MaxPruneScan entries, an empty cursor starts at the best
// price, and an empty next cursor means the walk reached the end of the book.
// Anyone may call it: an expired order cannot be filled, and its maker still
// cancels it to take back the escrow and claims its proceeds as before.
func PruneExpiredOrders(cur realm, marketId string, isYes, isBuy bool, cursor string,
	limit int64) (int, string) {
	if limit < 0 || limit > MaxPruneScan {
		errors.Fail(errors.Validation, "limit must be between 0 and MaxPruneScan")
	}
	if limit == 0 {
		limit = MaxPruneScan
	}
	b := bookOf(marketId, isYes, isBuy)
	if b == nil {
		return 0, ""
	}
	now := nowUnix()
	expired := []*Order{}
	visited := 0
	last, next := "", ""
	b.Iterate(after(cursor), "", func(key string, value any) bool {
		if visited >= int(limit) {
			next = last
			return true
		}
		visited++
		last = key
		if o := value.(*Order); now > o.Deadline {
			expired = append(expired, o)
		}
		return false
	})
	unlistExpired(marketId, isYes, isBuy, expired)
	return len(expired), next
}

// after returns the first key a walk that continues after cursor may visit.
func after(cursor string) string {
	if cursor == "" {
		return ""
	}
	return cursor + "\x00"
}

// GetListedOrderCount returns the number of orders of one side and direction
// of a market in the live index, expired orders that are not removed yet
// included.
func GetListedOrderCount(marketId string, isYes, isBuy bool) int {
	b := bookOf(marketId, isYes, isBuy)
	if b == nil {
		return 0
	}
	return b.Size()
}

func viewLimit(limit int) int {
	if limit <= 0 {
		return DefaultViewOrders
	}
	if limit > MaxViewOrders {
		return MaxViewOrders
	}
	return limit
}

// liveOrders returns up to limit unexpired orders of a book after the cursor,
// in book order, and the cursor of the next page. It visits at most MaxViewScan
// entries. The next cursor is empty when the walk reached the end of the book.
func liveOrders(marketId string, isYes, isBuy bool, cursor string, limit int) ([]*Order, string) {
	out := []*Order{}
	b := bookOf(marketId, isYes, isBuy)
	if b == nil {
		return out, ""
	}
	now := nowUnix()
	visited := 0
	last, next := "", ""
	b.Iterate(after(cursor), "", func(key string, value any) bool {
		if len(out) >= limit || visited >= MaxViewScan {
			next = last
			return true
		}
		visited++
		last = key
		if o := value.(*Order); now <= o.Deadline {
			out = append(out, o)
		}
		return false
	})
	return out, next
}

// GetActiveOrders returns up to limit orders of one side and direction of a
// market that can be filled now, best price first and in placement order at
// equal prices. GetActiveOrdersPage continues the list.
func GetActiveOrders(marketId string, isYes, isBuy bool, limit int) []Order {
	page, _ := GetActiveOrdersPage(marketId, isYes, isBuy, "", limit)
	return page
}

// GetActiveOrdersPage returns the orders that follow cursor in the order of
// GetActiveOrders, and the cursor of the next page. An empty cursor starts at
// the best price. A limit of zero or less returns DefaultViewOrders orders,
// and a limit above MaxViewOrders returns MaxViewOrders orders.
//
// One page visits at most MaxViewScan entries and skips expired orders that
// are still listed, so a page can be short, or empty, while the next cursor
// is not. Only an empty next cursor means that the book has no more orders.
// The book can change between calls; a page continues after the key of the
// cursor, so it never repeats an order that the previous page returned.
func GetActiveOrdersPage(marketId string, isYes, isBuy bool, cursor string, limit int) ([]Order, string) {
	orders, next := liveOrders(marketId, isYes, isBuy, cursor, viewLimit(limit))
	out := make([]Order, 0, len(orders))
	for _, o := range orders {
		out = append(out, copyOrder(o))
	}
	return out, next
}

// maxPriceBps is the largest int64. A view shows a higher price as this value.
const maxPriceBps = 1<<63 - 1

// priceBpsOf returns the price of an order in basis points of collateral per
// share, rounded down, and at most maxPriceBps.
func priceBpsOf(o *Order) int64 {
	shares := o.Shares.Uint64()
	hi, lo := bits.Mul64(o.Collateral.Uint64(), uint64(math.BPS))
	if hi >= shares {
		return maxPriceBps
	}
	bps, _ := bits.Div64(hi, lo, shares)
	if bps > maxPriceBps {
		return maxPriceBps
	}
	return int64(bps)
}

// GetOrderbook returns the aggregated bid and ask levels of one side of a
// market. Bids are the buy orders, priced high to low, and asks are the sell
// orders, priced low to high. Each side scans at most MaxViewScan entries
// and aggregates up to depth live orders, capped at MaxViewOrders (default
// DefaultViewOrders). The last price may be incomplete. Expired listings can
// exhaust the scan even when more live orders follow. Use GetActiveOrdersPage
// from the beginning for a cursor.
func GetOrderbook(marketId string, isYes bool, depth int) ([]Level, []Level) {
	depth = viewLimit(depth)
	return levelsOf(marketId, isYes, true, depth), levelsOf(marketId, isYes, false, depth)
}

// levelsOf groups the best orders of a book by their price in basis points.
// The book is sorted by exact price, so orders of one level are adjacent.
func levelsOf(marketId string, isYes, isBuy bool, depth int) []Level {
	orders, _ := liveOrders(marketId, isYes, isBuy, "", depth)
	levels := []Level{}
	for _, o := range orders {
		price := priceBpsOf(o)
		n := len(levels)
		if n == 0 || levels[n-1].PriceBps != price {
			levels = append(levels, Level{PriceBps: price, Shares: zero(), Collateral: zero()})
			n++
		}
		if isBuy {
			levels[n-1].Collateral = math.Add(levels[n-1].Collateral, o.EscrowCollateral)
		} else {
			levels[n-1].Shares = math.Add(levels[n-1].Shares, o.EscrowShares)
		}
		levels[n-1].Count++
	}
	return levels
}

// BookQuote previews the book part of FillOrdersThenSwap.
type BookQuote struct {
	Shares     *uint256.Uint // shares the resting orders would trade
	Collateral *uint256.Uint // collateral the resting orders would trade
	Left       *uint256.Uint // part of the amount left for the AMM
	Fills      int           // resting orders that would be filled
	Expired    int           // expired orders the route would remove from the index
	Scanned    int           // index entries the route would visit
	Stop       string        // why the walk would stop, one of the Stop constants
}

// QuoteOrderFills previews the resting orders that FillOrdersThenSwap with the
// same arguments would fill now, and what it would leave for the AMM. It
// changes nothing and does not check that the market is trading.
func QuoteOrderFills(marketId string, isYes, isBuy bool, amount, limit, limitPriceBps int64) BookQuote {
	p := planRoute(marketId, isYes, isBuy, math.Amount("amount", amount),
		routeFills(limit, limitPriceBps), limitPriceBps)
	return BookQuote{
		Shares:     p.shares,
		Collateral: p.collateral,
		Left:       p.left,
		Fills:      len(p.fills),
		Expired:    len(p.expired),
		Scanned:    p.scanned,
		Stop:       p.stop,
	}
}

// routeFills checks the limits of a route and returns its fill limit.
func routeFills(limit, limitPriceBps int64) int {
	if limit < 0 {
		errors.Fail(errors.Validation, "limit is negative")
	}
	if limit > MaxRouteFills {
		errors.Fail(errors.Validation, "limit is above MaxRouteFills")
	}
	if limitPriceBps < 0 {
		errors.Fail(errors.Validation, "limitPriceBps is negative")
	}
	if limit == 0 {
		return DefaultRouteFills
	}
	return int(limit)
}

// routePlan is the book part of a route, worked out before anything moves.
type routePlan struct {
	fills      []*Order
	quantities []*uint256.Uint // shares to fill from each order of fills
	expired    []*Order
	shares     *uint256.Uint
	collateral *uint256.Uint
	left       *uint256.Uint
	scanned    int
	stop       string
}

// planRoute walks the resting orders that a taker meets: the sell orders for
// a buy and the buy orders for a sale, best price first and in placement order
// at equal prices. It plans each fill with the arithmetic of FillOrder, skips
// an order that the rest of the amount cannot fill, collects expired orders
// for removal, and stops at the first order beyond the price limit, after
// maxFills fills, or after MaxRouteScan entries.
func planRoute(marketId string, isYes, isBuy bool, amount *uint256.Uint, maxFills int,
	limitPriceBps int64) *routePlan {
	p := &routePlan{shares: zero(), collateral: zero(), left: amount.Clone(), stop: StopEnd}
	b := bookOf(marketId, isYes, !isBuy)
	if b != nil {
		now := nowUnix()
		b.Iterate("", "", func(key string, value any) bool {
			if p.left.IsZero() {
				return true
			}
			if len(p.fills) >= maxFills {
				p.stop = StopLimit
				return true
			}
			if p.scanned >= MaxRouteScan {
				p.stop = StopScan
				return true
			}
			p.scanned++
			o := value.(*Order)
			if now > o.Deadline {
				p.expired = append(p.expired, o)
				return false
			}
			if !withinPriceLimit(o, limitPriceBps) {
				p.stop = StopPrice
				return true
			}
			q := fillableShares(o, p.left, isBuy)
			if q.IsZero() {
				return false
			}
			movedShares, movedCollateral := fillAmounts(o, q)
			p.fills = append(p.fills, o)
			p.quantities = append(p.quantities, q)
			p.shares = math.Add(p.shares, movedShares)
			p.collateral = math.Add(p.collateral, movedCollateral)
			if isBuy {
				p.left = math.Sub(p.left, movedCollateral)
			} else {
				p.left = math.Sub(p.left, movedShares)
			}
			return false
		})
	}
	if p.left.IsZero() {
		p.stop = StopAmount
	}
	return p
}

// withinPriceLimit compares the exact price of a resting order with the
// taker's limit in basis points of collateral per share: a sell order may cost
// at most the limit and a buy order must pay at least the limit. A limit of
// zero admits every order.
func withinPriceLimit(o *Order, limitPriceBps int64) bool {
	if limitPriceBps == 0 {
		return true
	}
	price := math.Mul(o.Collateral, math.I64(math.BPS))
	bound := math.Mul(math.I64(limitPriceBps), o.Shares)
	if o.IsBuy {
		return price.Gte(bound)
	}
	return price.Lte(bound)
}

// fillableShares returns how many shares of a resting order the rest of a
// route fills: all of them when the amount covers them, the most the amount
// pays for when the order accepts a partial fill, and zero otherwise.
func fillableShares(o *Order, left *uint256.Uint, isBuy bool) *uint256.Uint {
	q := math.Sub(o.Shares, o.SharesFilled)
	if isBuy {
		if left.Lt(math.Sub(o.Collateral, o.CollateralFilled)) {
			if !o.PartialFill {
				return zero()
			}
			// Invert FillOrder's cumulative ceiling to find the largest
			// total quantity covered by the previous and current payments.
			paidThrough := math.Add(o.CollateralFilled, left)
			maxTotalShares := math.MulDiv(paidThrough, o.Shares, o.Collateral)
			q = math.Sub(maxTotalShares, o.SharesFilled)
		}
	} else if left.Lt(q) {
		if !o.PartialFill || bidPayment(o, left).IsZero() {
			return zero()
		}
		q = left.Clone()
	}
	return q
}
