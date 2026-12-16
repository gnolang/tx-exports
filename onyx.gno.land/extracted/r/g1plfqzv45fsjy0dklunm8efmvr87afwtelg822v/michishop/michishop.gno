// Package michishop is the second-hand shop of Michi Hack, and its wardrobe.
//
// A cat on sale never leaves its owner's wallet: the shop only has permission
// to hand it over when somebody pays. It keeps no cats and no money.
package michishop

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1plfqzv45fsjy0dklunm8efmvr87afwtelg822v/michihack"
)

const (
	denom    = "ugnot"
	minPrice = int64(10_000)            // 0.01 GNOT
	maxPrice = int64(1_000_000_000_000) // a million GNOT

	// Offers expire, so an old price doesn't come back to life if the cat
	// returns to its owner much later.
	lifetime = int64(30 * 24 * 3600)
)

type offer struct {
	catID  int
	seller address
	price  int64
	ends   int64
	seen   string // fingerprint of the cat the day it went on sale
}

var (
	offers = avl.NewTree() // padded cat id -> *offer
	skins  = avl.NewTree() // wallet -> cat id
)

// Sell puts a cat on sale, or changes its price. First give the shop
// permission: michihack.Approve(shop address, cat id).
func Sell(cur realm, catID int, price int64) {
	seller := mustUser(cur.Previous().Address(), cur.Previous().IsUserCall())
	noCoins()
	if price < minPrice || price > maxPrice {
		panic("the price must be between 0.01 and 1000000 GNOT")
	}
	mustOwn(seller, catID)
	if michihack.IsLocked(catID) {
		panic("this cat can't move yet")
	}
	if !michihack.CanMove(cur.Address(), catID) {
		panic("give the shop permission first")
	}
	if SkinOf(seller) == catID {
		skins.Remove(seller.String()) // in the window, not on you
	}
	offers.Set(key(catID), &offer{catID: catID, seller: seller, price: price, ends: time.Now().Unix() + lifetime, seen: fingerprint(catID)})
	chain.Emit("OnSale", "cat", strconv.Itoa(catID), "seller", seller.String(), "price", strconv.FormatInt(price, 10))
}

// Cancel takes an offer away. Its seller can always do it; anyone can, once
// the offer is no longer good.
func Cancel(cur realm, catID int) {
	who := mustUser(cur.Previous().Address(), cur.Previous().IsUserCall())
	noCoins()
	o := mustOffer(catID)
	if who != o.seller && o.good(cur.Address()) {
		panic("this offer belongs to someone else")
	}
	offers.Remove(key(catID))
}

// Buy pays the exact price and takes the cat home. Asking for the exact price
// protects buyers from a seller who raises it at the last second.
func Buy(cur realm, catID int) {
	buyer := mustUser(cur.Previous().Address(), cur.Previous().IsUserCall())
	o := mustOffer(catID)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != o.price {
		panic("send exactly " + strconv.FormatInt(o.price, 10) + denom)
	}
	if buyer == o.seller {
		panic("this cat is already yours")
	}
	if !o.good(cur.Address()) {
		panic("this offer is no longer good")
	}
	offers.Remove(key(catID))
	michihack.TransferFrom(cross(cur), o.seller, buyer, catID)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), o.seller, chain.Coins{chain.NewCoin(denom, o.price)})
	chain.Emit("Sold", "cat", strconv.Itoa(catID), "seller", o.seller.String(), "buyer", buyer.String(), "price", strconv.FormatInt(o.price, 10))
}

// good tells whether a purchase would work right now.
func (o *offer) good(shop address) bool {
	return time.Now().Unix() < o.ends && michihack.OwnerOf(o.catID) == o.seller &&
		!michihack.IsLocked(o.catID) && michihack.CanMove(shop, o.catID) &&
		fingerprint(o.catID) == o.seen
}

// fingerprint changes whenever the cat does: it enters a project, votes, wins,
// its money is claimed or it changes hands. An offer is only good for the cat
// as it was, so nobody gets a king for the price of a ticket, nor a ticket
// emptied a second before the sale.
func fingerprint(catID int) string {
	sum := sha256.Sum256([]byte(michihack.GetCat(catID)))
	return string(sum[:])
}

// Wear dresses a wallet as one of its cats. -1 takes the skin off. It's looks
// only: votes and prizes don't notice. A cat on sale can't be worn.
func Wear(cur realm, catID int) {
	who := mustUser(cur.Previous().Address(), cur.Previous().IsUserCall())
	noCoins()
	if catID < 0 {
		skins.Remove(who.String())
		return
	}
	mustOwn(who, catID)
	if v := offers.Get(key(catID)); v != nil && v.(*offer).good(cur.Address()) {
		panic("take this cat off the shop first")
	}
	skins.Set(who.String(), catID)
}

// SkinOf returns the cat a wallet wears, or -1. Selling the cat takes it off.
func SkinOf(who address) int {
	if v := skins.Get(who.String()); v != nil && michihack.OwnerOf(v.(int)) == who {
		return v.(int)
	}
	return -1
}

// mustUser returns the caller if it is a wallet calling directly.
func mustUser(who address, user bool) address {
	if !user {
		panic("call this directly from a wallet")
	}
	return who
}

func noCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic("this doesn't take coins")
	}
}

func mustOwn(who address, catID int) {
	if michihack.OwnerOf(catID) != who {
		panic("this cat belongs to someone else")
	}
}

func mustOffer(catID int) *offer {
	v := offers.Get(key(catID))
	if v == nil {
		panic("this cat is not on sale")
	}
	return v.(*offer)
}

func key(catID int) string {
	s := strconv.Itoa(catID)
	if len(s) >= 7 {
		return s
	}
	return "0000000"[len(s):] + s
}
