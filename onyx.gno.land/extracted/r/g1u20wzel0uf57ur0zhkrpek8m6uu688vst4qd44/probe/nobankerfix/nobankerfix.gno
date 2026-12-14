package nobankerfix

import (
	"chain/runtime/unsafe"
	"strconv"
)

type OfferQuote struct {
	Buyer   address
	Seller  address
	OfferID string
	Version int64
	Amount  int64
}

type PurchaseReceipt struct {
	OrderID string
	OfferQuote
}

type Ledger map[address]map[string]PurchaseReceipt

var (
	merchant = unsafe.OriginCaller()
	orders   = make(Ledger)
)

func (quote OfferQuote) QuoteFields() (string, string, string, string, string) {
	return quote.Buyer.String(), quote.Seller.String(), quote.OfferID,
		strconv.FormatInt(quote.Version, 10), strconv.FormatInt(quote.Amount, 10)
}

func settle(orders Ledger, offer OfferQuote, orderID string, current realm) {
	caller := current.Previous()
	if !caller.IsUserCall() || caller.Address() != offer.Buyer {
		panic("purchase requires the quoted buyer")
	}
	buyerOrders := orders[offer.Buyer]
	if buyerOrders == nil {
		buyerOrders = make(map[string]PurchaseReceipt)
		orders[offer.Buyer] = buyerOrders
	}
	buyerOrders[orderID] = PurchaseReceipt{OrderID: orderID, OfferQuote: offer}
}

func Buy(cur realm, orderID string) {
	buyer := cur.Previous().Address()
	settle(orders, OfferQuote{Buyer: buyer, Seller: merchant, OfferID: "probe", Version: 1, Amount: 1}, orderID, cur)
}

func Count(buyer address) int {
	return len(orders[buyer])
}
