package junction

// Junction — a limit order book where every incoming order is matched against the
// best price on the other side, and the residual book is recomputed from the rows
// that are still open.
//
// A matching engine is defined by which order it treats as first, and each of the
// four choices below is reversed in a copy of this realm as an injected defect,
// with a test that must go red:
//
//   * price priority before time priority. The best buy is the highest price, and
//     only among orders at the same price does the earlier one win. An engine that
//     ranks by arrival alone lets a stale low bid sit at the top of the book while
//     a better bid waits behind it.
//   * time priority inside a price level. Between two orders at the same price the
//     earlier one fills first; breaking the tie by the larger order, or by the
//     latest arrival, is a different and unstated rule.
//   * matching runs to convergence. One fill per incoming order is not enough: an
//     order that sweeps several price levels leaves a crossed book behind, and a
//     book with a buy above a sell is a standing arbitrage that the engine claims
//     not to have.
//   * the remaining quantity is the stored quantity minus what has been filled.
//     Reporting the original quantity after a partial fill pays the same shares
//     twice and lets the book owe more than was ever offered.
//
// The book keeps no cached best bid or best ask: both are read off the live rows
// on every call, and the crossing check is the same scan, so a book that reports a
// spread can never be crossed.

import (
	"strconv"
)

// Order is one resting or partly filled instruction.
type Order struct {
	ID     int64
	Side   string // "buy" or "sell"
	Owner  string
	Price  int64
	Qty    int64
	Filled int64
	Seq    int64 // arrival order: smaller is earlier
	Live   bool
}

// Trade is one fill: the two row ids, the price it executed at, and the quantity.
type Trade struct {
	BuyID  int64
	SellID int64
	Price  int64
	Qty    int64
	Seq    int64
}

// Book is one instrument.
type Book struct {
	Pair   string
	NextID int64
	NextSeq int64
	Orders []Order
	Trades []Trade
}

var books []Book

func findB(pair string) int {
	for i := 0; i < len(books); i++ {
		if books[i].Pair == pair {
			return i
		}
	}
	return -1
}

func mustB(pair string) int {
	i := findB(pair)
	if i < 0 {
		panic("junction: no such pair: " + pair)
	}
	return i
}

func indexOf(b *Book, id int64) int {
	for j := 0; j < len(b.Orders); j++ {
		if b.Orders[j].ID == id {
			return j
		}
	}
	return -1
}

// Remaining is what is still open on an order: stored quantity minus filled.
func Remaining(b *Book, id int64) int64 {
	j := indexOf(b, id)
	if j < 0 {
		return 0
	}
	if !b.Orders[j].Live {
		return 0
	}
	return b.Orders[j].Qty - b.Orders[j].Filled
}

// bestBuy is the live buy with the highest price; among equal prices, the
// smallest arrival sequence. It returns -1 when there is none.
func bestBuy(b *Book) int {
	best := -1
	for j := 0; j < len(b.Orders); j++ {
		o := b.Orders[j]
		if !o.Live || o.Side != "buy" || Remaining(b, o.ID) <= 0 {
			continue
		}
		if best < 0 {
			best = j
			continue
		}
		c := b.Orders[best]
		if o.Price > c.Price || (o.Price == c.Price && o.Seq < c.Seq) {
			best = j
		}
	}
	return best
}

// bestSell is the live sell with the lowest price; among equal prices, the
// smallest arrival sequence.
func bestSell(b *Book) int {
	best := -1
	for j := 0; j < len(b.Orders); j++ {
		o := b.Orders[j]
		if !o.Live || o.Side != "sell" || Remaining(b, o.ID) <= 0 {
			continue
		}
		if best < 0 {
			best = j
			continue
		}
		c := b.Orders[best]
		if o.Price < c.Price || (o.Price == c.Price && o.Seq < c.Seq) {
			best = j
		}
	}
	return best
}

func isCrossed(b *Book) bool {
	bi, si := bestBuy(b), bestSell(b)
	if bi < 0 || si < 0 {
		return false
	}
	return b.Orders[bi].Price >= b.Orders[si].Price
}

// Open creates an empty book for one pair. A pair that already exists is refused
// rather than silently reset: the trades on it are history, not scratch data.
func Open(cur realm, pair string) {
	if pair == "" {
		panic("junction: empty pair")
	}
	if findB(pair) >= 0 {
		panic("junction: that pair already exists: " + pair)
	}
	books = append(books, Book{Pair: pair})
}

// Limit places an order and matches it to convergence against the other side. The
// price at which a fill executes is always the resting order's price: the incoming
// order is the one that crossed.
func Limit(cur realm, pair string, side string, price int64, qty int64) int64 {
	i := mustB(pair)
	if side != "buy" && side != "sell" {
		panic("junction: side must be buy or sell")
	}
	if price <= 0 {
		panic("junction: price must be positive")
	}
	if qty <= 0 {
		panic("junction: quantity must be positive")
	}
	b := &books[i]
	b.NextID = b.NextID + 1
	b.NextSeq = b.NextSeq + 1
	id := b.NextID
	b.Orders = append(b.Orders, Order{
		ID: id, Side: side, Owner: cur.Previous().Address().String(),
		Price: price, Qty: qty, Seq: b.NextSeq, Live: true,
	})
	match(b)
	return id
}

// match runs the book to convergence: while the best buy and the best sell cross,
// the two are filled against each other for the smaller of the two remainders.
func match(b *Book) {
	for isCrossed(b) {
		bi, si := bestBuy(b), bestSell(b)
		buy, sell := &b.Orders[bi], &b.Orders[si]
		var qty int64 = Remaining(b, buy.ID)
		if r := Remaining(b, sell.ID); r < qty {
			qty = r
		}
		buy.Filled = buy.Filled + qty
		sell.Filled = sell.Filled + qty
		b.NextSeq = b.NextSeq + 1
		b.Trades = append(b.Trades, Trade{
			BuyID: buy.ID, SellID: sell.ID, Price: sell.Price, Qty: qty, Seq: b.NextSeq,
		})
		if Remaining(b, buy.ID) == 0 {
			buy.Live = false
		}
		if Remaining(b, sell.ID) == 0 {
			sell.Live = false
		}
	}
}

// Cancel withdraws the unfilled remainder of an order. Filled quantity stays
// filled: a cancelled order is not an undone trade.
func Cancel(cur realm, pair string, id int64) {
	i := mustB(pair)
	b := &books[i]
	j := indexOf(b, id)
	if j < 0 {
		panic("junction: no such order")
	}
	if !b.Orders[j].Live {
		panic("junction: the order is not open")
	}
	if b.Orders[j].Owner != cur.Previous().Address().String() {
		panic("junction: only the owner may cancel")
	}
	b.Orders[j].Live = false
}

// ---- reads, all recomputed from the rows -----------------------------------

func BestBid(pair string) int64 {
	i := findB(pair)
	if i < 0 {
		return 0
	}
	j := bestBuy(&books[i])
	if j < 0 {
		return 0
	}
	return books[i].Orders[j].Price
}

func BestAsk(pair string) int64 {
	i := findB(pair)
	if i < 0 {
		return 0
	}
	j := bestSell(&books[i])
	if j < 0 {
		return 0
	}
	return books[i].Orders[j].Price
}

// Spread is ask minus bid, and 0 when either side is empty.
func Spread(pair string) int64 {
	bid, ask := BestBid(pair), BestAsk(pair)
	if bid == 0 || ask == 0 {
		return 0
	}
	return ask - bid
}

// Crossed reports whether the live rows contain a buy at or above a sell.
func Crossed(pair string) bool {
	i := findB(pair)
	if i < 0 {
		return false
	}
	return isCrossed(&books[i])
}

func OrderCount(pair string) int {
	i := findB(pair)
	if i < 0 {
		return 0
	}
	return len(books[i].Orders)
}

func LiveCount(pair string) int {
	i := findB(pair)
	if i < 0 {
		return 0
	}
	n := 0
	for j := 0; j < len(books[i].Orders); j++ {
		if books[i].Orders[j].Live && Remaining(&books[i], books[i].Orders[j].ID) > 0 {
			n++
		}
	}
	return n
}

func RemainingOf(pair string, id int64) int64 {
	i := findB(pair)
	if i < 0 {
		return 0
	}
	return Remaining(&books[i], id)
}

func TradeCount(pair string) int {
	i := findB(pair)
	if i < 0 {
		return 0
	}
	return len(books[i].Trades)
}

// Volume is the sum of the quantities of every fill.
func Volume(pair string) int64 {
	i := findB(pair)
	if i < 0 {
		return 0
	}
	var v int64
	for j := 0; j < len(books[i].Trades); j++ {
		v = v + books[i].Trades[j].Qty
	}
	return v
}

func BookCount() int { return len(books) }

func Exists(pair string) bool { return findB(pair) >= 0 }

func At(i int) string {
	if i < 0 || i >= len(books) {
		return ""
	}
	return books[i].Pair
}

// Render is the markdown view gnoweb shows.
func Render(path string) string {
	s := "# Junction\n\nA limit order book that matches on price then arrival and reports only recomputed reads.\n\n"
	if len(books) == 0 {
		return s + "No pairs yet.\n"
	}
	for i := 0; i < len(books); i++ {
		b := books[i]
		s += "## " + b.Pair + "\n\n"
		s += "| field | value |\n|---|---|\n"
		s += "| best bid | " + strconv.FormatInt(BestBid(b.Pair), 10) + " |\n"
		s += "| best ask | " + strconv.FormatInt(BestAsk(b.Pair), 10) + " |\n"
		s += "| spread | " + strconv.FormatInt(Spread(b.Pair), 10) + " |\n"
		s += "| crossed | " + boolStr(Crossed(b.Pair)) + " |\n"
		s += "| live orders | " + strconv.Itoa(LiveCount(b.Pair)) + " |\n"
		s += "| fills | " + strconv.Itoa(TradeCount(b.Pair)) + " |\n"
		s += "| volume | " + strconv.FormatInt(Volume(b.Pair), 10) + " |\n\n"
	}
	return s
}

func boolStr(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}
