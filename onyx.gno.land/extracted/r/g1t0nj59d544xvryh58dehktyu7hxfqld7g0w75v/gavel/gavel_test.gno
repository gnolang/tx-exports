package gavel

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

// NOTE on test style (learned from the canonical atomicswap tests):
// testing.SetRealm mutates the calling frame's cur in place, so every
// SetRealm call below sits directly in the test function body, right
// before the crossing call it belongs to. Wrapping it in a helper
// silently loses the mutation.

var pkgAddr = chain.PackageAddress("gno.land/r/dev/gavel")

func addrOf(name string) address {
	return chain.PackageAddress("gno.land/r/test/" + name)
}

var keeperTest = addrOf("keeper")

func resetState() {
	auctions = nil
	patrons = map[address]*Patron{}
	patronOrder = nil
	sales = nil
	nextID = 1
	totalSettled = 0
	totalVolume = 0
	till = 0
	keeper = keeperTest
	testing.SetHeight(1000)
}

func balance(u address) int64 {
	return banker.NewReadonlyBanker().GetCoin(u, "ugnot")
}

// mustPanic asserts fn aborts. Gno realm panics are caught with the
// VM's revive() builtin (the same mechanism uassert uses), not recover().
func mustPanic(t *testing.T, what string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("expected panic (%s), got none", what)
	}
}

func TestListTreasureValidation(cur realm, t *testing.T) {
	resetState()
	seller := addrOf("seller-list")

	testing.SetRealm(testing.NewUserRealm(seller))
	mustPanic(t, "empty title", func() {
		ListTreasure(cross(cur), "", "lore", 500_000, 100)
	})
	mustPanic(t, "start bid too low", func() {
		ListTreasure(cross(cur), "Stein", "lore", 999, 100)
	})
	mustPanic(t, "duration too short", func() {
		ListTreasure(cross(cur), "Stein", "lore", 500_000, 19)
	})
	mustPanic(t, "duration too long", func() {
		ListTreasure(cross(cur), "Stein", "lore", 500_000, 500_001)
	})

	out := ListTreasure(cross(cur), "The Doomhammer Stein", "Fine lore.", 500_000, 100)
	if !strings.Contains(out, "auction #1") {
		t.Fatalf("unexpected list output: %s", out)
	}
	s, title, _, start, highest, _, bids, end, status, found := GetAuction(1)
	if !found || s != seller || title != "The Doomhammer Stein" ||
		start != 500_000 || highest != 0 || bids != 0 || end != 1100 || status != statusOpen {
		t.Fatalf("bad auction state: found=%v seller=%v title=%q start=%d highest=%d bids=%d end=%d status=%q",
			found, s, title, start, highest, bids, end, status)
	}
	if _, _, _, _, _, _, found2 := GetPatron(seller); !found2 {
		t.Fatalf("seller patron record missing")
	}
}

func TestBidOutbidRefund(cur realm, t *testing.T) {
	resetState()
	seller := addrOf("seller-bid")
	bob := addrOf("bob-bid")
	carol := addrOf("carol-bid")
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))

	testing.SetRealm(testing.NewUserRealm(seller))
	ListTreasure(cross(cur), "Bidwar Blade", "Fine lore.", 500_000, 100)

	// First bid below the opening price must fail.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 499_999)))
	mustPanic(t, "first bid below start", func() { Bid(cross(cur), 1) })
	// A bid with nothing attached must fail.
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, "bid without send", func() { Bid(cross(cur), 1) })

	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 600_000)))
	out := Bid(cross(cur), 1)
	if !strings.Contains(out, "bid placed") {
		t.Fatalf("unexpected bid output: %s", out)
	}
	// 1% of 600_000 = 6_000 > floor 1_000, so next = 606_000.
	if got := MinNextBid(1); got != 606_000 {
		t.Fatalf("MinNextBid = %d, want 606000", got)
	}

	// Carol outbids: Bob must be refunded in full by the same call.
	bobBefore := balance(bob)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 700_000)))
	out = Bid(cross(cur), 1)
	if !strings.Contains(out, "bid placed") {
		t.Fatalf("unexpected outbid output: %s", out)
	}
	if got := balance(bob); got != bobBefore+600_000 {
		t.Fatalf("bob refund wrong: balance %d, want %d", got, bobBefore+600_000)
	}
	_, _, _, _, highest, highestBidder, bids, _, _, _ := GetAuction(1)
	if highest != 700_000 || highestBidder != carol || bids != 2 {
		t.Fatalf("bad state after outbid: highest=%d bidder=%v bids=%d", highest, highestBidder, bids)
	}

	// A bid below the new minimum increment must fail.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 706_999)))
	mustPanic(t, "bid below increment", func() { Bid(cross(cur), 1) })
	// The seller cannot bid on their own auction.
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 800_000)))
	mustPanic(t, "seller self-bid", func() { Bid(cross(cur), 1) })
}

func TestAntiSniping(cur realm, t *testing.T) {
	resetState()
	seller := addrOf("seller-snipe")
	bob := addrOf("bob-snipe")
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))

	testing.SetRealm(testing.NewUserRealm(seller))
	ListTreasure(cross(cur), "Snipebait Bow", "Fine lore.", 500_000, 100) // ends 1100

	testing.SetHeight(1095) // 5 blocks left, inside the window
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 500_000)))
	Bid(cross(cur), 1)
	_, _, _, _, _, _, _, end, _, _ := GetAuction(1)
	if end != 1110 { // end was 1100, extended by +10 blocks
		t.Fatalf("anti-sniping failed: end = %d, want 1110", end)
	}
}

func TestSettleSplit(cur realm, t *testing.T) {
	resetState()
	seller := addrOf("seller-settle")
	bob := addrOf("bob-settle")
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))

	testing.SetRealm(testing.NewUserRealm(seller))
	ListTreasure(cross(cur), "Settleplate Armor", "Fine lore.", 500_000, 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 700_000)))
	Bid(cross(cur), 1)

	// Too early: settle must fail before the end height.
	mustPanic(t, "early settle", func() { Settle(cross(cur), 1) })

	testing.SetHeight(1100)
	sellerBefore := balance(seller)
	out := Settle(cross(cur), 1) // bob settles; anyone may
	if !strings.Contains(out, "settled") {
		t.Fatalf("unexpected settle output: %s", out)
	}
	// 700_000 winning bid: fee 2% = 14_000, proceeds 686_000.
	if got := balance(seller); got != sellerBefore+686_000 {
		t.Fatalf("seller proceeds wrong: %d, want %d", got, sellerBefore+686_000)
	}
	_, settled, volume, tillAmt, _ := GetStats()
	if settled != 1 || volume != 700_000 || tillAmt != 14_000 {
		t.Fatalf("bad stats: settled=%d volume=%d till=%d", settled, volume, tillAmt)
	}
	_, won, spent, _, _, _, _ := GetPatron(bob)
	if won != 1 || spent != 700_000 {
		t.Fatalf("bad winner stats: won=%d spent=%d", won, spent)
	}

	// Double settle must fail.
	mustPanic(t, "double settle", func() { Settle(cross(cur), 1) })
}

func TestSettleNoBids(cur realm, t *testing.T) {
	resetState()
	seller := addrOf("seller-nobids")

	testing.SetRealm(testing.NewUserRealm(seller))
	ListTreasure(cross(cur), "Unsold Umbrella", "Fine lore.", 500_000, 100)
	testing.SetHeight(1200)
	out := Settle(cross(cur), 1)
	if !strings.Contains(out, "no bids") {
		t.Fatalf("unexpected output: %s", out)
	}
	_, _, volume, tillAmt, _ := GetStats()
	if volume != 0 || tillAmt != 0 {
		t.Fatalf("no-bid settle moved money: volume=%d till=%d", volume, tillAmt)
	}
}

func TestCancelRules(cur realm, t *testing.T) {
	resetState()
	seller := addrOf("seller-cancel")
	bob := addrOf("bob-cancel")
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))

	testing.SetRealm(testing.NewUserRealm(seller))
	ListTreasure(cross(cur), "Cancellable Cup", "Fine lore.", 500_000, 100)

	// Non-seller cannot cancel.
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "cancel by stranger", func() { Cancel(cross(cur), 1) })
	// Once a bid lands, cancel is impossible.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 500_000)))
	Bid(cross(cur), 1)
	testing.SetRealm(testing.NewUserRealm(seller))
	mustPanic(t, "cancel with bids", func() { Cancel(cross(cur), 1) })

	// A fresh, bidless auction cancels fine.
	ListTreasure(cross(cur), "Second Cup", "Fine lore.", 500_000, 100)
	out := Cancel(cross(cur), 2)
	if !strings.Contains(out, "cancelled") {
		t.Fatalf("unexpected cancel output: %s", out)
	}
	_, _, _, _, _, _, _, _, status, _ := GetAuction(2)
	if status != statusCancelled {
		t.Fatalf("status = %q, want cancelled", status)
	}
}

func TestWithdrawTill(cur realm, t *testing.T) {
	resetState()
	seller := addrOf("seller-till")
	bob := addrOf("bob-till")
	stranger := addrOf("stranger-till")
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))

	testing.SetRealm(testing.NewUserRealm(seller))
	ListTreasure(cross(cur), "Tillraider Tome", "Fine lore.", 500_000, 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	Bid(cross(cur), 1)
	testing.SetHeight(1100)
	Settle(cross(cur), 1) // fee = 20_000

	testing.SetRealm(testing.NewUserRealm(stranger))
	mustPanic(t, "till by stranger", func() { WithdrawTill(cross(cur)) })

	keeperBefore := balance(keeperTest)
	testing.SetRealm(testing.NewUserRealm(keeperTest))
	out := WithdrawTill(cross(cur))
	if !strings.Contains(out, "till withdrawn") {
		t.Fatalf("unexpected output: %s", out)
	}
	if got := balance(keeperTest); got != keeperBefore+20_000 {
		t.Fatalf("keeper till wrong: %d, want %d", got, keeperBefore+20_000)
	}
	_, _, _, tillAmt, _ := GetStats()
	if tillAmt != 0 {
		t.Fatalf("till not zeroed: %d", tillAmt)
	}
}

func TestRenderPages(cur realm, t *testing.T) {
	resetState()
	seller := addrOf("seller-render")
	bob := addrOf("bob-render")
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))

	testing.SetRealm(testing.NewUserRealm(seller))
	ListTreasure(cross(cur), "Renderhorn", "Fine lore.", 500_000, 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	SetNickname(cross(cur), "Bidder Bob")
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 900_000)))
	Bid(cross(cur), 1)
	testing.SetHeight(1100)
	testing.SetRealm(testing.NewUserRealm(seller))
	Settle(cross(cur), 1)

	board := Render("")
	if !strings.Contains(board, "Gavel & Grail") || !strings.Contains(board, "House ledger") {
		t.Fatalf("board render broken:\n%s", board)
	}
	page := Render("auction/1")
	if !strings.Contains(page, "Renderhorn") || !strings.Contains(page, "Sold to Bidder Bob") {
		t.Fatalf("auction render broken:\n%s", page)
	}
	hall := Render("hall")
	if !strings.Contains(hall, "Bidder Bob") || !strings.Contains(hall, "Record sales") {
		t.Fatalf("hall render broken:\n%s", hall)
	}
	help := Render("help")
	if !strings.Contains(help, "How the house works") {
		t.Fatalf("help render broken")
	}
	if got := Render("nope"); !strings.Contains(got, "Unknown page") {
		t.Fatalf("unknown path mishandled: %s", got)
	}
}
