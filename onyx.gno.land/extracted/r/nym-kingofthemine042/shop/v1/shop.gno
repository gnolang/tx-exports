// Package shop sells the premium items of King of the Mine:
// skins of the Lava Forge and Frost Cave collections, the Founder pack,
// emotes, and No ads, which removes the ad break between matches. Nothing
// sold here changes a match.
//
// Items cost diamonds, the premium currency. Diamonds come
// in packs with a price in US cents, the bigger the cheaper per diamond; a
// pack's price in GNOT is that price at the rate the admin sets. Diamonds can
// only be spent here: they cannot be sent, sold or turned back into GNOT.
//
// Two ways in. A wallet buys a pack in GNOT with BuyDiamonds, and an item
// with Buy. A player without a wallet goes through the game server's payment
// page (a demo during the test): the server calls GrantDiamonds with the
// number of the payment, which can be used only once, and BuyFor when the
// player picks an item. Wearing an item is chosen on the game server, without
// a transaction. The GNOT received stays here, in the treasury, until the
// admin withdraws it.
//
// The state is kept small, since every byte of it is paid for: the
// catalogue and the packs are two short lists, what an owner has is one
// number with a bit per item of the list, their diamonds another number, and
// of the payments only the last number is kept.
package shop

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nym-kingofthemine042/codec/v1"
	"gno.land/p/nym-kingofthemine042/packed/v1"
	"gno.land/r/nym-kingofthemine042/players"
)

const (
	// DefaultRate is the price of one dollar in ugnot until the admin sets
	// it: 15 GNOT, about one dollar in November 2026.
	DefaultRate int64 = 15_000_000
	// MinDiamonds is the least a collection costs, even with one item missing.
	MinDiamonds int64 = 100
	// MaxDiamonds bounds the price of an item, and what a pack gives.
	MaxDiamonds int64 = 100_000
	// MaxCents bounds the price of a pack: 100 dollars.
	MaxCents int64 = 10_000
	// MaxItems bounds the catalogue: an owner's items are the bits of one
	// uint64. A later version of the shop can hold more.
	MaxItems = 64
	// MaxPacks bounds the packs of diamonds.
	MaxPacks = 8
	// MaxContents bounds the items of a collection.
	MaxContents = 16
)

type item struct {
	id       string
	diamonds int64  // the price in diamonds; 0 when not for sale
	contents uint64 // the items a collection gives, one bit per item of the catalogue; 0 for a single item
}

type pack struct {
	id       string
	diamonds int64 // what the pack gives
	cents    int64 // its price in US cents; 0 when not for sale
}

var (
	admin        address // the deployer, until they hand the shop over
	pendingAdmin address // the admin ProposeAdmin named, until they accept
	rate         = DefaultRate

	items       []item     // the catalogue, in the order the admin added it; an item's bit is its place
	packs       []pack     // the packs of diamonds, in the order the admin added them
	owned       packed.Map // owner key (see ownersOf) → the bits of the items owned, in decimal; packed, an owner costs ~40 bytes
	balances    packed.Map // owner key → the diamonds they have, in decimal
	lastPayment int64      // the number of the last payment that gave something
)

func init(cur realm) {
	admin = cur.Previous().Address()
}

// BuyDiamonds buys a pack of diamonds with the exact price in ugnot sent
// along. It must be called directly by a wallet.
func BuyDiamonds(cur realm, id string) {
	prev := cur.Previous()
	// The pair that makes a payment safe: a direct call from a wallet, so the
	// coins of the transaction did reach this realm, then their amount.
	if !prev.IsUserCall() {
		panic("shop: BuyDiamonds must be called directly by a wallet")
	}
	buyer := prev.Address()
	offer := mustPack(id)
	if offer.cents == 0 {
		panic("shop: this pack is not for sale")
	}
	price := ugnotOf(offer.cents)
	// In Gno v1.8.0 OriginSend lives only in chain/runtime/unsafe, which
	// tlin's rule, aimed at unsafe.PreviousRealm, flags as a whole.
	//nolint:unsafe-previous-realm
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf("ugnot") != price {
		panic("shop: send exactly " + strconv.FormatInt(price, 10) + "ugnot")
	}
	credit(ownersOf(buyer), offer.diamonds)
	chain.Emit(
		"DiamondsBought",
		"pack", id,
		"buyer", buyer.String(),
		"diamonds", strconv.FormatInt(offer.diamonds, 10),
		"ugnot", strconv.FormatInt(price, 10),
	)
}

// GrantDiamonds gives the diamonds of a pack to addr after a payment outside
// the chain: the demo payment page during the test, a card later. payment is
// the number the game server gave that payment: each number is larger than
// the last one that gave something, so the same payment cannot give twice.
// The number says nothing about the payment; the server keeps what it stands
// for. Only the game server's key can call it.
func GrantDiamonds(cur realm, addr address, id string, payment int64) {
	assertServer(cur)
	if !addr.IsValid() {
		panic("shop: invalid address")
	}
	// Only the last number is kept, so a number at or below it is
	// refused for good: a replay, or a grant that arrives after a later one.
	// The second cannot happen. The game server numbers a payment and queues
	// its grant in one step, and sends the grants of its key one transaction
	// at a time, each after the block of the one before (TxQueue,
	// broadcast_tx_commit); the chain then runs a key's transactions in the
	// order of its sequence numbers. A grant that fails is not sent again
	// under its number: the player sees the refusal, and the next payment
	// takes the next number, leaving a gap.
	if payment <= lastPayment {
		panic("shop: this payment was already used")
	}
	offer := mustPack(id)
	if offer.cents == 0 {
		panic("shop: this pack is not for sale")
	}
	lastPayment = payment
	credit(ownersOf(addr), offer.diamonds)
	chain.Emit(
		"DiamondsGranted",
		"pack", id,
		"to", addr.String(),
		"diamonds", strconv.FormatInt(offer.diamonds, 10),
		"payment", strconv.FormatInt(payment, 10),
	)
}

// Buy buys an item, or what is missing of a collection, with the caller's
// diamonds.
func Buy(cur realm, id string) {
	spend(cur.Previous().Address(), id)
}

// BuyFor buys an item for addr with addr's diamonds, when the player asked
// the game server: a player without a wallet signs no transaction. Only the
// game server's key can call it.
func BuyFor(cur realm, addr address, id string) {
	assertServer(cur)
	if !addr.IsValid() {
		panic("shop: invalid address")
	}
	spend(addr, id)
}

// spend buys item id for buyer with their diamonds.
func spend(buyer address, id string) {
	index := mustItem(id)
	keys := ownersOf(buyer)
	price := mustQuote(ownedBits(keys), index)
	have := balanceOf(keys)
	if have < price {
		panic("shop: it costs " + strconv.FormatInt(price, 10) + " diamonds; you have " + strconv.FormatInt(have, 10))
	}
	debit(keys, price)
	give(keys, index)
	chain.Emit(
		"Bought",
		"item", id,
		"buyer", buyer.String(),
		"diamonds", strconv.FormatInt(price, 10),
	)
}

func assertServer(cur realm) {
	if server := serverKey(); server == "" || cur.Previous().Address() != server {
		panic("shop: only the game server can do this")
	}
}

// serverKey reads the game server's key in r/players. It is a variable so
// that the tests can name a server: in gno test, r/players has no deployer,
// so no admin can call SetServer. Nothing else changes it.
var serverKey = func() address { return players.Server() }

// saleStatus tells whether an item can be bought, or what stops it.
type saleStatus uint8

const (
	canBuy saleStatus = iota
	notForSale
	ownedAlready
)

// quote is what an owner of the items in bits pays for the item at index
// in the catalogue, in diamonds, or what stops the purchase. A collection
// costs its price in proportion to the items still missing, never less than
// MinDiamonds: nobody pays twice for what they own.
func quote(bits uint64, index int) (int64, saleStatus) {
	wanted := items[index]
	if wanted.diamonds == 0 {
		return 0, notForSale
	}
	if wanted.contents == 0 {
		if bits&bitOf(index) != 0 {
			return 0, ownedAlready
		}
		return wanted.diamonds, canBuy
	}
	full, missing := int64(0), int64(0)
	for j := range items {
		if wanted.contents&bitOf(j) == 0 {
			continue
		}
		full += items[j].diamonds
		if bits&bitOf(j) == 0 {
			missing += items[j].diamonds
		}
	}
	if wanted.contents&^bits == 0 {
		return 0, ownedAlready
	}
	price := wanted.diamonds
	if missing < full {
		price = wanted.diamonds * missing / full
	}
	if price < MinDiamonds {
		price = MinDiamonds
	}
	if price > wanted.diamonds {
		price = wanted.diamonds
	}
	return price, canBuy
}

func mustQuote(bits uint64, index int) int64 {
	price, why := quote(bits, index)
	switch why {
	case notForSale:
		panic("shop: this item is not for sale")
	case ownedAlready:
		panic("shop: you have it already")
	}
	return price
}

func ugnotOf(cents int64) int64 { return cents * rate / 100 }

// bitOf is the bit of the item at index in the catalogue.
func bitOf(index int) uint64 { return uint64(1) << uint(index) }

// give records the item at index, or every item of a collection, under the
// last of the keys: the player when there is one (see ownersOf). An owner's
// entry is one number, so a purchase after the first adds nothing to the
// state.
func give(keys []string, index int) {
	add := items[index].contents
	if add == 0 {
		add = bitOf(index)
	}
	owner := keys[len(keys)-1]
	owned.Set(owner, strconv.FormatUint(bitsOf(owner)|add, 10))
}

// credit adds diamonds under the last of the keys, like give.
func credit(keys []string, diamonds int64) {
	owner := keys[len(keys)-1]
	balances.Set(owner, strconv.FormatInt(balanceAt(owner)+diamonds, 10))
}

// debit takes diamonds from the last key first, then from the earlier ones:
// the player's, then those an address had before it joined the player. A
// key left with none is removed.
func debit(keys []string, diamonds int64) {
	for i := len(keys) - 1; i >= 0 && diamonds > 0; i-- {
		have := balanceAt(keys[i])
		take := diamonds
		if take > have {
			take = have
		}
		if take == 0 {
			continue
		}
		if have == take {
			balances.Remove(keys[i])
		} else {
			balances.Set(keys[i], strconv.FormatInt(have-take, 10))
		}
		diamonds -= take
	}
}

// balanceOf is what the owner with these keys has, under all of them.
func balanceOf(keys []string) int64 {
	var total int64
	for _, key := range keys {
		total += balanceAt(key)
	}
	return total
}

// ownersOf lists where addr's purchases are kept: its address, then its
// player when the address belongs to one. A new purchase goes under the last
// key, the player, so that every device of the player sees it; one made
// before the address joined a player stays under the address.
func ownersOf(addr address) []string {
	keys := []string{"a" + addr.String()}
	if id, ok := players.PlayerIDOf(addr); ok {
		keys = append(keys, "p"+strconv.FormatUint(id, 10))
	}
	return keys
}

func bitsOf(key string) uint64 {
	stored, ok := owned.Get(key)
	if !ok {
		return 0
	}
	return codec.Atou(stored)
}

// balanceAt is the diamonds kept under one key, 0 when there are none.
func balanceAt(key string) int64 {
	stored, ok := balances.Get(key)
	if !ok {
		return 0
	}
	return int64(codec.Atou(stored))
}

// ownedBits is what the owner with these keys has, under any of them.
func ownedBits(keys []string) uint64 {
	var bits uint64
	for _, key := range keys {
		bits |= bitsOf(key)
	}
	return bits
}

// lookupItem is the place of an item in the catalogue.
func lookupItem(id string) (int, bool) {
	for i := range items {
		if items[i].id == id {
			return i, true
		}
	}
	return 0, false
}

func mustItem(id string) int {
	index, ok := lookupItem(id)
	if !ok {
		panic("shop: unknown item")
	}
	return index
}

// lookupPack is the place of a pack in the list.
func lookupPack(id string) (int, bool) {
	for i := range packs {
		if packs[i].id == id {
			return i, true
		}
	}
	return 0, false
}

func mustPack(id string) pack {
	index, ok := lookupPack(id)
	if !ok {
		panic("shop: unknown pack")
	}
	return packs[index]
}
