package storea

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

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
	offer := Offer(buyer)
	orders.Authorize(offer, orderID, offerID, expectedVersion, expectedPrice, cur.Previous().Address())
	payment := chain.NewCoins(chain.NewCoin(offer.Denomination, offer.Amount))
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), offer.Seller, payment)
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
