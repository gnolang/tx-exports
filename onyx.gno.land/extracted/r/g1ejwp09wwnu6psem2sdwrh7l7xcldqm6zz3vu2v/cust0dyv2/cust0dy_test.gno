package cust0dyv2

import (
	"strconv"
	"strings"
	"testing"
	"time"

	"chain"
	"chain/banker"

	core "gno.land/p/arbonomous/cust0dy_core"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Addresses must be computed inside functions, not as package-level vars:
// init-time crypto calls disturb the VM test realm context.
func deployer() address { return testutils.TestAddress("deployer") }
func seller() address   { return testutils.TestAddress("seller") }
func buyer() address    { return testutils.TestAddress("buyer") }
func rando() address    { return testutils.TestAddress("rando") }

func realmAddr() address { return chain.PackageAddress("gno.land/r/arbonomous/cust0dy") }

func resetTestState() {
	listings = avl.Tree{}
	offers = avl.Tree{}
	escrows = avl.Tree{}
	listingSeq, offerSeq, escrowSeq = 0, 0, 0
	admin, arbiter = address(""), address("")
	feesUgnot = 0
}

// testing.SetRealm must run inline in the function that owns the cur being
// crossed; calling it inside a helper mutates the helper frame, not ours.

// attach simulates a user calling with coins attached. The mock VM reports
// OriginSend but does not move coins, so credit the realm explicitly the
// way the chain keeper would before running the call.
func attachCoins(ugnot int64) {
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: ugnot}})
	testing.IssueCoins(realmAddr(), chain.Coins{{Denom: "ugnot", Amount: ugnot}})
}

func balanceOf(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

const price = int64(100_000_000) // 100 GNOT

func setupListing(cur realm, t *testing.T) int {
	testing.SetRealm(testing.NewUserRealm(deployer()))
	ClaimAdmin(cross(cur))
	testing.SetRealm(testing.NewUserRealm(seller()))
	id := List(cross(cur), "domain", "zeta.ai", price)
	uassert.Equal(t, 1, id)
	return id
}

func TestListAndVerify(cur realm, t *testing.T) {
	defer resetTestState()
	id := setupListing(cur, t)

	l := getListing(id)
	uassert.True(t, l.Seller == seller())
	uassert.True(t, l.State == core.ListingOpen)
	uassert.False(t, l.Verified)

	// Verification code is deterministic and binds seller + id.
	c1, c2 := VerificationCode(id), VerificationCode(id)
	uassert.Equal(t, c1, c2)
	uassert.True(t, strings.HasPrefix(c1, "c0_"))

	// Only the arbiter may attest.
	testing.SetRealm(testing.NewUserRealm(rando()))
	uassert.AbortsContains(t, cur, "arbiter only", func() { AttestVerified(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(deployer()))
	AttestVerified(cross(cur), id)
	uassert.True(t, getListing(id).Verified)

	// Bad listings are rejected.
	testing.SetRealm(testing.NewUserRealm(seller()))
	uassert.AbortsContains(t, cur, "invalid asset", func() { List(cross(cur), "domain", "nodot", price) })
	uassert.AbortsContains(t, cur, "unknown asset kind", func() { List(cross(cur), "spaceship", "x.com", price) })
	uassert.AbortsContains(t, cur, "positive", func() { List(cross(cur), "domain", "ok.com", 0) })
}

func TestBuySettleHappyPath(cur realm, t *testing.T) {
	defer resetTestState()
	id := setupListing(cur, t)

	want := core.BuyerTotal(price)

	// Wrong payment rejected. (Aborted calls credit nothing; no attach.)
	testing.SetRealm(testing.NewUserRealm(buyer()))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: want - 1}})
	uassert.AbortsContains(t, cur, "attach exactly", func() { Buy(cross(cur), id) })

	// Correct payment funds the escrow.
	attachCoins(want)
	eid := Buy(cross(cur), id)
	uassert.Equal(t, 1, eid)
	uassert.True(t, getListing(id).State == core.ListingSold)
	e := getEscrow(eid)
	uassert.True(t, e.State == core.StateFunded)
	uassert.Equal(t, want, e.LockedUgnot)
	uassert.Equal(t, want, balanceOf(realmAddr()))

	// Seller cannot settle; only the buyer confirms.
	testing.SetRealm(testing.NewUserRealm(seller()))
	uassert.AbortsContains(t, cur, "buyer only", func() { ConfirmReceived(cross(cur), eid) })
	MarkTransferSubmitted(cross(cur), eid)
	uassert.True(t, e.State == core.StateTransferSubmitted)

	// Timeout refund is gone after transfer submission.
	testing.SetRealm(testing.NewUserRealm(buyer()))
	uassert.AbortsContains(t, cur, "no timeout refund", func() { ClaimTimeoutRefund(cross(cur), eid) })

	sellerBefore := balanceOf(seller())
	ConfirmReceived(cross(cur), eid)
	uassert.True(t, e.State == core.StateCompleted)
	uassert.Equal(t, sellerBefore+core.SellerPayout(price), balanceOf(seller()))
	uassert.Equal(t, core.PlatformCut(price), feesUgnot)

	// Fees only to admin.
	testing.SetRealm(testing.NewUserRealm(rando()))
	uassert.AbortsContains(t, cur, "admin only", func() { WithdrawFees(cross(cur)) })
	adminBefore := balanceOf(deployer())
	testing.SetRealm(testing.NewUserRealm(deployer()))
	WithdrawFees(cross(cur))
	uassert.Equal(t, adminBefore+core.PlatformCut(price), balanceOf(deployer()))
	uassert.Equal(t, int64(0), feesUgnot)
	uassert.Equal(t, int64(0), balanceOf(realmAddr()))
}

func TestTimeoutRefund(cur realm, t *testing.T) {
	defer resetTestState()
	id := setupListing(cur, t)
	want := core.BuyerTotal(price)
	testing.SetRealm(testing.NewUserRealm(buyer()))
	attachCoins(want)
	eid := Buy(cross(cur), id)

	// Too early.
	uassert.AbortsContains(t, cur, "not reached", func() { ClaimTimeoutRefund(cross(cur), eid) })

	// Simulate the window passing, then a full refund (no fees taken).
	getEscrow(eid).FundedAt = time.Now().Add(-RefundWindow - time.Hour)
	buyerBefore := balanceOf(buyer())
	ClaimTimeoutRefund(cross(cur), eid)
	uassert.True(t, getEscrow(eid).State == core.StateRefunded)
	uassert.Equal(t, buyerBefore+want, balanceOf(buyer()))
	uassert.Equal(t, int64(0), feesUgnot)
	uassert.Equal(t, int64(0), balanceOf(realmAddr()))
}

func TestOfferFlowAndDispute(cur realm, t *testing.T) {
	defer resetTestState()
	id := setupListing(cur, t)

	// Offer locks coins; cancelling refunds.
	testing.SetRealm(testing.NewUserRealm(rando()))
	attachCoins(60_000_000)
	oid := MakeOffer(cross(cur), id)
	uassert.Equal(t, int64(60_000_000), balanceOf(realmAddr()))
	CancelOffer(cross(cur), oid)
	uassert.Equal(t, int64(60_000_000), balanceOf(rando()))
	uassert.Equal(t, int64(0), balanceOf(realmAddr()))

	// Buyer offers 80, seller accepts; offers are all-in (no buyer fee).
	testing.SetRealm(testing.NewUserRealm(buyer()))
	attachCoins(80_000_000)
	oid2 := MakeOffer(cross(cur), id)
	uassert.Equal(t, int64(80_000_000), balanceOf(realmAddr()))

	testing.SetRealm(testing.NewUserRealm(seller()))
	eid := AcceptOffer(cross(cur), oid2)
	uassert.True(t, getListing(id).State == core.ListingSold)
	e := getEscrow(eid)
	uassert.Equal(t, int64(80_000_000), e.PriceUgnot)
	uassert.Equal(t, int64(80_000_000), e.LockedUgnot)

	// Buyer disputes; arbiter refunds the buyer in full.
	testing.SetRealm(testing.NewUserRealm(buyer()))
	OpenDispute(cross(cur), eid, "credentials never arrived")
	testing.SetRealm(testing.NewUserRealm(rando()))
	uassert.AbortsContains(t, cur, "arbiter only", func() { ResolveDispute(cross(cur), eid, false) })
	testing.SetRealm(testing.NewUserRealm(deployer()))
	ResolveDispute(cross(cur), eid, false)
	uassert.True(t, e.State == core.StateResolvedBuyer)
	uassert.Equal(t, int64(80_000_000), balanceOf(buyer()))
	uassert.Equal(t, int64(0), feesUgnot)
	uassert.Equal(t, int64(0), balanceOf(realmAddr()))
}

func TestDisputeResolvedForSeller(cur realm, t *testing.T) {
	defer resetTestState()
	id := setupListing(cur, t)
	testing.SetRealm(testing.NewUserRealm(buyer()))
	attachCoins(core.BuyerTotal(price))
	eid := Buy(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(seller()))
	MarkTransferSubmitted(cross(cur), eid)
	OpenDispute(cross(cur), eid, "buyer went silent after registrar push")
	testing.SetRealm(testing.NewUserRealm(deployer()))
	sBefore := balanceOf(seller())
	ResolveDispute(cross(cur), eid, true)
	e := getEscrow(eid)
	uassert.True(t, e.State == core.StateResolvedSeller)
	uassert.Equal(t, sBefore+core.SellerPayout(price), balanceOf(seller()))
	uassert.Equal(t, core.PlatformCut(price), feesUgnot)
}

func TestGuards(cur realm, t *testing.T) {
	defer resetTestState()
	id := setupListing(cur, t)

	// Second ClaimAdmin fails.
	testing.SetRealm(testing.NewUserRealm(rando()))
	uassert.AbortsContains(t, cur, "already claimed", func() { ClaimAdmin(cross(cur)) })

	// Cannot buy your own listing.
	testing.SetRealm(testing.NewUserRealm(seller()))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: core.BuyerTotal(price)}})
	uassert.AbortsContains(t, cur, "your own listing", func() { Buy(cross(cur), id) })

	// Cannot cancel someone else's listing.
	testing.SetRealm(testing.NewUserRealm(rando()))
	uassert.AbortsContains(t, cur, "not your listing", func() { CancelListing(cross(cur), id) })

	// Seller can cancel an open listing.
	testing.SetRealm(testing.NewUserRealm(seller()))
	CancelListing(cross(cur), id)
	uassert.True(t, getListing(id).State == core.ListingCancelled)

	// Buying a cancelled listing fails.
	testing.SetRealm(testing.NewUserRealm(buyer()))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: core.BuyerTotal(price)}})
	uassert.AbortsContains(t, cur, "not open", func() { Buy(cross(cur), id) })
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()
	id := setupListing(cur, t)
	testing.SetRealm(testing.NewUserRealm(buyer()))
	attachCoins(core.BuyerTotal(price))
	eid := Buy(cross(cur), id)

	home := Render("")
	uassert.True(t, strings.Contains(home, "Order book"))
	lp := Render("l/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(lp, "zeta.ai"))
	uassert.True(t, strings.Contains(lp, "sold"))
	dr := Render("e/" + strconv.Itoa(eid))
	uassert.True(t, strings.Contains(dr, "payment locked"))
	uassert.True(t, strings.Contains(dr, "funded"))
	pf := Render("u/" + seller().String())
	uassert.True(t, strings.Contains(pf, "zeta.ai"))
}
