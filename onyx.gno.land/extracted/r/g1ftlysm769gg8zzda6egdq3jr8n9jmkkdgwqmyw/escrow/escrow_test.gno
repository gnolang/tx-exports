package escrow

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Must equal the module path in gnomod.toml. The deploy script rewrites both.
const testPkgPath = "gno.land/r/g1ftlysm769gg8zzda6egdq3jr8n9jmkkdgwqmyw/escrow"

// Addresses taken from the official Gno docs and examples.
var (
	seller   = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	buyer    = address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")
	stranger = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
)

func reset() {
	listings = nil
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func TestCreateValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})

	uassert.AbortsWithMessage(t, cur, errTitle, func() { CreateListing(cross(cur), "  ", "d", 100, 3600) })
	uassert.AbortsWithMessage(t, cur, errTitle, func() { CreateListing(cross(cur), "bad\ntitle", "d", 100, 3600) })
	uassert.AbortsWithMessage(t, cur, errDescription, func() {
		CreateListing(cross(cur), "ok", strings.Repeat("x", 501), 100, 3600)
	})
	uassert.AbortsWithMessage(t, cur, errPrice, func() { CreateListing(cross(cur), "ok", "d", 0, 3600) })
	uassert.AbortsWithMessage(t, cur, errWindow, func() { CreateListing(cross(cur), "ok", "d", 100, 59) })
	uassert.AbortsWithMessage(t, cur, errWindow, func() {
		CreateListing(cross(cur), "ok", "d", 100, maxWindowSecs+1)
	})
	uassert.Equal(t, 0, ListingCount())
}

func TestCreateAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	id := CreateListing(cross(cur), "Used bike", "Red.", 2500000, 3600)
	uassert.Equal(t, 1, id)

	uassert.True(t, strings.Contains(Render(""), "Used bike"), "list shows the title")
	uassert.True(t, strings.Contains(Render(""), "2.5 GNOT"), "list shows the price")
	uassert.True(t, strings.Contains(Render("1"), "**Status:** listed"), "detail shows status")
	uassert.True(t, strings.Contains(Render("99"), "not found"), "unknown id renders a message")
	uassert.True(t, strings.Contains(ListingJSON(1), `"price":2500000`), "json price")
}

func TestBuyRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	id := CreateListing(cross(cur), "Used bike", "", 1000, 3600)

	testing.SetRealm(testing.NewUserRealm(seller))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 1000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	uassert.AbortsWithMessage(t, cur, errSeller, func() { Buy(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 999}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 999}})
	uassert.AbortsWithMessage(t, cur, errWrongAmount, func() { Buy(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 1001}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1001}})
	uassert.AbortsWithMessage(t, cur, errWrongAmount, func() { Buy(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errWrongAmount, func() { Buy(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, errNotBuyer, func() { Confirm(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 1000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	Buy(cross(cur), id)
	uassert.True(t, strings.Contains(ListingJSON(id), `"status":"paid"`), "paid")

	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 1000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	uassert.AbortsWithMessage(t, cur, errState, func() { Buy(cross(cur), id) })
}

func TestHappyPathPaysTheSellerOnConfirm(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	id := CreateListing(cross(cur), "Used bike", "", 1000, 3600)
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 1000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	Buy(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errNotSeller, func() { Ship(cross(cur), id, "sent") })
	uassert.AbortsWithMessage(t, cur, errState, func() { Confirm(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, errTooEarly, func() { Reclaim(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errNote, func() { Ship(cross(cur), id, "  ") })
	Ship(cross(cur), id, "Courier 123 [x](http://evil)")
	uassert.True(t, strings.Contains(Render("1"), "**Status:** shipped"), "shipped")
	uassert.False(t, strings.Contains(Render("1"), "[x]("), "markdown links are escaped")
	uassert.AbortsWithMessage(t, cur, errTooEarly, func() { Claim(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errNotBuyer, func() { Confirm(cross(cur), id) })

	before := balance(seller)
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.Coins{})
	Confirm(cross(cur), id)
	uassert.Equal(t, int64(1000), balance(seller)-before)
	uassert.True(t, strings.Contains(ListingJSON(id), `"status":"completed"`), "completed")

	uassert.AbortsWithMessage(t, cur, errState, func() { Confirm(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errState, func() { Refund(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, errState, func() { Claim(cross(cur), id) })
}

func TestBuyerReclaimsWhenSellerNeverShips(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	id := CreateListing(cross(cur), "Used bike", "", 500, 120)
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 500}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500}})
	Buy(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errNotBuyer, func() { Reclaim(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errTooEarly, func() { Reclaim(cross(cur), id) })

	testing.SkipHeights(30) // 30 blocks x 5s = 150s, past the 120s waiting period
	before := balance(buyer)
	Reclaim(cross(cur), id)
	uassert.Equal(t, int64(500), balance(buyer)-before)
	uassert.AbortsWithMessage(t, cur, errState, func() { Reclaim(cross(cur), id) })
}

func TestSellerClaimsWhenBuyerNeverConfirms(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	id := CreateListing(cross(cur), "Used bike", "", 700, 120)
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 700}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 700}})
	Buy(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	Ship(cross(cur), id, "sent")

	testing.SkipHeights(30)
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errNotSeller, func() { Claim(cross(cur), id) })

	before := balance(seller)
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	Claim(cross(cur), id)
	uassert.Equal(t, int64(700), balance(seller)-before)
	uassert.True(t, strings.Contains(ListingJSON(id), `"status":"completed"`), "completed")
}

func TestDisputeBlocksClaimAndEndsByConfirmOrRefund(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	first := CreateListing(cross(cur), "First", "", 300, 120)
	second := CreateListing(cross(cur), "Second", "", 200, 120)

	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 300}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 300}})
	Buy(cross(cur), first)
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 200}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 200}})
	Buy(cross(cur), second)

	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errState, func() { Dispute(cross(cur), first, "broken") })
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	Ship(cross(cur), first, "sent")
	Ship(cross(cur), second, "sent")

	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errNotBuyer, func() { Dispute(cross(cur), first, "x") })
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errNote, func() { Dispute(cross(cur), first, "  ") })
	Dispute(cross(cur), first, "Arrived broken")
	Dispute(cross(cur), second, "Never arrived")
	uassert.True(t, strings.Contains(Render("1"), "Dispute: Arrived broken"), "reason shown")

	testing.SkipHeights(100)
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errState, func() { Claim(cross(cur), first) })

	// First ends with the buyer confirming, second with the seller refunding.
	sellerBefore := balance(seller)
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.Coins{})
	Confirm(cross(cur), first)
	uassert.Equal(t, int64(300), balance(seller)-sellerBefore)

	buyerBefore := balance(buyer)
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	Refund(cross(cur), second)
	uassert.Equal(t, int64(200), balance(buyer)-buyerBefore)
	uassert.True(t, strings.Contains(ListingJSON(second), `"status":"refunded"`), "refunded")
}

func TestCancelOnlyWhileListed(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	bought := CreateListing(cross(cur), "Bought", "", 100, 120)
	free := CreateListing(cross(cur), "Free", "", 100, 120)
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 100}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	Buy(cross(cur), bought)

	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errState, func() { Cancel(cross(cur), bought) })
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errNotSeller, func() { Cancel(cross(cur), free) })
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.Coins{})
	Cancel(cross(cur), free)
	uassert.True(t, strings.Contains(ListingJSON(free), `"status":"cancelled"`), "cancelled")
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 100}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	uassert.AbortsWithMessage(t, cur, errState, func() { Buy(cross(cur), free) })
}

func TestUnknownListing(cur realm, t *testing.T) {
	reset()
	uassert.AbortsWithMessage(t, cur, errUnknown, func() { Cancel(cross(cur), 9) })
	uassert.True(t, strings.Contains(Render(""), "No listings yet"), "empty list")
}
