// Package batchauction computes the uniform clearing price and fills of a
// sealed-batch double auction (a "frequent batch auction").
//
// Every order that is in the batch when it closes trades at the SAME price.
// Arrival order inside the batch is irrelevant to price and only breaks exact
// ties in the integer rounding of pro-rata fills, so there is nothing to gain
// by front-running or reordering transactions inside a batch.
//
// The package is pure: it holds no state and moves no funds. A realm keeps the
// book and escrow, hands the open orders to Clear, and applies the fills.
package batchauction

import (
	"math/bits"
	"sort"
)

type Side int

const (
	Buy  Side = 1
	Sell Side = 2
)

func (s Side) String() string {
	switch s {
	case Buy:
		return "buy"
	case Sell:
		return "sell"
	}
	return "invalid"
}

// Order is a limit order. Qty is the quantity still open. Lower IDs arrived
// earlier; IDs must be unique within one call to Clear.
type Order struct {
	ID    uint64
	Owner address
	Side  Side
	Price int64 // limit price, quote units per 1 base unit
	Qty   int64 // open quantity in base units
}

// Fill is the quantity of one order executed at the clearing price.
type Fill struct {
	OrderID uint64
	Owner   address
	Side    Side
	Limit   int64
	Qty     int64
}

// Result describes one clearing.
// Volume == 0 means the book did not cross and Price is meaningless.
type Result struct {
	Price  int64
	Volume int64
	Demand int64 // total buy qty with limit >= Price
	Supply int64 // total sell qty with limit <= Price
	Fills  []Fill
}

// Clear finds the uniform clearing price and the fills.
//
// Price rule, applied over every distinct limit price in the book:
//  1. maximise executed volume min(Demand(p), Supply(p));
//  2. then minimise the imbalance |Demand(p) - Supply(p)|;
//  3. then pick the candidate closest to refPrice (the previous clearing
//     price), lower price on an exact tie; with refPrice <= 0, the lower median.
//
// Allocation: on each side, orders with strictly better limits than the
// marginal level fill completely; the marginal level shares the rest pro rata
// to open quantity. Rounding leftovers go one unit at a time to the oldest
// orders (lowest ID) at that level.
//
// Orders with Qty <= 0, Price <= 0 or an invalid Side are ignored.
func Clear(orders []*Order, refPrice int64) Result {
	var buys, sells []*Order
	for _, o := range orders {
		if o == nil || o.Qty <= 0 || o.Price <= 0 {
			continue
		}
		switch o.Side {
		case Buy:
			buys = append(buys, o)
		case Sell:
			sells = append(sells, o)
		}
	}
	if len(buys) == 0 || len(sells) == 0 {
		return Result{}
	}

	prices := distinctPrices(buys, sells)
	n := len(prices)

	// demand[i] = buy qty with limit >= prices[i]; supply[i] = sell qty with limit <= prices[i].
	buyAt := map[int64]int64{}
	sellAt := map[int64]int64{}
	for _, o := range buys {
		buyAt[o.Price] += o.Qty
	}
	for _, o := range sells {
		sellAt[o.Price] += o.Qty
	}
	demand := make([]int64, n)
	supply := make([]int64, n)
	var acc int64
	for i := n - 1; i >= 0; i-- {
		acc += buyAt[prices[i]]
		demand[i] = acc
	}
	acc = 0
	for i := 0; i < n; i++ {
		acc += sellAt[prices[i]]
		supply[i] = acc
	}

	var bestVol int64
	bestImb := int64(-1)
	var cands []int
	for i := 0; i < n; i++ {
		vol := min64(demand[i], supply[i])
		if vol == 0 {
			continue
		}
		imb := abs64(demand[i] - supply[i])
		switch {
		case vol > bestVol || (vol == bestVol && imb < bestImb):
			bestVol, bestImb = vol, imb
			cands = []int{i}
		case vol == bestVol && imb == bestImb:
			cands = append(cands, i)
		}
	}
	if bestVol == 0 {
		return Result{}
	}

	pick := cands[(len(cands)-1)/2]
	if refPrice > 0 {
		pick = cands[0]
		for _, c := range cands[1:] {
			if abs64(prices[c]-refPrice) < abs64(prices[pick]-refPrice) {
				pick = c
			}
		}
	}
	price := prices[pick]

	res := Result{Price: price, Volume: bestVol, Demand: demand[pick], Supply: supply[pick]}

	var eligB, eligS []*Order
	for _, o := range buys {
		if o.Price >= price {
			eligB = append(eligB, o)
		}
	}
	for _, o := range sells {
		if o.Price <= price {
			eligS = append(eligS, o)
		}
	}
	// Buyers: best (highest) limit first. Sellers: best (lowest) limit first.
	sort.Sort(byPriority{eligB, true})
	sort.Sort(byPriority{eligS, false})

	res.Fills = append(res.Fills, allocate(eligB, bestVol)...)
	res.Fills = append(res.Fills, allocate(eligS, bestVol)...)
	return res
}

// allocate fills `total` across orders already sorted by price priority
// (and by ID inside a price level).
func allocate(orders []*Order, total int64) []Fill {
	var fills []Fill
	remaining := total
	i := 0
	for i < len(orders) && remaining > 0 {
		j := i
		var level int64
		for j < len(orders) && orders[j].Price == orders[i].Price {
			level += orders[j].Qty
			j++
		}
		group := orders[i:j]
		if level <= remaining {
			for _, o := range group {
				fills = append(fills, fillOf(o, o.Qty))
			}
			remaining -= level
		} else {
			// Pro rata: floor(remaining * qty / level), leftovers to oldest.
			shares := make([]int64, len(group))
			var given int64
			for k, o := range group {
				shares[k] = mulDiv(remaining, o.Qty, level)
				given += shares[k]
			}
			left := remaining - given
			for k := 0; k < len(group) && left > 0; k++ {
				if shares[k] < group[k].Qty {
					shares[k]++
					left--
				}
			}
			for k, o := range group {
				if shares[k] > 0 {
					fills = append(fills, fillOf(o, shares[k]))
				}
			}
			remaining = 0
		}
		i = j
	}
	return fills
}

func fillOf(o *Order, qty int64) Fill {
	return Fill{OrderID: o.ID, Owner: o.Owner, Side: o.Side, Limit: o.Price, Qty: qty}
}

// mulDiv returns floor(a*b/c) for non-negative a, b and positive c with
// a*b/c < 2^63, using a 128-bit intermediate so a*b cannot overflow.
func mulDiv(a, b, c int64) int64 {
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	q, _ := bits.Div64(hi, lo, uint64(c))
	return int64(q)
}

func distinctPrices(buys, sells []*Order) []int64 {
	seen := map[int64]bool{}
	var ps []int64
	for _, set := range [][]*Order{buys, sells} {
		for _, o := range set {
			if !seen[o.Price] {
				seen[o.Price] = true
				ps = append(ps, o.Price)
			}
		}
	}
	sort.Sort(int64s(ps))
	return ps
}

type int64s []int64

func (s int64s) Len() int           { return len(s) }
func (s int64s) Less(i, j int) bool { return s[i] < s[j] }
func (s int64s) Swap(i, j int)      { s[i], s[j] = s[j], s[i] }

type byPriority struct {
	o          []*Order
	descending bool
}

func (b byPriority) Len() int      { return len(b.o) }
func (b byPriority) Swap(i, j int) { b.o[i], b.o[j] = b.o[j], b.o[i] }
func (b byPriority) Less(i, j int) bool {
	if b.o[i].Price != b.o[j].Price {
		if b.descending {
			return b.o[i].Price > b.o[j].Price
		}
		return b.o[i].Price < b.o[j].Price
	}
	return b.o[i].ID < b.o[j].ID
}

func min64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}

func abs64(a int64) int64 {
	if a < 0 {
		return -a
	}
	return a
}
