// Package tavernmarket is the Tavern Marketplace realm: a fixed-price
// market board for the Gnome Tavern. Sellers post items at a fixed price
// in ugnot; buyers pay by attaching coins to a Buy call; the realm
// verifies the payment, settles to the seller in the same transaction,
// and marks the listing sold. The realm's Render page is the shopfront.
//
// Security follows the official Gno guidance
// (docs/resources/gno-security-guide.md, docs/resources/effective-gno.md
// §"Verifying inbound Coin payments") and the canonical payment pattern
// of the official disperse and atomicswap examples.
package tavernmarket

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Listing lifecycle: Open -> Sold (via Buy) or Open -> Cancelled (via
// Cancel). Listings are never deleted, so the sold board doubles as a
// permanent public audit trail of every trade.
type ListingStatus int

const (
	StatusOpen ListingStatus = iota
	StatusSold
	StatusCancelled
)

// Listing is declared in this realm package (never in a shared /p/
// package), per security guide §8. Only plain data is stored — address
// values, strings, int64s — never a stored `realm` value (§5.7).
type Listing struct {
	ID          int64
	Seller      address
	Title       string
	Description string
	PriceUgnot  int64 // integer ugnot only (1 GNOT = 1_000_000 ugnot); no floats anywhere
	Status      ListingStatus
	Buyer       address // zero address until sold
	CreatedAt   time.Time
	// CreatedHeight / SoldHeight: the v1.8.0 stdlib exposes no
	// block-height accessor to realms (checked chain/ and std/), so
	// these stay 0 in v1 and ordering relies on the sequential ID —
	// the fallback the design doc specifies.
	CreatedHeight int64
	SoldHeight    int64
}

const (
	maxTitleLen       = 80
	maxDescriptionLen = 512
	ugnotDenom        = "ugnot"
)

var (
	// listings maps strconv.Itoa(id) -> *Listing; same storage pattern
	// as examples/gno.land/r/demo/defi/atomicswap.
	listings avl.Tree
	nextID   int64 // sequential counter; IDs are never reused
)

// List creates a new open listing and returns its ID. The seller is the
// transaction caller — identity is derived from the realm context,
// never from a parameter (security guide §5.6: an `address` parameter
// would be attacker-controlled).
func List(cur realm, title string, description string, priceUgnot int64) int64 {
	if title == "" {
		panic("title must not be empty")
	}
	if len(title) > maxTitleLen {
		panic("title too long")
	}
	if description == "" {
		panic("description must not be empty")
	}
	if len(description) > maxDescriptionLen {
		panic("description too long")
	}
	if priceUgnot <= 0 {
		panic("price must be positive")
	}

	id := nextID
	nextID++
	listings.Set(strconv.Itoa(int(id)), &Listing{
		ID:          id,
		Seller:      cur.Previous().Address(),
		Title:       title,
		Description: description,
		PriceUgnot:  priceUgnot,
		Status:      StatusOpen,
		CreatedAt:   time.Now(),
	})
	return id
}

// Buy purchases an open listing. The buyer must attach the listing
// price (or more; excess is refunded in the same transaction) as coins
// sent with the call:
//
//	gnokey maketx call -pkgpath ... -func Buy -args <id> -send <price>ugnot ...
//
// Payment verification is the canonical recipe of effective-gno.md:
// unsafe.OriginSend() describes the *original transaction's* coin
// envelope, which only matches coins actually received by this realm
// when the caller is a pure EOA — hence the IsUserCall() guard below.
// The two checks are a load-bearing pair; removing either reopens the
// phantom-payment bypass.
func Buy(cur realm, id int64) {
	// 1. Caller guard: direct end-user calls only. An intermediate
	// code realm or a `maketx run` ephemeral realm could consume the
	// origin-send envelope before crossing into this realm.
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	buyer := cur.Previous().Address()
	realmAddr := cur.Address()

	listing := mustGetListing(id)
	if listing.Status != StatusOpen {
		panic("listing is not open")
	}

	// 2. Read the envelope: exact denom set, amount >= price.
	sent := unsafe.OriginSend()
	for _, coin := range sent {
		if coin.Denom != ugnotDenom {
			panic("unexpected denom sent: " + coin.Denom)
		}
	}
	sentUgnot := sent.AmountOf(ugnotDenom)
	if sentUgnot < listing.PriceUgnot {
		panic("insufficient payment")
	}

	// 3. Balance cross-check (belt and braces, from disperse): the
	// coins must actually be sitting at this realm's address.
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if banker_.GetCoin(realmAddr, ugnotDenom) < listing.PriceUgnot {
		panic("payment not received by realm")
	}

	// 4. State first, money second (checks-effects-interactions):
	// flip to Sold and persist before any coin movement. Gno
	// transactions are atomic, so a panic in the sends below un-marks
	// the sale — a listing can never end up sold-but-unpaid.
	listing.Status = StatusSold
	listing.Buyer = buyer
	listings.Set(strconv.Itoa(int(listing.ID)), listing)

	// 5. Settle: exactly the stored price to the seller.
	price := chain.NewCoins(chain.NewCoin(ugnotDenom, listing.PriceUgnot))
	banker_.SendCoins(realmAddr, listing.Seller, price)

	// 6. Refund excess to the buyer in the same transaction (the
	// leftover-refund pattern of disperse).
	if excess := sentUgnot - listing.PriceUgnot; excess > 0 {
		refund := chain.NewCoins(chain.NewCoin(ugnotDenom, excess))
		banker_.SendCoins(realmAddr, buyer, refund)
	}
}

// Cancel cancels an open listing. Seller only; identity comes from the
// realm context, never from a parameter. No coins are involved — v1
// escrows nothing, so there is nothing to refund.
func Cancel(cur realm, id int64) {
	listing := mustGetListing(id)
	if listing.Status != StatusOpen {
		panic("listing is not open")
	}
	if cur.Previous().Address() != listing.Seller {
		panic("only the seller can cancel this listing")
	}
	listing.Status = StatusCancelled
	listings.Set(strconv.Itoa(int(listing.ID)), listing)
}

// mustGetListing loads a listing by ID or panics. The returned pointer
// is used only inside this package; no exported function returns a
// pointer into realm state (security guide §5.1).
func mustGetListing(id int64) *Listing {
	v := listings.Get(strconv.Itoa(int(id)))
	if v == nil {
		panic("unknown listing ID")
	}
	return v.(*Listing)
}

// getListing is mustGetListing for read paths (Render), where a
// missing ID yields nil instead of a panic.
func getListing(id int64) *Listing {
	v := listings.Get(strconv.Itoa(int(id)))
	if v == nil {
		return nil
	}
	return v.(*Listing)
}
