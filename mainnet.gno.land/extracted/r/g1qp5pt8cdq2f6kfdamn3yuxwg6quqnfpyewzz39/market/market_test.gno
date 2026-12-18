package market

import (
	"strings"
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	testAdmin = testutils.TestAddress("marketadmin")
	seller1   = testutils.TestAddress("mseller1")
	seller2   = testutils.TestAddress("mseller2")
	buyer1    = testutils.TestAddress("mbuyer1")
	buyer2    = testutils.TestAddress("mbuyer2")
	mallory   = testutils.TestAddress("mmallory")
)

// Established harness facts: init runs with empty origin context (seed
// deploy captures); banker resets per test while realm globals persist
// (delta-form conservation after re-seeding carried liabilities);
// SetRealm affects only the calling frame.
func init() {
	admin = testAdmin
	feeRecipient = testAdmin
	self = chain.PackageAddress("gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/market")
}

type baseline struct{ held, users, fees int64 }

func begin() baseline {
	if l := Liabilities(); l > 0 {
		testing.IssueCoins(Address(), ugnot(l))
	}
	return baseline{held: Held(), users: UsersTotal(), fees: FeesAccrued()}
}

func snap() baseline {
	return baseline{held: Held(), users: UsersTotal(), fees: FeesAccrued()}
}

// conserved asserts ΔH == ΔU + ΔF + extraSurplus (no listing term:
// listings hold no value by construction).
func (b baseline) conserved(t *testing.T, extraSurplus int64) {
	t.Helper()
	dH := Held() - b.held
	dU := UsersTotal() - b.users
	dF := FeesAccrued() - b.fees
	if dH != dU+dF+extraSurplus {
		t.Fatalf("conservation violated: ΔH=%d ΔU=%d ΔF=%d ΔS=%d", dH, dU, dF, extraSurplus)
	}
	if Liabilities() != UsersTotal()+FeesAccrued() {
		t.Fatalf("Liabilities() = %d, want U+F", Liabilities())
	}
}

// appInvariant: every sold listing has a buyer and reconstructs
// proceeds + fee == price at its snapshot; active/cancelled have none.
func appInvariant(t *testing.T) {
	t.Helper()
	var zero address
	for id := int64(1); id <= NumListings(); id++ {
		_, _, price, snapBps, status, buyer := ListingInfo(id)
		switch status {
		case StatusSold:
			if buyer == zero {
				t.Fatalf("sold listing %d has no buyer", id)
			}
			p, fee, toSeller := Quote(id)
			if p != price || fee+toSeller != price || fee > price {
				t.Fatalf("listing %d split broken: %d + %d != %d (bps %d)", id, fee, toSeller, price, snapBps)
			}
		default:
			if buyer != zero {
				t.Fatalf("%s listing %d has a buyer", status, id)
			}
		}
	}
}

func coinsOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

func ugnot(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(Denom, n))
}

// listAs creates a listing (non-payable: envelope explicitly cleared).
func listAs(cur realm, from address, title, desc string, price int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(nil)
	return CreateListing(cross(cur), title, desc, price, MaxFeeBps)
}

// buyAs performs a chain-faithful purchase: envelope staged AND landed.
func buyAs(cur realm, from address, id, pay int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(ugnot(pay))
	testing.IssueCoins(Address(), ugnot(pay))
	Buy(cross(cur), id)
}

func TestInitialConfig(t *testing.T) {
	if Admin() != testAdmin || FeeRecipient() != testAdmin {
		t.Fatal("seeded roles mismatch")
	}
	var zero address
	if PendingAdmin() != zero {
		t.Fatal("pending admin not zero")
	}
	if FeeBps() != 0 || NumListings() != 0 || Held() != 0 || Liabilities() != 0 {
		t.Fatal("initial state not zero")
	}
	if Address() == zero {
		t.Fatal("realm address is zero")
	}
}

func TestCreateListing(cur realm, t *testing.T) {
	b := begin()
	id := listAs(cur, seller1, "vintage keyboard", "clacky and loved", 250000)
	if id != 1 {
		t.Fatalf("first id = %d", id)
	}
	seller, title, price, snapBps, status, buyer := ListingInfo(id)
	var zero address
	if seller != seller1 || title != "vintage keyboard" || price != 250000 ||
		snapBps != 0 || status != StatusActive || buyer != zero {
		t.Fatalf("fields wrong: %v %q %d %d %s %v", seller, title, price, snapBps, status, buyer)
	}
	if Description(id) != "clacky and loved" {
		t.Fatal("description mismatch")
	}
	p, fee, toSeller := Quote(id)
	if p != 250000 || fee != 0 || toSeller != 250000 {
		t.Fatalf("Quote = %d/%d/%d", p, fee, toSeller)
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestCreateRejects(cur realm, t *testing.T) {
	b := begin()

	// Non-payable: an attached envelope is refused, not stranded.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(ugnot(50))
	uassert.AbortsWithMessage(t, cur, "this function does not accept coins", func() {
		CreateListing(cross(cur), "sneaky", "d", 100, MaxFeeBps)
	})

	stage := func() {
		testing.SetRealm(testing.NewUserRealm(mallory))
		testing.SetOriginSend(nil)
	}
	stage()
	uassert.AbortsContains(t, cur, "title must be", func() {
		CreateListing(cross(cur), "", "d", 100, MaxFeeBps)
	})
	stage()
	uassert.AbortsContains(t, cur, "title may only contain", func() {
		CreateListing(cross(cur), "[x](y)", "d", 100, MaxFeeBps)
	})
	stage()
	uassert.AbortsContains(t, cur, "description must be", func() {
		CreateListing(cross(cur), "ok", "", 100, MaxFeeBps)
	})
	long := ""
	for i := 0; i <= MaxDescLen; i++ {
		long += "x"
	}
	stage()
	uassert.AbortsContains(t, cur, "description must be", func() {
		CreateListing(cross(cur), "ok", long, 100, MaxFeeBps)
	})
	stage()
	uassert.AbortsContains(t, cur, "price must be at least", func() {
		CreateListing(cross(cur), "ok", "d", 0, MaxFeeBps)
	})
	stage()
	uassert.AbortsContains(t, cur, "price must be at least", func() {
		CreateListing(cross(cur), "ok", "d", -5, MaxFeeBps)
	})

	if NumListings() != 1 {
		t.Fatal("rejected creations mutated state")
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestSellerFeeCeiling(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 300)

	// Below the seller's ceiling: rejected.
	testing.SetRealm(testing.NewUserRealm(seller1))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "exceeds the seller's maximum", func() {
		CreateListing(cross(cur), "ceiling reject", "d", 1000, 250)
	})

	// At the ceiling: accepted with the live fee snapshotted.
	testing.SetRealm(testing.NewUserRealm(seller1))
	testing.SetOriginCaller(seller1)
	testing.SetOriginSend(nil)
	id := CreateListing(cross(cur), "ceiling ok", "d", 1000, 300)
	if _, _, _, snapBps, _, _ := ListingInfo(id); snapBps != 300 {
		t.Fatalf("snapshot = %d, want 300", snapBps)
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
	// Cleanup: cancel so later invariant sweeps stay simple.
	testing.SetRealm(testing.NewUserRealm(seller1))
	testing.SetOriginSend(nil)
	CancelListing(cross(cur), id)
	appInvariant(t)
	b.conserved(t, 0)
}

func TestBuyFlowAndSnapshot(cur realm, t *testing.T) {
	b := begin()
	// Fee 250 at listing time; the sale must charge 250 even after the
	// admin drops the fee to 0 (award-time race closed), and the buyer
	// pays the price either way.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 250)
	testing.SetRealm(testing.NewUserRealm(seller2))
	testing.SetOriginCaller(seller2)
	testing.SetOriginSend(nil)
	id := CreateListing(cross(cur), "snapshot sale", "d", 100000, 250)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)

	// Exact-price rule: under- and overpayment abort.
	testing.SetRealm(testing.NewUserRealm(buyer1))
	testing.SetOriginSend(ugnot(99999))
	uassert.AbortsContains(t, cur, "send exactly the listed price", func() {
		Buy(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(buyer1))
	testing.SetOriginSend(ugnot(100001))
	uassert.AbortsContains(t, cur, "send exactly the listed price", func() {
		Buy(cross(cur), id)
	})

	// Self-purchase rejected.
	testing.SetRealm(testing.NewUserRealm(seller2))
	testing.SetOriginSend(ugnot(100000))
	uassert.AbortsWithMessage(t, cur, "the seller cannot buy their own listing", func() {
		Buy(cross(cur), id)
	})

	// Code-realm buyer rejected by the receipt guard.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	testing.SetOriginSend(ugnot(100000))
	uassert.AbortsContains(t, cur, "direct EOA call", func() {
		Buy(cross(cur), id)
	})

	if UsersTotal() != b.users || FeesAccrued() != b.fees {
		t.Fatal("rejected purchases mutated the ledger")
	}

	// The real purchase: snapshot 250 bps -> fee 2500, proceeds 97500.
	buyAs(cur, buyer1, id, 100000)
	if got := BalanceOf(seller2); got != 97500 {
		t.Fatalf("seller proceeds = %d, want 97500 (snapshot!)", got)
	}
	if got := FeesAccrued() - b.fees; got != 2500 {
		t.Fatalf("fee = %d, want 2500", got)
	}
	_, _, _, _, status, buyer := ListingInfo(id)
	if status != StatusSold || buyer != buyer1 {
		t.Fatalf("after sale: %s/%v", status, buyer)
	}
	appInvariant(t)
	b.conserved(t, 0)

	// A listing must not be purchased twice; terminal transitions hold.
	testing.SetRealm(testing.NewUserRealm(buyer2))
	testing.SetOriginSend(ugnot(100000))
	uassert.AbortsWithMessage(t, cur, "listing is not active", func() {
		Buy(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(seller2))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "listing is not active", func() {
		CancelListing(cross(cur), id)
	})

	// Settlement: the seller claims; nobody else can.
	testing.SetRealm(testing.NewUserRealm(buyer1))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "nothing to claim", func() {
		ClaimAll(cross(cur))
	})
	before := coinsOf(seller2)
	testing.SetRealm(testing.NewUserRealm(seller2))
	testing.SetOriginCaller(seller2)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	if got := coinsOf(seller2) - before; got != 97500 {
		t.Fatalf("seller received %d, want 97500", got)
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestCancelAuthAndTerminal(cur realm, t *testing.T) {
	b := begin()
	id := listAs(cur, seller1, "cancel target", "d", 5000)

	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the seller may cancel", func() {
		CancelListing(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the seller may cancel", func() {
		CancelListing(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(seller1))
	testing.SetOriginSend(nil)
	CancelListing(cross(cur), id)
	if _, _, _, _, status, _ := ListingInfo(id); status != StatusCancelled {
		t.Fatalf("status = %s", status)
	}
	// Cancelled is terminal: no re-cancel, no purchase.
	testing.SetRealm(testing.NewUserRealm(seller1))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "listing is not active", func() {
		CancelListing(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(buyer1))
	testing.SetOriginSend(ugnot(5000))
	uassert.AbortsWithMessage(t, cur, "listing is not active", func() {
		Buy(cross(cur), id)
	})
	// Unknown id.
	testing.SetRealm(testing.NewUserRealm(buyer1))
	testing.SetOriginSend(ugnot(5000))
	uassert.AbortsWithMessage(t, cur, "unknown listing id", func() {
		Buy(cross(cur), 999)
	})
	appInvariant(t)
	b.conserved(t, 0)
}

func TestRealmSellerListsAndClaims(cur realm, t *testing.T) {
	b := begin()
	// A code realm lists (no receipt needed to sell) and later claims
	// its proceeds under its own address.
	realmSeller := chain.PackageAddress("gno.land/r/demo/attacker")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	testing.SetOriginSend(nil)
	id := CreateListing(cross(cur), "realm goods", "sold by a realm", 40000, MaxFeeBps)

	buyAs(cur, buyer2, id, 40000)
	if BalanceOf(realmSeller) != 40000 {
		t.Fatalf("realm seller proceeds = %d", BalanceOf(realmSeller))
	}
	before := coinsOf(realmSeller)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	if got := coinsOf(realmSeller) - before; got != 40000 {
		t.Fatalf("realm seller received %d", got)
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestClaimInvalidAndNoSend(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "feeledger: amount must be positive", func() {
		Claim(cross(cur), 0)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "feeledger: insufficient balance", func() {
		Claim(cross(cur), 7)
	})
	// Non-payable surfaces refuse coins (one representative per class).
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(ugnot(9))
	uassert.AbortsWithMessage(t, cur, "this function does not accept coins", func() {
		ClaimAll(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(ugnot(9))
	uassert.AbortsWithMessage(t, cur, "this function does not accept coins", func() {
		SetFeeBps(cross(cur), 1)
	})
	testing.SetRealm(testing.NewUserRealm(seller1))
	testing.SetOriginSend(ugnot(9))
	uassert.AbortsWithMessage(t, cur, "this function does not accept coins", func() {
		CancelListing(cross(cur), 1)
	})
	b.conserved(t, 0)
}

func TestFeeAdministrationAuth(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "admin only", func() { SetFeeBps(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "admin only", func() { SetFeeRecipient(cross(cur), mallory) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "admin only", func() { TransferAdmin(cross(cur), mallory) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the fee recipient may withdraw fees", func() {
		WithdrawFees(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "fee bps out of range", func() { SetFeeBps(cross(cur), -1) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "fee bps out of range", func() { SetFeeBps(cross(cur), MaxFeeBps+1) })
	var zero address
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "empty fee recipient", func() { SetFeeRecipient(cross(cur), zero) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "empty admin address", func() { TransferAdmin(cross(cur), zero) })
	b.conserved(t, 0)
}

func TestTwoStepAdminHandoff(cur realm, t *testing.T) {
	var zero address
	// Nobody can accept when nothing is staged.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "caller is not the staged admin", func() {
		AcceptAdmin(cross(cur))
	})

	// Stage buyer1; a typo'd stage is harmless — admin keeps power and
	// can re-stage (overwrite) to buyer2.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), buyer1)
	if PendingAdmin() != buyer1 || Admin() != testAdmin {
		t.Fatal("staging changed the live admin")
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 1) // old admin still governs
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), buyer2)
	if PendingAdmin() != buyer2 {
		t.Fatal("re-stage did not overwrite")
	}

	// Only the staged address may accept.
	testing.SetRealm(testing.NewUserRealm(buyer1))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "caller is not the staged admin", func() {
		AcceptAdmin(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(buyer2))
	testing.SetOriginSend(nil)
	AcceptAdmin(cross(cur))
	if Admin() != buyer2 || PendingAdmin() != zero {
		t.Fatal("handoff incomplete")
	}
	// Old admin is out; new admin hands back via the same 2-step.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "admin only", func() { SetFeeBps(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(buyer2))
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	AcceptAdmin(cross(cur))
	if Admin() != testAdmin {
		t.Fatal("admin not restored")
	}
}

func TestFeesAndRecipientLifecycle(cur realm, t *testing.T) {
	b := begin()
	// Accrue exactly 1000: sell 10000 at 1000 bps.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 1000)
	testing.SetRealm(testing.NewUserRealm(seller1))
	testing.SetOriginCaller(seller1)
	testing.SetOriginSend(nil)
	id := CreateListing(cross(cur), "fee builder", "d", 10000, 1000)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
	buyAs(cur, buyer1, id, 10000)

	potCarried := FeesAccrued() - b.fees
	if potCarried != 1000 {
		t.Fatalf("fee accrued = %d, want 1000", potCarried)
	}

	// Repoint recipient: pot follows the role.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeRecipient(cross(cur), buyer2)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the fee recipient may withdraw fees", func() {
		WithdrawFees(cross(cur))
	})
	pot := FeesAccrued()
	before := coinsOf(buyer2)
	testing.SetRealm(testing.NewUserRealm(buyer2))
	testing.SetOriginCaller(buyer2)
	testing.SetOriginSend(nil)
	WithdrawFees(cross(cur))
	if got := coinsOf(buyer2) - before; got != pot {
		t.Fatalf("recipient received %d, want %d", got, pot)
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeRecipient(cross(cur), testAdmin)
	// Empty pot fails closed.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "no fees accrued", func() {
		WithdrawFees(cross(cur))
	})

	// Seller drains.
	testing.SetRealm(testing.NewUserRealm(seller1))
	testing.SetOriginCaller(seller1)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestSweepAndForeignDenoms(cur realm, t *testing.T) {
	b := begin()
	// Live liability that the sweep must reserve.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
	id := listAs(cur, seller2, "sweep era goods", "d", 7000)
	buyAs(cur, buyer1, id, 7000)

	testing.IssueCoins(Address(), ugnot(3333))
	testing.IssueCoins(Address(), chain.NewCoins(chain.NewCoin("mjunk", 21)))
	b.conserved(t, 3333)
	if Surplus() != 3333 {
		t.Fatalf("Surplus = %d", Surplus())
	}

	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the fee recipient may sweep surplus", func() {
		SweepDenom(cross(cur), Denom)
	})

	usersBefore := UsersTotal()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SweepDenom(cross(cur), Denom)
	if Surplus() != 0 || UsersTotal() != usersBefore {
		t.Fatal("sweep touched reserved proceeds")
	}
	jBefore := banker.NewReadonlyBanker().GetCoin(testAdmin, "mjunk")
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SweepDenom(cross(cur), "mjunk")
	if banker.NewReadonlyBanker().GetCoin(testAdmin, "mjunk")-jBefore != 21 {
		t.Fatal("foreign denom not swept")
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "no surplus to sweep", func() {
		SweepDenom(cross(cur), Denom)
	})

	testing.SetRealm(testing.NewUserRealm(seller2))
	testing.SetOriginCaller(seller2)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestBuyOverflowLeavesListingActive(cur realm, t *testing.T) {
	// Ledger saturation: a failed Buy leaves the listing Active and
	// the buyer's coins revert (envelope-staged, no bank mint).
	const maxInt64 = int64(1<<63 - 1)
	b := snap()
	sMax := testutils.TestAddress("msellerMax")
	bMax := testutils.TestAddress("mbuyerMax")

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)

	big := maxInt64 - Liabilities() - 50
	testing.SetRealm(testing.NewUserRealm(sMax))
	testing.SetOriginCaller(sMax)
	testing.SetOriginSend(nil)
	id1 := CreateListing(cross(cur), "huge goods", "d", big, MaxFeeBps)
	testing.SetRealm(testing.NewUserRealm(bMax))
	testing.SetOriginCaller(bMax)
	testing.SetOriginSend(ugnot(big))
	Buy(cross(cur), id1) // saturates seller's balance ≈ int64 max

	testing.SetRealm(testing.NewUserRealm(sMax))
	testing.SetOriginSend(nil)
	id2 := CreateListing(cross(cur), "one more sale", "d", 100, MaxFeeBps)
	testing.SetRealm(testing.NewUserRealm(bMax))
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsWithMessage(t, cur, "feeledger: int64 overflow", func() {
		Buy(cross(cur), id2)
	})
	if _, _, _, _, status, _ := ListingInfo(id2); status != StatusActive {
		t.Fatalf("status = %s, want active after failed buy", status)
	}
	appInvariant(t)

	// Recovery: the seller claims down, then the sale completes.
	testing.IssueCoins(Address(), ugnot(big))
	testing.SetRealm(testing.NewUserRealm(sMax))
	testing.SetOriginCaller(sMax)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	buyAs(cur, buyer2, id2, 100)
	// sMax's own BANK account now sits at ~MaxInt64 (it claimed `big`),
	// so claiming the final 100 would overflow the bank — the 100 stays
	// claimable, and the deltas still conserve: ΔH == ΔU == 100.
	if BalanceOf(sMax) != 100 {
		t.Fatalf("recovery proceeds = %d, want 100", BalanceOf(sMax))
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestAdversarialInterleaving(cur realm, t *testing.T) {
	b := begin()
	// Two sellers, two buyers, fee flips, cancels between purchases.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 500)
	idA := listAs(cur, seller1, "goods A", "d", 20000) // snapshot 500
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
	idB := listAs(cur, seller2, "goods B", "d", 10000) // snapshot 0
	appInvariant(t)
	b.conserved(t, 0)

	// A sells at its 5% snapshot despite the drop.
	buyAs(cur, buyer1, idA, 20000)
	if BalanceOf(seller1) != 19000 {
		t.Fatalf("seller1 = %d, want 19000", BalanceOf(seller1))
	}
	b.conserved(t, 0)

	// B is cancelled before anyone buys; a pending buyer fails closed.
	testing.SetRealm(testing.NewUserRealm(seller2))
	testing.SetOriginSend(nil)
	CancelListing(cross(cur), idB)
	testing.SetRealm(testing.NewUserRealm(buyer2))
	testing.SetOriginSend(ugnot(10000))
	uassert.AbortsWithMessage(t, cur, "listing is not active", func() {
		Buy(cross(cur), idB)
	})
	b.conserved(t, 0)

	// Relist at a new price: the old-price envelope fails the exact
	// rule on the NEW listing too (double protection).
	testing.SetRealm(testing.NewUserRealm(seller2))
	testing.SetOriginSend(nil)
	idB2 := CreateListing(cross(cur), "goods B relisted", "d", 12000, MaxFeeBps)
	testing.SetRealm(testing.NewUserRealm(buyer2))
	testing.SetOriginSend(ugnot(10000))
	uassert.AbortsContains(t, cur, "send exactly the listed price", func() {
		Buy(cross(cur), idB2)
	})
	buyAs(cur, buyer2, idB2, 12000)
	b.conserved(t, 0)

	pot := FeesAccrued() - b.fees
	if pot != 1000 {
		t.Fatalf("pot delta = %d, want 1000 from A's snapshot", pot)
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	WithdrawFees(cross(cur))
	for _, who := range []address{seller1, seller2} {
		testing.SetRealm(testing.NewUserRealm(who))
		testing.SetOriginCaller(who)
		testing.SetOriginSend(nil)
		ClaimAll(cross(cur))
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestRenderSanitizationAndPagination(cur realm, t *testing.T) {
	b := begin()
	id := listAs(cur, seller1, "render probe",
		"evil [link](http://x)\n# heading\n<gno-form exec=\"Buy\">", 900)
	buyAs(cur, buyer1, id, 900)

	detail := Render(itoa(id))
	if !contains(detail, "buyer: "+buyer1.String()) {
		t.Fatalf("sold detail missing buyer:\n%s", detail)
	}
	if contains(detail, "[link](http://x)") || contains(detail, "\n# heading") || contains(detail, "<gno-form") {
		t.Fatalf("hostile description escaped sanitization:\n%s", detail)
	}
	if !contains(Render("notanumber"), "invalid listing id") {
		t.Fatal("bad path unhandled")
	}
	if !contains(Render("424242"), "unknown listing id") {
		t.Fatal("unknown id unhandled")
	}

	for i := int64(0); i < 21; i++ {
		listAs(cur, seller2, "dust listing "+itoa(i), "d", 1)
	}
	home := Render("")
	if n := countOccur(home, "- [#"); n != 20 {
		t.Fatalf("home shows %d rows, want 20", n)
	}
	if !contains(home, "conservation: OK") {
		t.Fatal("home missing conservation OK")
	}

	testing.SetRealm(testing.NewUserRealm(seller1))
	testing.SetOriginCaller(seller1)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestClaimPartial(cur realm, t *testing.T) {
	// Audit Y2: the partial-Claim success path at the market seam.
	b := begin()
	id := listAs(cur, seller1, "partial claim goods", "d", 9000)
	buyAs(cur, buyer1, id, 9000)

	before := coinsOf(seller1)
	testing.SetRealm(testing.NewUserRealm(seller1))
	testing.SetOriginCaller(seller1)
	testing.SetOriginSend(nil)
	Claim(cross(cur), 4000)
	if got := coinsOf(seller1) - before; got != 4000 {
		t.Fatalf("partial claim paid %d, want 4000", got)
	}
	if BalanceOf(seller1) != 5000 {
		t.Fatalf("residual balance = %d, want 5000", BalanceOf(seller1))
	}
	b.conserved(t, 0)

	testing.SetRealm(testing.NewUserRealm(seller1))
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	if got := coinsOf(seller1) - before; got != 9000 {
		t.Fatalf("total received %d, want 9000", got)
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestRealmCallerWithOriginSendFailsClosed(cur realm, t *testing.T) {
	// Audit Y1 pin: assertNoSend reads the ORIGIN envelope, so a realm
	// calling a non-payable entrypoint inside a -send-carrying origin
	// tx is refused even though this realm received nothing.
	b := begin()
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	testing.SetOriginSend(ugnot(77))
	uassert.AbortsWithMessage(t, cur, "this function does not accept coins", func() {
		CreateListing(cross(cur), "realm mid-send", "d", 100, MaxFeeBps)
	})
	// In a clean origin tx the same realm lists fine.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	testing.SetOriginSend(nil)
	id := CreateListing(cross(cur), "realm clean tx", "d", 100, MaxFeeBps)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	testing.SetOriginSend(nil)
	CancelListing(cross(cur), id)
	appInvariant(t)
	b.conserved(t, 0)
}

func TestRealmFeeRecipientWithdraws(cur realm, t *testing.T) {
	// Audit Y2 gap 3: Payout to a realm-address fee recipient.
	b := begin()
	realmAddr := chain.PackageAddress("gno.land/r/demo/attacker")
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 1000)
	id := listAs(cur, seller2, "fee to realm", "d", 5000)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
	buyAs(cur, buyer2, id, 5000) // fee 500

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeRecipient(cross(cur), realmAddr)
	before := coinsOf(realmAddr)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	testing.SetOriginSend(nil)
	WithdrawFees(cross(cur))
	if got := coinsOf(realmAddr) - before; got != 500 {
		t.Fatalf("realm recipient received %d, want 500", got)
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeRecipient(cross(cur), testAdmin)

	testing.SetRealm(testing.NewUserRealm(seller2))
	testing.SetOriginCaller(seller2)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestAcceptSideBoundaries(cur realm, t *testing.T) {
	// Audit Y2 gap 4: exact-boundary inputs accepted; a 1ugnot sale at
	// nonzero bps rounds the fee to zero in the seller's favor.
	b := begin()
	title80 := ""
	for i := 0; i < MaxTitleLen; i++ {
		title80 += "t"
	}
	desc2000 := ""
	for i := 0; i < MaxDescLen; i++ {
		desc2000 += "d"
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 250)
	testing.SetRealm(testing.NewUserRealm(seller1))
	testing.SetOriginCaller(seller1)
	testing.SetOriginSend(nil)
	id := CreateListing(cross(cur), title80, desc2000, MinPrice, 250)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)

	_, title, _, _, _, _ := ListingInfo(id)
	if len(title) != MaxTitleLen || len(Description(id)) != MaxDescLen {
		t.Fatal("boundary title/description not stored intact")
	}
	feesBefore := FeesAccrued()
	buyAs(cur, buyer1, id, MinPrice) // fee floor(1*250/10000) = 0
	if FeesAccrued() != feesBefore {
		t.Fatal("dust sale charged a fee")
	}
	if BalanceOf(seller1) != MinPrice {
		t.Fatalf("seller proceeds = %d, want %d", BalanceOf(seller1), MinPrice)
	}
	testing.SetRealm(testing.NewUserRealm(seller1))
	testing.SetOriginCaller(seller1)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

func countOccur(s, sub string) int {
	n := 0
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			n++
		}
	}
	return n
}

// TestIndexLinksDeriveFromTheRealmPath pins the audit 2026-11-04 market
// Y1 repair (the recorded grants/bounty_panel class): index links now
// derive from the realm's own PkgPath, asserted as a derivation rather
// than a magnitude.
func TestIndexLinksDeriveFromTheRealmPath(t *testing.T) {
	if realmLink == "" || !strings.HasPrefix(realmLink, "/r/") ||
		!strings.HasSuffix(realmLink, "/market") {
		t.Fatalf("realmLink not derived from PkgPath: %q", realmLink)
	}
}
