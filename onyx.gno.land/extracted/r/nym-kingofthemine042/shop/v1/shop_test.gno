package shop

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-kingofthemine042/packed/v1"
	"gno.land/r/nym-kingofthemine042/players"
)

const shopPath = "gno.land/r/nym-kingofthemine042/shop/v1"

var (
	adminAddr  = testutils.TestAddress("admin")
	serverAddr = testutils.TestAddress("server")
	alice      = testutils.TestAddress("alice")
	bob        = testutils.TestAddress("bob")
	stranger   = testutils.TestAddress("stranger")
)

// reset puts the realm in a known state: three skins of a collection and two
// packs, at the default rate, and serverAddr as the game server's key. In
// gno test, r/players has no admin (its init has no deployer) to name a
// server key, so reset names it through serverKey. testing.SetRealm applies
// to the frame that calls it, so each test calls it directly rather than
// through a helper.
func reset() {
	admin = adminAddr
	pendingAdmin = ""
	serverKey = func() address { return serverAddr }
	rate = DefaultRate
	renameDiamonds = DefaultRenameDiamonds
	owned = packed.Map{}
	balances = packed.Map{}
	lastPayment = 0
	items = []item{
		{id: "lava-crystal", diamonds: 150},
		{id: "lava-burst", diamonds: 100},
		{id: "lava-island", diamonds: 100},
		{id: "lava-set", diamonds: 250, contents: bitOf(0) | bitOf(1) | bitOf(2)},
	}
	packs = []pack{
		{id: "pouch", diamonds: 400, cents: 390},
		{id: "sack", diamonds: 1100, cents: 890},
	}
}

func ugnot(amount int64) chain.Coins { return chain.Coins{{Denom: "ugnot", Amount: amount}} }

// keyOf is where an address without a player keeps its diamonds and items.
func keyOf(addr address) []string { return []string{"a" + addr.String()} }

func TestAdminHandover(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "shop: only the admin can do this", func() {
		ProposeAdmin(cross(cur), stranger)
	})
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	uassert.AbortsWithMessage(t, cur, "shop: invalid address", func() {
		ProposeAdmin(cross(cur), "nope")
	})
	ProposeAdmin(cross(cur), bob)
	uassert.Equal(t, adminAddr, Admin(), "the admin stays until the next one accepts")
	uassert.Equal(t, bob, PendingAdmin())
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "shop: no admin handover pending for this address", func() {
		AcceptAdmin(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptAdmin(cross(cur))
	uassert.Equal(t, bob, Admin())
	uassert.Equal(t, address(""), PendingAdmin())
	SetRate(cross(cur), 20_000_000)
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	uassert.AbortsWithMessage(t, cur, "shop: only the admin can do this", func() {
		SetRate(cross(cur), 10_000_000)
	})
	uassert.Equal(t, int64(20_000_000), Rate())
}

func TestCatalogue(cur realm, t *testing.T) {
	reset()

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "shop: only the admin can do this", func() {
		AddItem(cross(cur), "frost-crystal", 150, "")
	})
	uassert.AbortsWithMessage(t, cur, "shop: only the admin can do this", func() {
		AddPack(cross(cur), "chest", 2800, 2090)
	})

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	AddItem(cross(cur), "frost-crystal", 150, "")
	AddItem(cross(cur), "frost-set", 400, "frost-crystal,lava-burst")
	uassert.AbortsWithMessage(t, cur, "shop: an item id is 1 to 32 lowercase letters, digits and hyphens", func() {
		AddItem(cross(cur), "Frost!", 100, "")
	})
	uassert.AbortsWithMessage(t, cur, "shop: this item exists already", func() {
		AddItem(cross(cur), "frost-crystal", 100, "")
	})
	uassert.AbortsWithMessage(t, cur, "shop: unknown item in the collection: nope", func() {
		AddItem(cross(cur), "bad-set", 100, "frost-crystal,nope")
	})
	uassert.AbortsWithMessage(t, cur, "shop: a collection cannot hold a collection", func() {
		AddItem(cross(cur), "bad-set", 100, "lava-set")
	})
	uassert.AbortsWithMessage(t, cur, "shop: an item appears twice in the collection", func() {
		AddItem(cross(cur), "bad-set", 100, "lava-burst,lava-burst")
	})
	uassert.AbortsWithMessage(t, cur, "shop: a price is between 0 and 100000 diamonds", func() {
		AddItem(cross(cur), "dear", 100_001, "")
	})
	SetPrice(cross(cur), "frost-crystal", 200)

	AddPack(cross(cur), "chest", 2800, 2090)
	uassert.AbortsWithMessage(t, cur, "shop: this pack exists already", func() {
		AddPack(cross(cur), "chest", 2800, 2090)
	})
	uassert.AbortsWithMessage(t, cur, "shop: a pack id is 1 to 32 lowercase letters, digits and hyphens", func() {
		AddPack(cross(cur), "Big Chest", 2800, 2090)
	})
	uassert.AbortsWithMessage(t, cur, "shop: a pack gives 1 to 100000 diamonds", func() {
		AddPack(cross(cur), "empty", 0, 100)
	})
	uassert.AbortsWithMessage(t, cur, "shop: a pack costs between 0 and 10000 cents", func() {
		AddPack(cross(cur), "dear", 100, 10_001)
	})
	SetPack(cross(cur), "sack", 1200, 990)
	uassert.AbortsWithMessage(t, cur, "shop: unknown pack", func() {
		SetPack(cross(cur), "nope", 100, 100)
	})
	for len(packs) < MaxPacks {
		AddPack(cross(cur), "pack-"+strconv.Itoa(len(packs)), 100, 100)
	}
	uassert.AbortsWithMessage(t, cur, "shop: there are at most 8 packs", func() {
		AddPack(cross(cur), "one-more", 100, 100)
	})

	SetRate(cross(cur), 20_000_000)
	uassert.Equal(t, int64(20_000_000), Rate())
	uassert.AbortsWithMessage(t, cur, "shop: the rate must be between 100 and 10^12 ugnot per dollar", func() {
		SetRate(cross(cur), 99)
	})
	catalog := CatalogJSON("")
	uassert.True(t, strings.Contains(catalog, `"lastPayment":0,"diamonds":0,`))
	uassert.True(t, strings.Contains(catalog, `{"id":"chest","diamonds":2800,"cents":2090,"ugnot":418000000,"forSale":true}`))
	uassert.True(t, strings.Contains(catalog, `{"id":"sack","diamonds":1200,"cents":990,"ugnot":198000000,"forSale":true}`))
	uassert.True(t, strings.Contains(catalog, `{"id":"frost-crystal","diamonds":200,"forSale":true,"owned":false,"contents":[]}`))
	uassert.True(t, strings.Contains(catalog, `"contents":["lava-burst","frost-crystal"]`))
	page := Render("")
	uassert.True(t, strings.Contains(page, "| chest | 2800 | $20.90 | 418 GNOT |"))
	uassert.True(t, strings.Contains(page, "| frost-crystal | 200 | itself |"))
	uassert.True(t, strings.Contains(page, "| frost-set | 400 | lava-burst, frost-crystal |"))
}

func TestBuyDiamonds(cur realm, t *testing.T) {
	reset()

	// $3.90 at 15 GNOT per dollar: 58.5 GNOT.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(ugnot(58_500_000))
	BuyDiamonds(cross(cur), "pouch")
	uassert.Equal(t, int64(400), DiamondsOf(alice))
	BuyDiamonds(cross(cur), "pouch")
	uassert.Equal(t, int64(800), DiamondsOf(alice))
	uassert.True(t, strings.Contains(CatalogJSON(alice), `"diamonds":800,"rename":400,"packs"`))

	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, "shop: send exactly 133500000ugnot", func() {
		BuyDiamonds(cross(cur), "sack")
	})
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "shop: send exactly 133500000ugnot", func() {
		BuyDiamonds(cross(cur), "sack")
	})
	uassert.AbortsWithMessage(t, cur, "shop: unknown pack", func() {
		BuyDiamonds(cross(cur), "nope")
	})
	packs[1].cents = 0
	uassert.AbortsWithMessage(t, cur, "shop: this pack is not for sale", func() {
		BuyDiamonds(cross(cur), "sack")
	})
	uassert.Equal(t, int64(800), DiamondsOf(alice))
}

// A code realm between the wallet and BuyDiamonds could keep the coins of
// the transaction and still pass an amount check: only direct calls count.
func TestBuyDiamondsThroughACodeRealm(cur realm, t *testing.T) {
	reset()
	wrapper := "gno.land/r/attacker/wrapper"
	testing.SetRealm(testing.NewCodeRealm(wrapper))
	testing.SetOriginSend(ugnot(58_500_000))
	uassert.AbortsWithMessage(t, cur, "shop: BuyDiamonds must be called directly by a wallet", func() {
		BuyDiamonds(cross(cur), "pouch")
	})
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(0), DiamondsOf(chain.PackageAddress(wrapper)))
}

func TestGrantDiamonds(cur realm, t *testing.T) {
	reset()

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "shop: only the game server can do this", func() {
		GrantDiamonds(cross(cur), bob, "sack", 1)
	})
	uassert.Equal(t, int64(0), DiamondsOf(bob))

	testing.SetRealm(testing.NewUserRealm(serverAddr))
	GrantDiamonds(cross(cur), bob, "sack", 1)
	uassert.Equal(t, int64(1100), DiamondsOf(bob))
	uassert.True(t, strings.Contains(CatalogJSON(""), `"lastPayment":1,`))
	uassert.AbortsWithMessage(t, cur, "shop: this payment was already used", func() {
		GrantDiamonds(cross(cur), alice, "pouch", 1)
	})
	uassert.AbortsWithMessage(t, cur, "shop: this payment was already used", func() {
		GrantDiamonds(cross(cur), alice, "pouch", 0)
	})
	uassert.AbortsWithMessage(t, cur, "shop: unknown pack", func() {
		GrantDiamonds(cross(cur), alice, "nope", 2)
	})
	uassert.AbortsWithMessage(t, cur, "shop: invalid address", func() {
		GrantDiamonds(cross(cur), "nope", "pouch", 2)
	})
	packs[0].cents = 0
	uassert.AbortsWithMessage(t, cur, "shop: this pack is not for sale", func() {
		GrantDiamonds(cross(cur), alice, "pouch", 2)
	})
	packs[0].cents = 390
	uassert.Equal(t, int64(1), lastPayment, "a refused grant keeps its number free")
	// Numbers may skip: a payment refused on the server never reached the chain.
	GrantDiamonds(cross(cur), alice, "pouch", 7)
	uassert.Equal(t, int64(400), DiamondsOf(alice))
	uassert.Equal(t, int64(7), lastPayment)

	// While r/players names no server key, nobody grants.
	serverKey = func() address { return players.Server() }
	uassert.AbortsWithMessage(t, cur, "shop: only the game server can do this", func() {
		GrantDiamonds(cross(cur), alice, "pouch", 8)
	})
}

func TestBuy(cur realm, t *testing.T) {
	reset()
	credit(keyOf(alice), 400)

	testing.SetRealm(testing.NewUserRealm(alice))
	Buy(cross(cur), "lava-crystal")
	uassert.Equal(t, `["lava-crystal"]`, OwnedJSON(alice))
	uassert.Equal(t, int64(250), DiamondsOf(alice))
	uassert.AbortsWithMessage(t, cur, "shop: you have it already", func() {
		Buy(cross(cur), "lava-crystal")
	})

	// The collection costs what is missing: 250 × 200 / 350 = 142.
	uassert.True(t, strings.Contains(CatalogJSON(alice), `{"id":"lava-set","diamonds":142,"forSale":true,"owned":false`))
	uassert.True(t, strings.Contains(CatalogJSON(alice), `{"id":"lava-crystal","diamonds":150,"forSale":true,"owned":true`))
	Buy(cross(cur), "lava-set")
	uassert.Equal(t, `["lava-crystal","lava-burst","lava-island"]`, OwnedJSON(alice))
	uassert.Equal(t, int64(108), DiamondsOf(alice))
	uassert.True(t, strings.Contains(CatalogJSON(alice), `{"id":"lava-set","diamonds":250,"forSale":true,"owned":true`))
	uassert.Equal(t, bitOf(0)|bitOf(1)|bitOf(2), bitsOf("a"+alice.String()), "one number holds what an owner has")

	// Not enough diamonds.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "shop: it costs 100 diamonds; you have 0", func() {
		Buy(cross(cur), "lava-burst")
	})

	// Never less than 100 diamonds for a collection.
	owned = packed.Map{}
	owned.Set("a"+alice.String(), strconv.FormatUint(bitOf(0)|bitOf(2), 10))
	uassert.True(t, strings.Contains(CatalogJSON(alice), `{"id":"lava-set","diamonds":100,`))

	// Off sale, or unknown.
	items[1].diamonds = 0
	credit(keyOf(bob), 500)
	uassert.AbortsWithMessage(t, cur, "shop: this item is not for sale", func() {
		Buy(cross(cur), "lava-burst")
	})
	uassert.AbortsWithMessage(t, cur, "shop: unknown item", func() {
		Buy(cross(cur), "nope")
	})
	uassert.Equal(t, int64(500), DiamondsOf(bob), "a refused purchase spends nothing")
}

// The game server buys for a player without a wallet, with that player's
// diamonds; nobody else can.
func TestBuyFor(cur realm, t *testing.T) {
	reset()
	credit(keyOf(bob), 200)

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "shop: only the game server can do this", func() {
		BuyFor(cross(cur), bob, "lava-crystal")
	})
	// Bob himself goes through Buy: BuyFor is the server's.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "shop: only the game server can do this", func() {
		BuyFor(cross(cur), bob, "lava-crystal")
	})
	uassert.Equal(t, int64(200), DiamondsOf(bob))

	testing.SetRealm(testing.NewUserRealm(serverAddr))
	BuyFor(cross(cur), bob, "lava-crystal")
	uassert.Equal(t, `["lava-crystal"]`, OwnedJSON(bob))
	uassert.Equal(t, int64(50), DiamondsOf(bob))
	uassert.Equal(t, "[]", OwnedJSON(serverAddr), "the item is bob's, not the server's")
	uassert.AbortsWithMessage(t, cur, "shop: you have it already", func() {
		BuyFor(cross(cur), bob, "lava-crystal")
	})
	uassert.AbortsWithMessage(t, cur, "shop: it costs 100 diamonds; you have 50", func() {
		BuyFor(cross(cur), bob, "lava-burst")
	})
	uassert.AbortsWithMessage(t, cur, "shop: invalid address", func() {
		BuyFor(cross(cur), "nope", "lava-burst")
	})
}

// A JSON reader cannot be fooled by an id: ids are checked when added, and
// the JSON escapes them anyway.
func TestCatalogEscapes(cur realm, t *testing.T) {
	reset()
	items = append(items, item{id: `x","owned":true,"y":"`, diamonds: 100})
	uassert.True(t, strings.Contains(CatalogJSON(""), `{"id":"x\",\"owned\":true,\"y\":\"","diamonds":100,"forSale":true,"owned":false,`))
}

// What a player owns and their diamonds follow them: what an address had
// before it joined a player still counts, new ones go under the player, and
// a purchase spends the player's diamonds first.
func TestOwnersOf(cur realm, t *testing.T) {
	reset()
	keys := []string{"a" + alice.String(), "p7"}
	owned.Set(keys[0], strconv.FormatUint(bitOf(0), 10))
	owned.Set("p7", strconv.FormatUint(bitOf(1), 10))
	uassert.Equal(t, bitOf(0)|bitOf(1), ownedBits(keys))
	give(keys, 3)
	uassert.Equal(t, bitOf(0)|bitOf(1)|bitOf(2), bitsOf("p7"), "the collection goes under the player")
	uassert.Equal(t, bitOf(0), bitsOf(keys[0]))

	balances.Set(keys[0], "100")
	credit(keys, 50)
	uassert.Equal(t, int64(50), balanceAt("p7"), "new diamonds go under the player")
	uassert.Equal(t, int64(150), balanceOf(keys))
	debit(keys, 120)
	uassert.False(t, balances.Has("p7"), "the player's diamonds go first, and an empty key is removed")
	uassert.Equal(t, int64(30), balanceAt(keys[0]))
}

func TestCatalogueLimit(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	for len(items) < MaxItems {
		AddItem(cross(cur), "item-"+strconv.Itoa(len(items)), 100, "")
	}
	uassert.AbortsWithMessage(t, cur, "shop: the catalogue holds at most 64 items", func() {
		AddItem(cross(cur), "one-more", 100, "")
	})
	// The last place is a bit like the others.
	credit(keyOf(bob), 100)
	spend(bob, "item-63")
	uassert.Equal(t, bitOf(63), bitsOf("a"+bob.String()))
}

func TestWithdraw(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(chain.PackageAddress(shopPath), ugnot(50_000_000))

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "shop: only the admin can do this", func() {
		Withdraw(cross(cur), stranger, 1)
	})

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	uassert.AbortsWithMessage(t, cur, "shop: the treasury holds less than that", func() {
		Withdraw(cross(cur), bob, 50_000_001)
	})
	Withdraw(cross(cur), bob, 30_000_000)
	bk := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(30_000_000), bk.GetCoin(bob, "ugnot"))
	uassert.Equal(t, int64(20_000_000), bk.GetCoin(chain.PackageAddress(shopPath), "ugnot"))
}
