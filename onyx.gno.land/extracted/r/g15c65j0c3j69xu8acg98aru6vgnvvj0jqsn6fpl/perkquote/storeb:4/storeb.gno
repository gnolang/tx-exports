package storeb

import (
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/r/g10gpvd3syc6mxcw5ms4v5nj0tw06juw633c7vwz/perkquote/issuer"
)

var (
	merchant              = unsafe.OriginCaller()
	version         int64 = 1
	standardPrice   int64 = 90_000_000
	crossgradePrice int64 = 45_000_000
	orders                = make(Ledger)
)

func Merchant() address {
	return merchant
}

func OfferVersion() int64 {
	return version
}

// Quote returns the price of the demo audio edition in ugnot.
func Quote(buyer address) int64 {
	return priceFor(issuer.Active(buyer))
}

func priceFor(eligible bool) int64 {
	if eligible {
		return crossgradePrice
	}
	return standardPrice
}

func SetPrices(cur realm, standard, crossgrade int64) {
	caller := cur.Previous()
	if !caller.IsUserCall() || caller.Address() != merchant {
		panic("store administrator required")
	}
	if crossgrade <= 0 || standard < crossgrade {
		panic("invalid store prices")
	}
	standardPrice = standard
	crossgradePrice = crossgrade
	version++
}

func Offer(buyer address) OfferQuote {
	eligible := issuer.Active(buyer)
	return NewOffer(buyer, merchant, version, priceFor(eligible), eligible)
}

func Buy(cur realm, buyer address, orderID, offerID string, expectedVersion, expectedPrice int64) {
	runtime.AssertOriginCall()
	offer := Offer(buyer)
	orders.Authorize(offer, orderID, offerID, expectedVersion, expectedPrice, cur.Previous().Address())
	banker.NewBanker(banker.BankerTypeOriginSend, cur).SendCoins(cur.Address(), offer.Seller, unsafe.OriginSend())
	orders.Record(offer, orderID)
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
