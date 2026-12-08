package undercut

// Undercut — a sale whose price falls with block height, from a start price to a
// reserve the seller names, and stops there.
//
// Four choices decide whether the decline means anything, and each one is reversed
// in a copy of this realm as an injected defect, with a test that must go red:
//
//   * the decline is measured from the sale's own start height. If the reference
//     were the current height at the moment of the read, the elapsed blocks would
//     always be zero and the price would never fall: a sale that never gets cheaper
//     is a fixed-price sale with extra steps.
//   * the price stops at the floor. Without the clamp a sale left open long enough
//     sells below the reserve the seller named, and the reserve was the only
//     promise the sale made.
//   * a purchase is charged the price at the height of that purchase. Charging the
//     start price ignores the decline; letting a buyer supply the price lets them
//     take an earlier, cheaper number and apply it to a later block.
//   * a sold-out sale takes no further buyers, and what is left is recomputed from
//     the purchase rows rather than kept in a running counter that could drift.
//
// The sale moves no real coins: it is a book. A purchase records what was paid at
// which height, so the subject under test is the decline arithmetic rather than a
// coin transfer.

import (
	"strconv"

	"chain/runtime"
)

// Purchase is one taken lot.
type Purchase struct {
	Buyer string
	Qty   int64
	Paid  int64
	At    int64
}

// Sale is one declining-price sale.
type Sale struct {
	ID          string
	StartPrice  int64
	FloorPrice  int64
	Decay       int64
	Qty         int64
	StartHeight int64
	Buys        []Purchase
}

var sales []Sale

func findS(id string) int {
	for i := 0; i < len(sales); i++ {
		if sales[i].ID == id {
			return i
		}
	}
	return -1
}

func mustS(id string) int {
	i := findS(id)
	if i < 0 {
		panic("undercut: no such sale: " + id)
	}
	return i
}

// OpenSale names the terms and stamps the start height. The decline is measured
// from here, once.
func OpenSale(cur realm, id string, startPrice, floorPrice, decay, qty int64) {
	if id == "" {
		panic("undercut: empty sale id")
	}
	if findS(id) >= 0 {
		panic("undercut: that sale already exists: " + id)
	}
	if startPrice <= 0 || floorPrice <= 0 || decay < 0 || qty <= 0 {
		panic("undercut: the terms must be positive")
	}
	if floorPrice > startPrice {
		panic("undercut: the floor is above the start price")
	}
	sales = append(sales, Sale{ID: id, StartPrice: startPrice, FloorPrice: floorPrice,
		Decay: decay, Qty: qty, StartHeight: runtime.ChainHeight()})
}

// priceAt is the whole mechanism: elapsed blocks since this sale's own start,
// subtracted from the start price, clamped at the floor.
func priceAt(s *Sale, height int64) int64 {
	elapsed := height - s.StartHeight
	if elapsed < 0 {
		elapsed = 0
	}
	p := s.StartPrice - s.Decay*elapsed
	if p < s.FloorPrice {
		p = s.FloorPrice
	}
	return p
}

// Price is what the sale costs right now.
func Price(id string) int64 {
	i := findS(id)
	if i < 0 {
		return 0
	}
	return priceAt(&sales[i], runtime.ChainHeight())
}

func soldOf(s *Sale) int64 {
	var n int64
	for j := 0; j < len(s.Buys); j++ {
		n = n + s.Buys[j].Qty
	}
	return n
}

func remaining(s *Sale) int64 { return s.Qty - soldOf(s) }

// Buy takes qty at the current price. The price is read once, at this height, and
// the amount paid is recorded with the row.
func Buy(cur realm, id string, qty int64) {
	i := mustS(id)
	if qty <= 0 {
		panic("undercut: a purchase must be positive")
	}
	if qty > remaining(&sales[i]) {
		panic("undercut: more than the sale has left")
	}
	h := runtime.ChainHeight()
	cost := priceAt(&sales[i], h) * qty
	sales[i].Buys = append(sales[i].Buys, Purchase{
		Buyer: cur.Previous().Address().String(), Qty: qty, Paid: cost, At: h,
	})
}

// ---- reads, all computed from the rows -------------------------------------

func SaleCount() int { return len(sales) }

func Exists(id string) bool { return findS(id) >= 0 }

func At(i int) string {
	if i < 0 || i >= len(sales) {
		return ""
	}
	return sales[i].ID
}

func QtyOf(id string) int64 {
	i := findS(id)
	if i < 0 {
		return 0
	}
	return sales[i].Qty
}

func SoldOf(id string) int64 {
	i := findS(id)
	if i < 0 {
		return 0
	}
	return soldOf(&sales[i])
}

// Remaining is quantity minus sold, recomputed from the purchase rows.
func Remaining(id string) int64 {
	i := findS(id)
	if i < 0 {
		return 0
	}
	return remaining(&sales[i])
}

func StartPriceOf(id string) int64 {
	i := findS(id)
	if i < 0 {
		return 0
	}
	return sales[i].StartPrice
}

func FloorOf(id string) int64 {
	i := findS(id)
	if i < 0 {
		return 0
	}
	return sales[i].FloorPrice
}

func DecayOf(id string) int64 {
	i := findS(id)
	if i < 0 {
		return 0
	}
	return sales[i].Decay
}

func StartHeightOf(id string) int64 {
	i := findS(id)
	if i < 0 {
		return 0
	}
	return sales[i].StartHeight
}

func PurchaseCount(id string) int {
	i := findS(id)
	if i < 0 {
		return 0
	}
	return len(sales[i].Buys)
}

// PaidBy is the total this address has paid into the sale.
func PaidBy(id string, who string) int64 {
	i := findS(id)
	if i < 0 {
		return 0
	}
	var p int64
	for j := 0; j < len(sales[i].Buys); j++ {
		if sales[i].Buys[j].Buyer == who {
			p = p + sales[i].Buys[j].Paid
		}
	}
	return p
}

// PaidAt is what the purchase row at index k paid; the height is kept with it.
func PaidAt(id string, k int) (int64, int64, int64) {
	i := findS(id)
	if i < 0 || k < 0 || k >= len(sales[i].Buys) {
		return 0, 0, 0
	}
	b := sales[i].Buys[k]
	return b.Paid, b.At, b.Qty
}

// Render is the markdown view gnoweb shows.
func Render(path string) string {
	s := "# Undercut\n\nA sale whose price falls with block height from a start price to a floor.\n\n"
	if len(sales) == 0 {
		return s + "No sales yet.\n"
	}
	for i := 0; i < len(sales); i++ {
		v := sales[i]
		s += "## " + v.ID + "\n\n"
		s += "| field | value |\n|---|---|\n"
		s += "| start price | " + strconv.FormatInt(v.StartPrice, 10) + " |\n"
		s += "| floor | " + strconv.FormatInt(v.FloorPrice, 10) + " |\n"
		s += "| decay per block | " + strconv.FormatInt(v.Decay, 10) + " |\n"
		s += "| started at height | " + strconv.FormatInt(v.StartHeight, 10) + " |\n"
		s += "| price now | " + strconv.FormatInt(priceAt(&v, runtime.ChainHeight()), 10) + " |\n"
		s += "| sold | " + strconv.FormatInt(soldOf(&v), 10) + " of " +
			strconv.FormatInt(v.Qty, 10) + " |\n\n"
		for j := 0; j < len(v.Buys); j++ {
			b := v.Buys[j]
			s += "- " + b.Buyer + " took " + strconv.FormatInt(b.Qty, 10) +
				" for " + strconv.FormatInt(b.Paid, 10) + " at height " +
				strconv.FormatInt(b.At, 10) + "\n"
		}
		s += "\n"
	}
	return s
}
