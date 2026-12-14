// Package market is where players buy and sell cars for credits.
//
//   - List / Delist: an owner puts a transferable car up for sale at a price,
//     or takes it back.
//   - Buy: credits go from buyer to seller and the car from seller to buyer in
//     the same transaction. If any step fails, the transaction is cancelled
//     and nothing changes.
//   - BuyNew: buy a brand-new car of a model from the city; the price goes to
//     the city treasury.
//
// Buy and BuyNew take the price the player saw. If the price changed since
// (relisted or re-priced), the purchase is refused instead of charging more.
//
// A listing may ask at most a few times the city price of the car's model
// (MaxPrice), so a cheap car cannot be "sold" for a fortune.
//
// Identity comes from cur.Previous() and must be a direct wallet call.
package market

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	cfg "gno.land/p/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/citycfg"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/cars"
	"gno.land/r/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/city"
	"gno.land/r/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/credits"
)

// listing is one car for sale. Declared in this realm, never returned.
type listing struct {
	carID    string
	seller   address
	price    int64
	listedAt int64
	seq      int64 // order key, for newest-first paging
}

var (
	listings avl.Tree // carId -> *listing
	byNewest avl.Tree // zero-padded seq -> carId
	nextSeq  int64    = 1

	// Recent sales: a fixed-size ring.
	sales     [cfg.RecentEvents]string
	saleNext  int
	saleCount int
	totalSold int64
)

// ---------------------------------------------------------------------------
// Writes (player-signed)

// List puts carId up for sale at price credits. The caller must own the car,
// be registered, and the car must be transferable (starter cars are not). The
// price must be between 1 and MaxPrice of the car's model at this moment.
func List(cur realm, carId string, price int64) {
	caller := requireRegisteredUser(cur)
	owner, _, _, _, transferable, listed := cars.Info(carId)
	if owner != caller {
		panic("ERR_NOT_OWNER: you do not own car " + carId)
	}
	if !transferable {
		panic("ERR_NOT_TRANSFERABLE: car " + carId + " cannot be sold")
	}
	if listed || listings.Has(carId) {
		panic("ERR_LISTED: car " + carId + " is already listed")
	}
	model := cars.ModelOf(carId)
	if max := MaxPrice(model); price < cfg.MinPrice || price > max {
		panic("ERR_PRICE: the price of a " + model + " must be between 1 and " + strconv.FormatInt(max, 10))
	}
	cars.SetListed(cross(cur), carId, true)
	l := &listing{carID: carId, seller: caller, price: price, listedAt: now(), seq: nextSeq}
	nextSeq++
	listings.Set(carId, l)
	byNewest.Set(seqKey(l.seq), carId)
}

// Delist takes carId off the market. Only the seller may delist.
func Delist(cur realm, carId string) {
	caller := requireUser(cur)
	l := mustListing(carId)
	if l.seller != caller {
		panic("ERR_NOT_OWNER: only the seller can delist car " + carId)
	}
	removeListing(l)
	cars.SetListed(cross(cur), carId, false)
}

// Buy purchases a listed car at exactly `price` (the price the buyer saw).
// Credits move buyer -> seller and the car seller -> buyer, atomically.
func Buy(cur realm, carId string, price int64) {
	buyer := requireRegisteredUser(cur)
	l := mustListing(carId)
	if l.seller == buyer {
		panic("ERR_SELF_BUY: you cannot buy your own car")
	}
	if l.price != price {
		panic("ERR_PRICE_CHANGED: the price is now " + strconv.FormatInt(l.price, 10))
	}
	seller := l.seller
	removeListing(l)
	// Both calls panic on failure (ERR_FUNDS, ERR_NOT_OWNER, ...), which
	// cancels the whole transaction, including the removal above.
	credits.Move(cross(cur), buyer, seller, price)
	cars.Transfer(cross(cur), seller, buyer, carId)
	totalSold++
	logSale(city.NameOf(buyer) + " bought car #" + carId + " from " + city.NameOf(seller) + " for " + strconv.FormatInt(price, 10))
}

// BuyNew buys a brand-new car of modelId from the city at exactly `price`
// (the model's current price). The credits go to the city treasury.
// Returns the new car id.
func BuyNew(cur realm, modelId string, price int64) string {
	buyer := requireRegisteredUser(cur)
	current := cars.ModelPrice(modelId) // ERR_NOT_FOUND for an unknown model
	if current != price {
		panic("ERR_PRICE_CHANGED: the price is now " + strconv.FormatInt(current, 10))
	}
	credits.Move(cross(cur), buyer, credits.Treasury(), price)
	id := cars.MintNew(cross(cur), buyer, modelId)
	totalSold++
	logSale(city.NameOf(buyer) + " bought a new " + modelId + " (car #" + id + ") for " + strconv.FormatInt(price, 10))
	return id
}

// ---------------------------------------------------------------------------
// Reads (anyone)

// MaxPrice returns the highest price a player may ask for a car of modelId: a
// multiple of the model's current city price, so it follows price changes.
func MaxPrice(modelId string) int64 {
	p := cars.ModelPrice(modelId) * cfg.MaxListMultiple
	if p > cfg.MaxListPrice {
		return cfg.MaxListPrice
	}
	return p
}

// Listing returns one listing as JSON, or panics with ERR_NOT_FOUND.
func Listing(carId string) string { return listingJSON(mustListing(carId)) }

// IsListed reports whether carId is for sale.
func IsListed(carId string) bool { return listings.Has(carId) }

// ListingCount returns how many cars are for sale.
func ListingCount() int { return listings.Size() }

// Listings returns up to `limit` listings (max 50), newest first, skipping
// the first `offset`. JSON array.
func Listings(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > cfg.MaxListingsPage {
		limit = cfg.MaxListingsPage
	}
	parts := []string{}
	byNewest.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		parts = append(parts, listingJSON(mustListing(v.(string))))
		return false
	})
	return "[" + strings.Join(parts, ",") + "]"
}

// ---------------------------------------------------------------------------
// Internal

func now() int64 { return time.Now().Unix() }

func requireUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("ERR_NOT_USER: must be called directly from a wallet")
	}
	if len(unsafe.OriginSend()) > 0 {
		// GNOT attached to a call would be stuck in this realm forever.
		panic("ERR_COINS: do not attach coins to this call")
	}
	return prev.Address()
}

func requireRegisteredUser(cur realm) address {
	addr := requireUser(cur)
	if !city.IsRegistered(addr) {
		panic("ERR_NOT_REGISTERED: register in the city first")
	}
	return addr
}

func mustListing(carId string) *listing {
	v := listings.Get(carId)
	if v == nil {
		panic("ERR_NOT_FOUND: car " + carId + " is not listed")
	}
	return v.(*listing)
}

func removeListing(l *listing) {
	listings.Remove(l.carID)
	byNewest.Remove(seqKey(l.seq))
}

func seqKey(seq int64) string {
	s := strconv.FormatInt(seq, 10)
	return strings.Repeat("0", 12-len(s)) + s
}

func logSale(msg string) {
	sales[saleNext] = strconv.FormatInt(now(), 10) + " " + msg
	saleNext = (saleNext + 1) % cfg.RecentEvents
	if saleCount < cfg.RecentEvents {
		saleCount++
	}
}

func listingJSON(l *listing) string {
	return "{" +
		strconv.Quote("carId") + ":" + strconv.Quote(l.carID) + "," +
		strconv.Quote("seller") + ":" + strconv.Quote(l.seller.String()) + "," +
		strconv.Quote("sellerName") + ":" + strconv.Quote(city.NameOf(l.seller)) + "," +
		strconv.Quote("price") + ":" + strconv.FormatInt(l.price, 10) + "," +
		strconv.Quote("listedAt") + ":" + strconv.FormatInt(l.listedAt, 10) + "," +
		`"car":` + cars.Car(l.carID) +
		"}"
}

// ---------------------------------------------------------------------------
// gnoweb dashboard

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Car Market\n\n")
	b.WriteString("Cars for sale: " + strconv.Itoa(listings.Size()) +
		" · Sales so far: " + strconv.FormatInt(totalSold, 10) + "\n\n")
	if listings.Size() > 0 {
		b.WriteString("| Car | Body | Tier | Seller | Price |\n|---|---|---|---|---|\n")
		byNewest.ReverseIterateByOffset(0, cfg.MaxListingsPage, func(_ string, v any) bool {
			l := mustListing(v.(string))
			_, body, _, tier, _, _ := cars.Info(l.carID)
			// Names are validated by the city realm (a-z, 0-9, _).
			b.WriteString("| #" + l.carID + " | " + body + " | " + tier + " | " + city.NameOf(l.seller) +
				" | " + strconv.FormatInt(l.price, 10) + " |\n")
			return false
		})
		b.WriteString("\n")
	}
	b.WriteString("## Recent sales\n\n")
	if saleCount == 0 {
		b.WriteString("None yet.\n")
	}
	for i := 1; i <= saleCount; i++ {
		idx := (saleNext - i + cfg.RecentEvents) % cfg.RecentEvents
		b.WriteString("- " + sales[idx] + "\n")
	}
	return b.String()
}
