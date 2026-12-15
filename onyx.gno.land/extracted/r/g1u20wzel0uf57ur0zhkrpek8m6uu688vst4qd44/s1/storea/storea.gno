package storea

import (
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

const (
	OfferID      = "demo-audio-standard"
	Edition      = "standard"
	RightsID     = "studio-use"
	Denomination = "ugnot"
)

type OfferQuote struct {
	Buyer        address
	Seller       address
	OfferID      string
	Edition      string
	RightsID     string
	Version      int64
	Amount       int64
	Denomination string
	Crossgrade   bool
}

type PurchaseReceipt struct {
	OrderID string
	OfferQuote
}

// Each storefront owns its ledger. An order ID is unique within that store and buyer.
type Ledger map[address]map[string]PurchaseReceipt

func NewOffer(buyer, seller address, version, amount int64, crossgrade bool) OfferQuote {
	return OfferQuote{
		Buyer:        buyer,
		Seller:       seller,
		OfferID:      OfferID,
		Edition:      Edition,
		RightsID:     RightsID,
		Version:      version,
		Amount:       amount,
		Denomination: Denomination,
		Crossgrade:   crossgrade,
	}
}

// QuoteFields exposes scalar values for clients using vm/qeval_json.
func (quote OfferQuote) QuoteFields() (string, string, string, string, string, string, string, string, string) {
	return quote.Buyer.String(), quote.Seller.String(), quote.OfferID, quote.Edition,
		quote.RightsID, quote.Denomination, strconv.FormatInt(quote.Version, 10),
		strconv.FormatInt(quote.Amount, 10), strconv.FormatBool(quote.Crossgrade)
}

// Settle uses the storefront's message-scoped payment after its direct-call check.
// It is a function rather than a Ledger method because the Onyx package
// approver does not enable packages whose methods take a realm parameter.
func Settle(orders Ledger, offer OfferQuote, orderID, offerID string, expectedVersion, expectedPrice int64, current realm) {
	if !current.IsCurrent() {
		panic("storefront realm required")
	}
	caller := current.Previous()
	if !caller.IsUserCall() || caller.Address() != offer.Buyer {
		panic("purchase requires the quoted buyer")
	}
	if len(orderID) == 0 || len(orderID) > 64 {
		panic("invalid order ID")
	}
	buyerOrders := orders[offer.Buyer]
	if _, exists := buyerOrders[orderID]; exists {
		panic("order already settled")
	}
	if offerID != offer.OfferID || expectedVersion != offer.Version || expectedPrice != offer.Amount {
		panic("quote changed")
	}
	payment := unsafe.OriginSend()
	if len(payment) != 1 || payment[0].Denom != offer.Denomination || payment[0].Amount != offer.Amount {
		panic("exact ugnot payment required")
	}

	banker.NewBanker(banker.BankerTypeOriginSend, current).SendCoins(current.Address(), offer.Seller, payment)
	if buyerOrders == nil {
		buyerOrders = make(map[string]PurchaseReceipt)
		orders[offer.Buyer] = buyerOrders
	}
	buyerOrders[orderID] = PurchaseReceipt{OrderID: orderID, OfferQuote: offer}
}

func (orders Ledger) Receipt(buyer address, orderID string) (PurchaseReceipt, bool) {
	receipt, exists := orders[buyer][orderID]
	return receipt, exists
}

func (orders Ledger) HasLicense(buyer address) bool {
	return len(orders[buyer]) > 0
}

var (
	merchant       = unsafe.OriginCaller()
	version  int64 = 1
	price    int64 = 65_000_000
	orders         = make(Ledger)
)

func Merchant() address {
	return merchant
}

func Quote(buyer address) int64 {
	return price
}

func OfferVersion() int64 {
	return version
}

func Offer(buyer address) OfferQuote {
	return NewOffer(buyer, merchant, version, Quote(buyer), false)
}

func SetPrice(cur realm, amount int64) {
	caller := cur.Previous()
	if !caller.IsUserCall() || caller.Address() != merchant {
		panic("store administrator required")
	}
	if amount <= 0 {
		panic("invalid store price")
	}
	price = amount
	version++
}

func Buy(cur realm, buyer address, orderID, offerID string, expectedVersion, expectedPrice int64) {
	runtime.AssertOriginCall()
	Settle(orders, Offer(buyer), orderID, offerID, expectedVersion, expectedPrice, cur)
}

func Receipt(buyer address, orderID string) (PurchaseReceipt, bool) {
	return orders.Receipt(buyer, orderID)
}

func HasLicense(buyer address) bool {
	return orders.HasLicense(buyer)
}

func OpenStudio(cur realm) string {
	caller := cur.Previous()
	if !caller.IsUserCall() || !HasLicense(caller.Address()) {
		panic("studio license required")
	}
	return "Studio unlocked"
}
