package auction

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	testAdmin = testutils.TestAddress("auadmin")
	sam       = testutils.TestAddress("ausam")   // a seller
	alice     = testutils.TestAddress("aualice") // a bidder
	bob       = testutils.TestAddress("aubob")   // a bidder
	carol     = testutils.TestAddress("aucarol") // a third party / outsider
)

// Harness facts, carried from the sibling suites: init runs with an empty
// origin context; the banker resets between tests while realm globals persist
// (nextID, auctions, the ledger AND `locked`), so conservation is asserted in
// DELTA form after re-seeding the carried Held = locked + Liabilities;
// testing.SetRealm arms only the frame that calls it; testing.SkipHeights WIPES
// the origin/realm context, so every call after it re-arms.
func init() {
	admin = testAdmin
	feeRecipient = testAdmin
	self = chain.PackageAddress("gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/auction/v2")
}

type baseline struct{ held, locked, users, fees int64 }

// begin re-seeds the realm's coins to the invariant Held == locked +
// Liabilities (the banker reset to 0 between tests, but `locked` and the ledger
// persist), then snapshots.
func begin() baseline {
	if want := Locked() + Liabilities(); want > 0 {
		testing.IssueCoins(Address(), ugnot(want))
	}
	return snap()
}
func snap() baseline {
	return baseline{held: Held(), locked: Locked(), users: ledger.UsersTotal(), fees: FeesAccrued()}
}

// conserved asserts ΔHeld == ΔLocked + ΔUsers + ΔFees + extraSurplus and the
// ledger identity Liabilities == Users + Fees.
func (b baseline) conserved(t *testing.T, extraSurplus int64) {
	t.Helper()
	dH := Held() - b.held
	dL := Locked() - b.locked
	dU := ledger.UsersTotal() - b.users
	dF := FeesAccrued() - b.fees
	if dH != dL+dU+dF+extraSurplus {
		t.Fatalf("conservation violated: ΔH=%d ΔL=%d ΔU=%d ΔF=%d ΔS=%d", dH, dL, dU, dF, extraSurplus)
	}
	if Liabilities() != ledger.UsersTotal()+FeesAccrued() {
		t.Fatalf("Liabilities() = %d, want U+F", Liabilities())
	}
}

func coinsOf(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, Denom) }
func ugnot(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin(Denom, n)) }

func createAs(cur realm, seller address, lot string, reserve, duration, antiSnipe int64) int64 {
	testing.SetRealm(testing.NewUserRealm(seller))
	testing.SetOriginCaller(seller)
	testing.SetOriginSend(nil)
	return CreateAuction(cross(cur), lot, reserve, duration, antiSnipe)
}

// bidAs places a bid (chain-faithful: staged envelope AND coins landed on the
// realm, as a -send does before the body runs).
func bidAs(cur realm, bidder address, id, amount int64) {
	testing.SetRealm(testing.NewUserRealm(bidder))
	testing.SetOriginCaller(bidder)
	testing.SetOriginSend(ugnot(amount))
	testing.IssueCoins(Address(), ugnot(amount))
	Bid(cross(cur), id)
}

func closeAs(cur realm, who address, id int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	Close(cross(cur), id)
}

func claimAllAs(cur realm, who address) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
}

// --- create + first bid escrows ---

func TestCreateAndFirstBidEscrows(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, sam, "a rare lot", 0, 1000, 0)
	seller, reserve, high, _, _, feeBps, _, highBidder, status := AuctionInfo(id)
	uassert.Equal(t, sam, seller)
	uassert.Equal(t, int64(0), reserve)
	uassert.Equal(t, int64(0), high)
	uassert.Equal(t, AuctionOpen, status)
	uassert.Equal(t, address(""), highBidder)
	_ = feeBps

	lockedBefore := Locked()
	bidAs(cur, alice, id, 500_000)
	_, _, high2, _, _, _, _, highBidder2, _ := AuctionInfo(id)
	uassert.Equal(t, int64(500_000), high2)
	uassert.Equal(t, alice, highBidder2)
	uassert.Equal(t, lockedBefore+500_000, Locked()) // the high bid is escrowed
	uassert.Equal(t, alice, HighBidder(id))
	// Still before end, so there is no winner yet.
	uassert.Equal(t, address(""), Winner(id))
	b.conserved(t, 0)
}

// --- outbid refunds the previous bidder as a pull-claimable balance ---

func TestOutbidRefundsPreviousBidder(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, sam, "contested lot", 0, 1000, 0)
	bidAs(cur, alice, id, 400_000)
	lockedAfterFirst := Locked()

	// Bob outbids. Alice's full 400,000 becomes claimable; locked tracks bob's bid.
	bidAs(cur, bob, id, 600_000)
	uassert.Equal(t, int64(400_000), ClaimableOf(alice)) // full refund, no fee
	uassert.Equal(t, bob, HighBidder(id))
	uassert.Equal(t, lockedAfterFirst-400_000+600_000, Locked())
	b.conserved(t, 0)

	// Alice pulls her refund back out.
	aliceBefore := coinsOf(alice)
	claimAllAs(cur, alice)
	uassert.Equal(t, aliceBefore+400_000, coinsOf(alice))
	uassert.Equal(t, int64(0), ClaimableOf(alice))
	b.conserved(t, 0)
}

// --- the 5% minimum increment ---

func TestMinIncrementEnforced(cur realm, t *testing.T) {
	id := createAs(cur, sam, "increment lot", 0, 1000, 0)
	bidAs(cur, alice, id, 1_000_000)
	// ceil(1,000,000 * 500 / 10000) = 50,000, so the minimum next bid is 1,050,000.
	uassert.Equal(t, int64(1_050_000), MinNextBid(id))
	// One below is refused.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(ugnot(1_049_999))
	testing.IssueCoins(Address(), ugnot(1_049_999))
	uassert.AbortsContains(t, cur, "below the minimum next bid", func() {
		Bid(cross(cur), id)
	})
	// Exactly the minimum is accepted.
	bidAs(cur, bob, id, 1_050_000)
	uassert.Equal(t, bob, HighBidder(id))
}

// --- reserve price as the first-bid floor ---

func TestReserveFloor(cur realm, t *testing.T) {
	id := createAs(cur, sam, "reserved lot", 500_000, 1000, 0)
	uassert.Equal(t, int64(500_000), MinNextBid(id)) // reserve is the floor with no bids
	// Below reserve refused.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(499_999))
	testing.IssueCoins(Address(), ugnot(499_999))
	uassert.AbortsContains(t, cur, "below the minimum next bid", func() {
		Bid(cross(cur), id)
	})
	// At the reserve, accepted.
	bidAs(cur, alice, id, 500_000)
	uassert.Equal(t, alice, HighBidder(id))

	// With no reserve, the floor is the dust minimum MinBid.
	id2 := createAs(cur, sam, "unreserved lot", 0, 1000, 0)
	uassert.Equal(t, MinBid, MinNextBid(id2))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(MinBid - 1))
	testing.IssueCoins(Address(), ugnot(MinBid-1))
	uassert.AbortsContains(t, cur, "below the minimum next bid", func() {
		Bid(cross(cur), id2)
	})
}

// --- the seller may not bid on their own auction (anti-shill) ---

func TestSellerCannotBid(cur realm, t *testing.T) {
	id := createAs(cur, sam, "sellers own lot", 0, 1000, 0)
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(ugnot(100_000))
	testing.IssueCoins(Address(), ugnot(100_000))
	uassert.AbortsContains(t, cur, "seller cannot bid", func() {
		Bid(cross(cur), id)
	})
}

// --- bids after the end height are rejected until Close runs ---

func TestBidAfterEndRejected(cur realm, t *testing.T) {
	id := createAs(cur, sam, "expiring lot", 0, MinDuration, 0)
	testing.SkipHeights(MinDuration + 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(100_000))
	testing.IssueCoins(Address(), ugnot(100_000))
	uassert.AbortsContains(t, cur, "auction has ended", func() {
		Bid(cross(cur), id)
	})
}

// --- Close with a winner settles the seller net of the fee ---

func TestCloseWithWinnerSettlesSeller(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 250) // 2.5%, snapshotted into the next auction

	id := createAs(cur, sam, "winning lot", 0, MinDuration, 0)
	bidAs(cur, alice, id, 800_000)
	bidAs(cur, bob, id, 1_000_000) // alice refunded 800,000; locked == 1,000,000

	testing.SkipHeights(MinDuration + 1)
	// Permissionless: a third party closes it.
	closeAs(cur, carol, id)

	uassert.Equal(t, AuctionSettled, Status(id))
	uassert.Equal(t, bob, Winner(id))
	// Seller credited 1,000,000 net of 2.5% = 975,000; fee pot +25,000.
	uassert.Equal(t, int64(975_000), ClaimableOf(sam))
	uassert.Equal(t, int64(25_000), FeesAccrued())
	uassert.Equal(t, int64(0), Locked()-b.locked) // the winner's bid left the locked bucket
	// The winner paid — no refund is owed to them.
	uassert.Equal(t, int64(0), ClaimableOf(bob))
	// A second Close is refused.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "auction is settled", func() { Close(cross(cur), id) })

	// Drain everyone and close to a zero delta.
	claimAllAs(cur, alice) // the outbid refund
	claimAllAs(cur, sam)   // the proceeds
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	WithdrawFees(cross(cur))
	b.conserved(t, 0)
	uassert.Equal(t, Locked()+Liabilities(), Held()) // invariant holds exactly after the drain

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
}

// --- Close with no bids closes the auction with nothing to settle ---

func TestCloseNoBids(cur realm, t *testing.T) {
	id := createAs(cur, sam, "unwanted lot", 0, MinDuration, 0)
	testing.SkipHeights(MinDuration + 1)
	closeAs(cur, carol, id)
	uassert.Equal(t, AuctionClosed, Status(id))
	uassert.Equal(t, address(""), Winner(id))
}

// --- Close before the end is refused ---

func TestCloseBeforeEndRejected(cur realm, t *testing.T) {
	id := createAs(cur, sam, "still-open lot", 0, 1000, 0)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "auction has not ended", func() { Close(cross(cur), id) })
}

// --- a bid inside the anti-snipe window extends the end ---

func TestAntiSnipeExtendsEnd(cur realm, t *testing.T) {
	id := createAs(cur, sam, "sniped lot", 0, 100, 50) // 100-block run, 50-block anti-snipe
	endBefore := EndHeight(id)
	// A bid well before the window does NOT extend (100 blocks left >= 50).
	bidAs(cur, alice, id, 100_000)
	uassert.Equal(t, endBefore, EndHeight(id))
	// Move to within the window (40 blocks left < 50) and bid again.
	testing.SkipHeights(60)
	bidAs(cur, bob, id, 200_000)
	endAfter := EndHeight(id)
	uassert.True(t, endAfter > endBefore)
	uassert.Equal(t, Height()+50, endAfter) // extended to now + antiSnipe
}

// --- Cancel is seller-only and only before any bid ---

func TestCancelBeforeBidOnly(cur realm, t *testing.T) {
	id := createAs(cur, sam, "cancellable lot", 0, 1000, 0)
	// A non-seller cannot cancel.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "only the seller may cancel", func() { Cancel(cross(cur), id) })
	// The seller cancels an un-bid auction.
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	Cancel(cross(cur), id)
	uassert.Equal(t, AuctionCancelled, Status(id))

	// A bid on the cancelled auction is refused by the status guard.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(100_000))
	testing.IssueCoins(Address(), ugnot(100_000))
	uassert.AbortsContains(t, cur, "auction is cancelled", func() { Bid(cross(cur), id) })

	// Once a bid stands, Cancel is refused.
	id2 := createAs(cur, sam, "bid-upon lot", 0, 1000, 0)
	bidAs(cur, alice, id2, 100_000)
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "cannot cancel after a bid", func() { Cancel(cross(cur), id2) })
}

// --- non-payable paths refuse attached coins ---

func TestNonPayablePathsRefuseCoins(cur realm, t *testing.T) {
	id := createAs(cur, sam, "no-coins lot", 0, 1000, 0)
	// Close with coins attached.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { Close(cross(cur), id) })
	// Cancel with coins attached.
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { Cancel(cross(cur), id) })
	// ClaimAll with coins attached.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() { ClaimAll(cross(cur)) })
	// CreateAuction with coins attached.
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, "does not accept coins", func() {
		CreateAuction(cross(cur), "x", 0, 1000, 0)
	})
}

// --- create-time validation ---

func TestCreateValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "lot description must be", func() {
		CreateAuction(cross(cur), "", 0, 1000, 0)
	})
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "reserve must be", func() {
		CreateAuction(cross(cur), "lot", 1, 1000, 0) // 1 is below MinBid and non-zero
	})
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "durationBlocks must be", func() {
		CreateAuction(cross(cur), "lot", 0, MinDuration-1, 0)
	})
	testing.SetRealm(testing.NewUserRealm(sam))
	testing.SetOriginCaller(sam)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "antiSnipe must be", func() {
		CreateAuction(cross(cur), "lot", 0, 1000, MaxAntiSnipe+1)
	})
}

// --- per-seller quota boundary ---

func TestPerSellerQuotaBoundary(cur realm, t *testing.T) {
	who := testutils.TestAddress("auquota")
	for i := int64(0); i < MaxAuctionsPerSeller; i++ {
		createAs(cur, who, "lot", 0, MinDuration, 0)
	}
	uassert.Equal(t, int64(MaxAuctionsPerSeller), AuctionsOf(who))
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "per-seller auction limit reached", func() {
		CreateAuction(cross(cur), "one too many", 0, MinDuration, 0)
	})
}

// --- admin surface: authorization, fee cap, two-step transfer ---

func TestAdminSurface(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "admin only", func() { SetFeeBps(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "fee must be", func() { SetFeeBps(cross(cur), MaxFeeBps+1) })
	// two-step transfer
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), bob)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "no admin transfer staged", func() { AcceptAdmin(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	AcceptAdmin(cross(cur))
	uassert.Equal(t, bob, Admin())
	// hand it back
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	AcceptAdmin(cross(cur))
	uassert.Equal(t, testAdmin, Admin())
}

// --- Sweep reserves BOTH the escrowed bids and the ledger liabilities ---

func TestSweepReservesLockedAndLiabilities(cur realm, t *testing.T) {
	b := begin()
	// An OPEN auction with a standing bid: its high bid is escrowed in `locked`.
	id := createAs(cur, sam, "open escrow lot", 0, 1000, 0)
	bidAs(cur, alice, id, 700_000)
	// A settled auction leaves a claimable proceeds balance in the ledger.
	id2 := createAs(cur, sam, "settled lot", 0, MinDuration, 0)
	bidAs(cur, bob, id2, 300_000)
	testing.SkipHeights(MinDuration + 1)
	closeAs(cur, carol, id2) // sam credited 300,000 (fee 0)

	lockedNow := Locked()
	liabNow := Liabilities()
	uassert.True(t, lockedNow >= 700_000)
	uassert.True(t, liabNow >= 300_000)

	// Out-of-band surplus arrives (a raw transfer outside any entrypoint).
	testing.IssueCoins(Address(), ugnot(55_000))
	recipBefore := coinsOf(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SweepDenom(cross(cur), Denom)

	// Only the 55,000 surplus moved; the escrowed bid and the proceeds are both
	// untouched, and Held is back to exactly locked + Liabilities.
	uassert.Equal(t, recipBefore+55_000, coinsOf(testAdmin))
	uassert.Equal(t, lockedNow, Locked())
	uassert.Equal(t, liabNow, Liabilities())
	uassert.Equal(t, Locked()+Liabilities(), Held())
	b.conserved(t, 0)
}

// --- Render smoke ---

func TestRenderSmoke(cur realm, t *testing.T) {
	id := createAs(cur, sam, "render lot", 250_000, 1000, 0)
	bidAs(cur, alice, id, 300_000)
	home := Render("")
	if !strings.Contains(home, "auction — ascending auctions") {
		t.Fatalf("home header missing:\n%s", home)
	}
	if !strings.Contains(home, "| "+itoa(id)+" |") {
		t.Fatalf("auction row missing:\n%s", home)
	}
	page := Render("auction/" + itoa(id))
	if !strings.Contains(page, "render lot") {
		t.Fatalf("auction page must show the lot:\n%s", page)
	}
	if !strings.Contains(page, "minimum next bid") {
		t.Fatalf("open auction page must show the minimum next bid:\n%s", page)
	}
	if !strings.Contains(Render("nope"), "unknown path") {
		t.Fatalf("unknown path must say so")
	}
}
