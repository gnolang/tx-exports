package storea

import (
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

// Authorize checks an order against the storefront's current quote and the
// message-scoped payment. The storefront pays the seller with its own realm
// and then calls Record, so this package never moves coins.
func (orders Ledger) Authorize(offer OfferQuote, orderID, offerID string, expectedVersion, expectedPrice int64, caller realm) {
	if !caller.IsUserCall() || caller.Address() != offer.Buyer {
		panic("purchase requires the quoted buyer")
	}
	if len(orderID) == 0 || len(orderID) > 64 {
		panic("invalid order ID")
	}
	if _, exists := orders[offer.Buyer][orderID]; exists {
		panic("order already settled")
	}
	if offerID != offer.OfferID || expectedVersion != offer.Version || expectedPrice != offer.Amount {
		panic("quote changed")
	}
	payment := unsafe.OriginSend()
	if len(payment) != 1 || payment[0].Denom != offer.Denomination || payment[0].Amount != offer.Amount {
		panic("exact ugnot payment required")
	}
}

// Record stores the receipt after the storefront has paid the seller.
func (orders Ledger) Record(offer OfferQuote, orderID string) {
	buyerOrders := orders[offer.Buyer]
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
