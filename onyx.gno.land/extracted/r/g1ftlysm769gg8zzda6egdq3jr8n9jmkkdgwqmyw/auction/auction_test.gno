package auction

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
)

// Must equal the module path in gnomod.toml. The deploy script rewrites both.
const testPkgPath = "gno.land/r/g1ftlysm769gg8zzda6egdq3jr8n9jmkkdgwqmyw/auction"

// Addresses taken from the official Gno docs and examples.
var (
	seller   = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	alice    = address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")
	bob      = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	carol    = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	stranger = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
)

func reset() {
	auctions = nil
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func TestCreateValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))

	uassert.AbortsWithMessage(t, cur, errTitle, func() { Create(cross(cur), "  ", "d", 100, 3600) })
	uassert.AbortsWithMessage(t, cur, errTitle, func() { Create(cross(cur), "bad\ntitle", "d", 100, 3600) })
	uassert.AbortsWithMessage(t, cur, errDescription, func() {
		Create(cross(cur), "ok", strings.Repeat("x", 501), 100, 3600)
	})
	uassert.AbortsWithMessage(t, cur, errStartingBid, func() { Create(cross(cur), "ok", "d", 0, 3600) })
	uassert.AbortsWithMessage(t, cur, errDuration, func() { Create(cross(cur), "ok", "d", 100, 59) })
	uassert.AbortsWithMessage(t, cur, errDuration, func() {
		Create(cross(cur), "ok", "d", 100, maxDurationSecs+1)
	})
	uassert.Equal(t, 0, AuctionCount())
}

func TestCreateAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Create(cross(cur), "Antique vase", "Blue.", 2500000, 3600)
	uassert.Equal(t, 1, id)

	list := Render("")
	uassert.True(t, strings.Contains(list, "Antique vase"), "list shows the title")
	uassert.True(t, strings.Contains(list, "starts at 2.5 GNOT"), "list shows the starting bid")
	uassert.True(t, strings.Contains(Render("1"), "**Status:** open"), "detail shows status")
	uassert.True(t, strings.Contains(Render("99"), "not found"), "unknown id renders a message")

	j := AuctionJSON(1)
	uassert.True(t, strings.Contains(j, `"minNextBid":2500000`), "json minimum bid")
	uassert.True(t, strings.Contains(j, `"status":"open"`), "json status")
}

func TestBiddingRulesAndRefunds(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Create(cross(cur), "Vase", "", 1000, 3600)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errPayment, func() { Bid(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(seller))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 5000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5000}})
	uassert.AbortsWithMessage(t, cur, errSeller, func() { Bid(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 999}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 999}})
	uassert.AbortsWithMessage(t, cur, errTooLow, func() { Bid(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 1000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	Bid(cross(cur), id)
	uassert.True(t, strings.Contains(AuctionJSON(id), `"minNextBid":1050`), "5% step")

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 1049}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1049}})
	uassert.AbortsWithMessage(t, cur, errTooLow, func() { Bid(cross(cur), id) })

	// A higher bid refunds the previous leader in full.
	aliceBefore := balance(alice)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 1050}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1050}})
	Bid(cross(cur), id)
	uassert.Equal(t, int64(1000), balance(alice)-aliceBefore)

	bobBefore := balance(bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 2000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2000}})
	Bid(cross(cur), id)
	uassert.Equal(t, int64(1050), balance(bob)-bobBefore)

	uassert.True(t, strings.Contains(Render("1"), "**High bid:** 0.002 GNOT"), "render shows the leader")
	uassert.Equal(t, 3, auctions[0].bids)
}

func TestLateBidExtendsTheDeadline(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Create(cross(cur), "Vase", "", 1000, 120)
	original := auctions[0].deadline

	testing.SkipHeights(20) // 100s later: 20s left, inside the 120s window
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 1000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	Bid(cross(cur), id)

	uassert.True(t, auctions[0].deadline > original, "deadline moved out")
	uassert.Equal(t, time.Now().Unix()+extendBy, auctions[0].deadline)
}

func TestSettleSold(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := Create(cross(cur), "Vase", "", 1000, 120)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 3000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 3000}})
	Bid(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, errStillOpen, func() { Settle(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.AbortsWithMessage(t, cur, errHasBids, func() { Cancel(cross(cur), id) })

	testing.SkipHeights(60) // 300s, well past the 120s deadline and any extension
	uassert.True(t, strings.Contains(Render("1"), "**Status:** ended"), "ended, waiting to be settled")

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 9999}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 9999}})
	uassert.AbortsWithMessage(t, cur, errEnded, func() { Bid(cross(cur), id) })

	// Anyone can settle; the seller receives the winning bid, once.
	before := balance(seller)
	testing.SetRealm(testing.NewUserRealm(stranger))
	Settle(cross(cur), id)
	uassert.Equal(t, int64(3000), balance(seller)-before)
	uassert.True(t, strings.Contains(AuctionJSON(id), `"status":"sold"`), "sold")
	uassert.AbortsWithMessage(t, cur, errSettled, func() { Settle(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(seller))
	uassert.AbortsWithMessage(t, cur, errSettled, func() { Cancel(cross(cur), id) })
}

func TestUnsoldAndCancel(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	unsold := Create(cross(cur), "Nobody bids", "", 10, 120)
	cancelled := Create(cross(cur), "Changed my mind", "", 10, 120)

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, errNotSeller, func() { Cancel(cross(cur), cancelled) })

	testing.SetRealm(testing.NewUserRealm(seller))
	Cancel(cross(cur), cancelled)
	uassert.True(t, strings.Contains(AuctionJSON(cancelled), `"status":"cancelled"`), "cancelled")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 50}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 50}})
	uassert.AbortsWithMessage(t, cur, errEnded, func() { Bid(cross(cur), cancelled) })

	testing.SkipHeights(60)
	Settle(cross(cur), unsold)
	uassert.True(t, strings.Contains(AuctionJSON(unsold), `"status":"unsold"`), "unsold")
}

func TestUnknownAuction(cur realm, t *testing.T) {
	reset()
	uassert.AbortsWithMessage(t, cur, errUnknown, func() { Settle(cross(cur), 9) })
	uassert.True(t, strings.Contains(Render(""), "No auctions yet"), "empty list")
}
