package shop

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"

	"gno.land/p/nym-kingofthemine042/codec/v1"
)

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("shop: only the admin can do this")
	}
}

// ProposeAdmin starts handing the admin role, and with it the treasury, to
// addr. The handover completes only when addr calls AcceptAdmin, so a typo
// cannot lock the shop.
func ProposeAdmin(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic("shop: invalid address")
	}
	pendingAdmin = addr
}

// AcceptAdmin completes a handover started by ProposeAdmin.
func AcceptAdmin(cur realm) {
	caller := cur.Previous().Address()
	if pendingAdmin == "" || caller != pendingAdmin {
		panic("shop: no admin handover pending for this address")
	}
	admin = caller
	pendingAdmin = ""
	chain.Emit("AdminChanged", "admin", caller.String())
}

// AddItem adds an item at a price in diamonds (0: not for sale yet). For a
// collection, contents lists the items it gives, separated by commas; a
// collection cannot hold another collection. The catalogue holds at most
// MaxItems items, which keep their place: an item is never removed, only
// taken off sale.
func AddItem(cur realm, id string, diamonds int64, contents string) {
	assertAdmin(cur)
	if !codec.IsID(id) {
		panic("shop: an item id is 1 to " + strconv.Itoa(codec.MaxIDLen) + " lowercase letters, digits and hyphens")
	}
	if _, ok := lookupItem(id); ok {
		panic("shop: this item exists already")
	}
	if len(items) >= MaxItems {
		panic("shop: the catalogue holds at most " + strconv.Itoa(MaxItems) + " items")
	}
	assertDiamonds(diamonds)
	var mask uint64
	if contents != "" {
		list := strings.Split(contents, ",")
		if len(list) > MaxContents {
			panic("shop: a collection holds at most " + strconv.Itoa(MaxContents) + " items")
		}
		for _, itemID := range list {
			index, ok := lookupItem(itemID)
			if !ok {
				panic("shop: unknown item in the collection: " + itemID)
			}
			if items[index].contents != 0 {
				panic("shop: a collection cannot hold a collection")
			}
			if mask&bitOf(index) != 0 {
				panic("shop: an item appears twice in the collection")
			}
			mask |= bitOf(index)
		}
	}
	items = append(items, item{id: id, diamonds: diamonds, contents: mask})
	chain.Emit(
		"ItemAdded",
		"item", id,
		"diamonds", strconv.FormatInt(diamonds, 10),
	)
}

// SetPrice changes the price of an item, in diamonds; 0 takes it off sale,
// as the Founder pack after Season 1 on mainnet.
func SetPrice(cur realm, id string, diamonds int64) {
	assertAdmin(cur)
	assertDiamonds(diamonds)
	items[mustItem(id)].diamonds = diamonds
	chain.Emit(
		"PriceSet",
		"item", id,
		"diamonds", strconv.FormatInt(diamonds, 10),
	)
}

// SetRenamePrice changes the price of a new name, in diamonds; 0 stops the
// sale of new names.
func SetRenamePrice(cur realm, diamonds int64) {
	assertAdmin(cur)
	assertDiamonds(diamonds)
	renameDiamonds = diamonds
	chain.Emit("RenamePriceSet", "diamonds", strconv.FormatInt(diamonds, 10))
}

// AddPack adds a pack of diamonds at a price in US cents (0: not for sale
// yet). There are at most MaxPacks packs, never removed, only taken off sale.
func AddPack(cur realm, id string, diamonds, cents int64) {
	assertAdmin(cur)
	if !codec.IsID(id) {
		panic("shop: a pack id is 1 to " + strconv.Itoa(codec.MaxIDLen) + " lowercase letters, digits and hyphens")
	}
	if _, ok := lookupPack(id); ok {
		panic("shop: this pack exists already")
	}
	if len(packs) >= MaxPacks {
		panic("shop: there are at most " + strconv.Itoa(MaxPacks) + " packs")
	}
	assertPack(diamonds, cents)
	packs = append(packs, pack{id: id, diamonds: diamonds, cents: cents})
	chain.Emit(
		"PackAdded",
		"pack", id,
		"diamonds", strconv.FormatInt(diamonds, 10),
		"cents", strconv.FormatInt(cents, 10),
	)
}

// SetPack changes what a pack gives and its price in US cents; a price of 0
// takes it off sale.
func SetPack(cur realm, id string, diamonds, cents int64) {
	assertAdmin(cur)
	assertPack(diamonds, cents)
	index, ok := lookupPack(id)
	if !ok {
		panic("shop: unknown pack")
	}
	packs[index].diamonds, packs[index].cents = diamonds, cents
	chain.Emit(
		"PackSet",
		"pack", id,
		"diamonds", strconv.FormatInt(diamonds, 10),
		"cents", strconv.FormatInt(cents, 10),
	)
}

// SetRate sets the price of one dollar in ugnot, as the price of GNOT moves.
// The price of every pack in GNOT follows.
func SetRate(cur realm, ugnotPerDollar int64) {
	assertAdmin(cur)
	if ugnotPerDollar < 100 || ugnotPerDollar > 1_000_000_000_000 {
		panic("shop: the rate must be between 100 and 10^12 ugnot per dollar")
	}
	rate = ugnotPerDollar
	chain.Emit("RateSet", "ugnot", strconv.FormatInt(ugnotPerDollar, 10))
}

// Withdraw sends ugnot from the treasury to an address: the gas of the
// free players, and the team.
func Withdraw(cur realm, to address, ugnot int64) {
	assertAdmin(cur)
	if !to.IsValid() {
		panic("shop: invalid address")
	}
	if ugnot <= 0 {
		panic("shop: withdraw a positive amount")
	}
	treasury := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if treasury.GetCoin(cur.Address(), "ugnot") < ugnot {
		panic("shop: the treasury holds less than that")
	}
	treasury.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: ugnot}})
	chain.Emit(
		"Withdrawn",
		"to", to.String(),
		"ugnot", strconv.FormatInt(ugnot, 10),
	)
}

func assertDiamonds(diamonds int64) {
	if diamonds < 0 || diamonds > MaxDiamonds {
		panic("shop: a price is between 0 and " + strconv.FormatInt(MaxDiamonds, 10) + " diamonds")
	}
}

func assertPack(diamonds, cents int64) {
	if diamonds < 1 || diamonds > MaxDiamonds {
		panic("shop: a pack gives 1 to " + strconv.FormatInt(MaxDiamonds, 10) + " diamonds")
	}
	if cents < 0 || cents > MaxCents {
		panic("shop: a pack costs between 0 and " + strconv.FormatInt(MaxCents, 10) + " cents")
	}
}
