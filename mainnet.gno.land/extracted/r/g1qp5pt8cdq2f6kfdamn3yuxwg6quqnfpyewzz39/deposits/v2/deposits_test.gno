package deposits

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	testAdmin = testutils.TestAddress("dpadmin")
	lena      = testutils.TestAddress("dplena")  // a holder
	dan       = testutils.TestAddress("dpdan")   // a depositor
	erin      = testutils.TestAddress("dperin")  // a second depositor
	judge     = testutils.TestAddress("dpjudge") // an arbiter
	zed       = testutils.TestAddress("dpzed")   // a third party / outsider
)

// Harness facts, carried from the sibling suites: init runs with an empty origin
// context; the banker resets between tests while realm globals persist (nextID,
// agreements, the ledger AND both custody buckets), so conservation is asserted
// in DELTA form after re-seeding the carried Held = locked + contested +
// Liabilities; testing.SetRealm arms only the frame that calls it, which is why
// every crossing call is armed in the test's own frame; testing.SkipHeights
// WIPES the origin/realm context, so every call after it re-arms.
func init() {
	admin = testAdmin
	feeRecipient = testAdmin
	self = chain.PackageAddress("gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/deposits/v2")
}

type baseline struct{ held, locked, contested, users, fees int64 }

// begin re-seeds the realm's coins to the invariant Held == locked + contested
// + Liabilities (the banker reset to 0 between tests, but the buckets and the
// ledger persist), then snapshots.
func begin() baseline {
	if want := Locked() + Contested() + Liabilities(); want > 0 {
		testing.IssueCoins(Address(), ugnot(want))
	}
	return snap()
}

func snap() baseline {
	return baseline{
		held:      Held(),
		locked:    Locked(),
		contested: Contested(),
		users:     ledger.UsersTotal(),
		fees:      FeesAccrued(),
	}
}

// conserved asserts ΔHeld == ΔLocked + ΔContested + ΔUsers + ΔFees +
// extraSurplus, the ledger identity Liabilities == Users + Fees, and that
// neither custody bucket ever goes negative.
func (b baseline) conserved(t *testing.T, extraSurplus int64) {
	t.Helper()
	dH := Held() - b.held
	dL := Locked() - b.locked
	dC := Contested() - b.contested
	dU := ledger.UsersTotal() - b.users
	dF := FeesAccrued() - b.fees
	if dH != dL+dC+dU+dF+extraSurplus {
		t.Fatalf("conservation violated: ΔH=%d ΔL=%d ΔC=%d ΔU=%d ΔF=%d ΔS=%d", dH, dL, dC, dU, dF, extraSurplus)
	}
	if Liabilities() != ledger.UsersTotal()+FeesAccrued() {
		t.Fatalf("Liabilities() = %d, want U+F", Liabilities())
	}
	if Locked() < 0 || Contested() < 0 {
		t.Fatalf("custody bucket went negative: locked=%d contested=%d", Locked(), Contested())
	}
}

func coinsOf(a address) int64   { return banker.NewReadonlyBanker().GetCoin(a, Denom) }
func ugnot(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin(Denom, n)) }

const (
	dep     = int64(1_000_000) // the standard test deposit
	ceiling = int64(400_000)   // the standard forfeit ceiling
)

func openAs(cur realm, holder, depositor, arbiter address, amount, ceil, term, claimWin, disputeWin int64) int64 {
	testing.SetRealm(testing.NewUserRealm(holder))
	testing.SetOriginCaller(holder)
	testing.SetOriginSend(nil)
	return OpenAgreement(cross(cur), depositor, amount, ceil, term, claimWin, disputeWin, arbiter, "test memo")
}

// std opens the standard agreement: a 1,000,000 deposit, a 400,000 ceiling, a
// minimal term, and 100-block claim and dispute windows.
func std(cur realm, holder, depositor, arbiter address) int64 {
	return openAs(cur, holder, depositor, arbiter, dep, ceiling, MinTerm, 100, 100)
}

// fundAs funds chain-faithfully: the staged envelope AND the coins landed on the
// realm, as a -send does before the body runs.
func fundAs(cur realm, depositor address, id, amount int64) {
	testing.SetRealm(testing.NewUserRealm(depositor))
	testing.SetOriginCaller(depositor)
	testing.SetOriginSend(ugnot(amount))
	testing.IssueCoins(Address(), ugnot(amount))
	Fund(cross(cur), id)
}

func fileClaimAs(cur realm, holder address, id, amount int64, reason string) {
	testing.SetRealm(testing.NewUserRealm(holder))
	testing.SetOriginCaller(holder)
	testing.SetOriginSend(nil)
	FileClaim(cross(cur), id, amount, reason)
}

func acceptAs(cur realm, who address, id int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	AcceptClaim(cross(cur), id)
}

func disputeAs(cur realm, who address, id int64, reason string) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	Dispute(cross(cur), id, reason)
}

func resolveAs(cur realm, who address, id, award int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	ResolveDispute(cross(cur), id, award)
}

func claimAllAs(cur realm, who address) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
}

// --- open + fund locks the deposit ---

func TestOpenAndFundLocks(cur realm, t *testing.T) {
	b := begin()
	id := std(cur, lena, dan, judge)
	uassert.Equal(t, lena, Holder(id))
	uassert.Equal(t, dan, Depositor(id))
	uassert.Equal(t, judge, Arbiter(id))
	uassert.Equal(t, dep, Amount(id))
	uassert.Equal(t, ceiling, ForfeitCeiling(id))
	uassert.Equal(t, DepositOpen, Status(id))
	// Nothing is held before the depositor consents by funding.
	uassert.Equal(t, b.locked, Locked())

	lockedBefore := Locked()
	fundAs(cur, dan, id, dep)
	uassert.Equal(t, DepositFunded, Status(id))
	uassert.Equal(t, lockedBefore+dep, Locked())
	uassert.Equal(t, FundedHeight(id)+MinTerm, TermEnd(id))
	uassert.Equal(t, TermEnd(id)+100, ClaimDeadline(id))
	// The ceiling is the most the holder could take; nothing is awarded yet.
	uassert.Equal(t, ceiling, MaxClaimable(id))
	uassert.Equal(t, int64(0), Award(id))
	b.conserved(t, 0)
}

// --- Fund is the named depositor only, exactly once, exact amount, in time ---

func TestFundGuards(cur realm, t *testing.T) {
	b := begin()
	id := std(cur, lena, dan, judge)

	// A stranger's money is refused even though it is the right amount.
	testing.SetRealm(testing.NewUserRealm(erin))
	testing.SetOriginCaller(erin)
	testing.SetOriginSend(ugnot(dep))
	testing.IssueCoins(Address(), ugnot(dep))
	uassert.AbortsContains(t, cur, "only the named depositor", func() { Fund(cross(cur), id) })
	// That refusal reverts the receipt, so the realm's surplus is the issued dep.

	// The right depositor with the wrong amount.
	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(ugnot(dep - 1))
	testing.IssueCoins(Address(), ugnot(dep-1))
	uassert.AbortsContains(t, cur, "attach exactly", func() { Fund(cross(cur), id) })

	// The right depositor with the right amount.
	fundAs(cur, dan, id, dep)
	uassert.Equal(t, DepositFunded, Status(id))

	// Funding twice is refused by the status guard.
	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(ugnot(dep))
	testing.IssueCoins(Address(), ugnot(dep))
	uassert.AbortsContains(t, cur, "agreement is funded", func() { Fund(cross(cur), id) })

	// The two reverted receipts plus the double-fund attempt are out-of-band
	// surplus the realm now holds: 3 × dep − 1 above the invariant.
	b.conserved(t, 3*dep-1)
}

func TestFundAfterWindowRejected(cur realm, t *testing.T) {
	id := std(cur, lena, dan, judge)
	testing.SkipHeights(FundWindow)
	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(ugnot(dep))
	testing.IssueCoins(Address(), ugnot(dep))
	uassert.AbortsContains(t, cur, "the fund window closed", func() { Fund(cross(cur), id) })
	// And the dead offer is now cancellable by anyone.
	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	CancelUnfunded(cross(cur), id)
	uassert.Equal(t, DepositCancelled, Status(id))
}

// --- FileClaim: holder only, after the term, inside the window, under the ceiling ---

func TestFileClaimWindowAndCeiling(cur realm, t *testing.T) {
	id := std(cur, lena, dan, judge)
	fundAs(cur, dan, id, dep)

	// Before the term ends.
	uassert.False(t, IsClaimable(id))
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "the term has not ended", func() {
		FileClaim(cross(cur), id, 100_000, "early")
	})

	testing.SkipHeights(MinTerm)
	uassert.True(t, IsClaimable(id))

	// Not the holder.
	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "holder only", func() {
		FileClaim(cross(cur), id, 100_000, "not mine to file")
	})

	// Over the ceiling — the depositor's hard protection.
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "claim must be", func() {
		FileClaim(cross(cur), id, ceiling+1, "greedy")
	})
	// Under the dust floor.
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "claim must be", func() {
		FileClaim(cross(cur), id, MinClaim-1, "dust")
	})
	// An empty reason is refused: a claim must say what it is for.
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "reason must be", func() {
		FileClaim(cross(cur), id, 100_000, "")
	})

	// Exactly at the ceiling is accepted.
	fileClaimAs(cur, lena, id, ceiling, "damage at the ceiling")
	uassert.Equal(t, DepositClaimed, Status(id))
	uassert.Equal(t, ceiling, ClaimAmount(id))
	uassert.Equal(t, ceiling, MaxClaimable(id)) // now the filed claim, not the ceiling

	// A second claim is refused by the status guard.
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "agreement is claimed", func() {
		FileClaim(cross(cur), id, 1_000, "again")
	})
}

func TestFileClaimAfterWindowRejected(cur realm, t *testing.T) {
	id := std(cur, lena, dan, judge)
	fundAs(cur, dan, id, dep)
	testing.SkipHeights(MinTerm + 100) // past termEnd + claimWindow
	uassert.False(t, IsClaimable(id))
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "the claim window closed", func() {
		FileClaim(cross(cur), id, 100_000, "too late")
	})
	uassert.Equal(t, "ReleaseUnclaimed", PendingValve(id))
}

// --- the central settlement: the fee is charged ONLY on the award ---

func TestAcceptClaimSplitsAndFeesOnlyTheAward(cur realm, t *testing.T) {
	b := begin()
	// Arm a 250 bps protocol fee, snapshot it into one agreement, restore 0.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 250)
	id := std(cur, lena, dan, judge)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
	uassert.Equal(t, int64(250), FeeBpsOf(id)) // snapshotted, not live

	fundAs(cur, dan, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, lena, id, ceiling, "scuffed the floor")

	lockedBefore := Locked()
	holderBefore := ClaimableOf(lena)
	depositorBefore := ClaimableOf(dan)
	feesBefore := FeesAccrued()

	acceptAs(cur, dan, id)

	uassert.Equal(t, DepositSettled, Status(id))
	uassert.Equal(t, ceiling, Award(id))
	uassert.Equal(t, dep-ceiling, Refund(id))
	uassert.Equal(t, lockedBefore-dep, Locked()) // the deposit left the bucket
	uassert.Equal(t, int64(0), MaxClaimable(id))

	// 400,000 @ 250 bps -> 10,000 fee, 390,000 to the holder.
	uassert.Equal(t, holderBefore+390_000, ClaimableOf(lena))
	uassert.Equal(t, feesBefore+10_000, FeesAccrued())
	// The refund is fee-FREE: the depositor gets the whole 600,000 back.
	uassert.Equal(t, depositorBefore+600_000, ClaimableOf(dan))
	// Nothing was created or destroyed.
	uassert.Equal(t, int64(390_000+10_000+600_000), int64(dep))
	b.conserved(t, 0)

	// Both sides pull, and the realm's coins actually move.
	lenaCoins := coinsOf(lena)
	claimAllAs(cur, lena)
	uassert.Equal(t, lenaCoins+390_000, coinsOf(lena))
	danCoins := coinsOf(dan)
	claimAllAs(cur, dan)
	uassert.Equal(t, danCoins+600_000, coinsOf(dan))
	uassert.Equal(t, int64(0), ClaimableOf(lena))
	uassert.Equal(t, int64(0), ClaimableOf(dan))
	b.conserved(t, 0)
}

// --- a full refund costs the depositor nothing, whichever route delivers it ---

func TestFullRefundIsFeeFree(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 1000) // the cap, to make any fee leak visible
	id := std(cur, lena, dan, judge)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)

	fundAs(cur, dan, id, dep)
	feesBefore := FeesAccrued()
	depositorBefore := ClaimableOf(dan)

	// The holder waives early.
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	Release(cross(cur), id)

	uassert.Equal(t, DepositSettled, Status(id))
	uassert.Equal(t, int64(0), Award(id))
	uassert.Equal(t, dep, Refund(id))
	uassert.Equal(t, depositorBefore+dep, ClaimableOf(dan))
	uassert.Equal(t, feesBefore, FeesAccrued()) // not one basis point, at a 10% rate
	b.conserved(t, 0)
}

// --- Dispute moves the deposit between the two custody buckets ---

func TestDisputeMovesToContested(cur realm, t *testing.T) {
	b := begin()
	id := std(cur, lena, dan, judge)
	fundAs(cur, dan, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, lena, id, 300_000, "claimed damage")

	lockedBefore := Locked()
	contestedBefore := Contested()
	uassert.True(t, IsDisputable(id))

	// A stranger cannot dispute.
	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "depositor only", func() { Dispute(cross(cur), id, "not mine") })

	disputeAs(cur, dan, id, "the floor was already scuffed")
	uassert.Equal(t, DepositDisputed, Status(id))
	uassert.Equal(t, lockedBefore-dep, Locked())
	uassert.Equal(t, contestedBefore+dep, Contested())
	uassert.True(t, ArbiterDeadlineOf(id) > Height())
	// No coins moved: the whole deposit is still held, just in the other bucket.
	b.conserved(t, 0)

	// Disputing twice is refused by the status guard.
	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "agreement is disputed", func() { Dispute(cross(cur), id, "again") })

	// A DISPUTED claim can no longer be ACCEPTED, and that is a separate fact
	// from the double-dispute above. AcceptClaim settles out of `locked`, while
	// the deposit has just moved into `contested` -- so an AcceptClaim that got
	// through would debit the wrong bucket, driving `locked` negative while the
	// realm still reports the contested coins it no longer holds. The status
	// guard is the only thing standing between those two numbers.
	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "agreement is disputed", func() { AcceptClaim(cross(cur), id) })
	uassert.Equal(t, DepositDisputed, Status(id))
	uassert.Equal(t, contestedBefore+dep, Contested())

	// The valve is NOT ready: the arbiter still has time to rule, so
	// PendingValve must name NOTHING. A valve named early is a valve a keeper
	// bot fires early -- the negative case is the one that matters, because the
	// positive one (LapseDispute, once the deadline passes) is asserted in
	// TestViewsAndPendingValve and would pass just as well if the deadline
	// comparison were deleted outright.
	uassert.Equal(t, "", PendingValve(id))
	b.conserved(t, 0)
}

func TestDisputeAfterWindowRejected(cur realm, t *testing.T) {
	id := std(cur, lena, dan, judge)
	fundAs(cur, dan, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, lena, id, 300_000, "claimed damage")
	testing.SkipHeights(100) // the dispute window
	uassert.False(t, IsDisputable(id))
	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "the dispute window closed", func() {
		Dispute(cross(cur), id, "too late")
	})
	uassert.Equal(t, "SettleUndisputed", PendingValve(id))
}

// --- with no arbiter a claim cannot be disputed, and the depositor knew that ---

func TestNoArbiterCannotDispute(cur realm, t *testing.T) {
	b := begin()
	id := std(cur, lena, dan, "") // no arbiter
	uassert.Equal(t, address(""), Arbiter(id))
	fundAs(cur, dan, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, lena, id, 200_000, "claimed damage")
	uassert.False(t, IsDisputable(id))
	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "no arbiter was named", func() { Dispute(cross(cur), id, "x") })
	// Accepting still works, and so does letting it stand.
	acceptAs(cur, dan, id)
	uassert.Equal(t, int64(200_000), Award(id))
	b.conserved(t, 0)
}

// --- the arbiter may reduce or deny, never exceed the claim ---

func TestResolveDisputePartialAward(cur realm, t *testing.T) {
	b := begin()
	id := std(cur, lena, dan, judge)
	fundAs(cur, dan, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, lena, id, 300_000, "claimed damage")
	disputeAs(cur, dan, id, "overstated")

	// Not the arbiter — including the admin, whose reach is fee revenue only.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "arbiter only", func() { ResolveDispute(cross(cur), id, 0) })
	// Above the claim.
	testing.SetRealm(testing.NewUserRealm(judge))
	testing.SetOriginCaller(judge)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "award must be", func() { ResolveDispute(cross(cur), id, 300_001) })
	// Negative.
	testing.SetRealm(testing.NewUserRealm(judge))
	testing.SetOriginCaller(judge)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "award must be", func() { ResolveDispute(cross(cur), id, -1) })

	contestedBefore := Contested()
	holderBefore := ClaimableOf(lena)
	depositorBefore := ClaimableOf(dan)

	resolveAs(cur, judge, id, 120_000) // the arbiter splits the difference

	uassert.Equal(t, DepositSettled, Status(id))
	uassert.Equal(t, int64(120_000), Award(id))
	uassert.Equal(t, dep-120_000, Refund(id))
	uassert.Equal(t, contestedBefore-dep, Contested()) // settled OUT of contested
	uassert.Equal(t, holderBefore+120_000, ClaimableOf(lena))
	uassert.Equal(t, depositorBefore+880_000, ClaimableOf(dan))
	b.conserved(t, 0)
}

func TestResolveDisputeFullDenial(cur realm, t *testing.T) {
	b := begin()
	id := std(cur, lena, dan, judge)
	fundAs(cur, dan, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, lena, id, ceiling, "claimed damage")
	disputeAs(cur, dan, id, "no damage at all")
	depositorBefore := ClaimableOf(dan)
	resolveAs(cur, judge, id, 0)
	uassert.Equal(t, int64(0), Award(id))
	uassert.Equal(t, depositorBefore+dep, ClaimableOf(dan))
	b.conserved(t, 0)
}

// --- three permissionless valves: no terminal state depends on a party acting ---

func TestReleaseUnclaimedIsPermissionless(cur realm, t *testing.T) {
	b := begin()
	id := std(cur, lena, dan, judge)
	fundAs(cur, dan, id, dep)

	// Too early.
	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "the claim window is open", func() {
		ReleaseUnclaimed(cross(cur), id)
	})

	testing.SkipHeights(MinTerm + 100)
	depositorBefore := ClaimableOf(dan)
	// A total outsider closes it out.
	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	ReleaseUnclaimed(cross(cur), id)
	uassert.Equal(t, DepositSettled, Status(id))
	uassert.Equal(t, int64(0), Award(id))
	uassert.Equal(t, depositorBefore+dep, ClaimableOf(dan))
	uassert.Equal(t, "", PendingValve(id))
	b.conserved(t, 0)
}

func TestSettleUndisputedIsPermissionless(cur realm, t *testing.T) {
	b := begin()
	id := std(cur, lena, dan, judge)
	fundAs(cur, dan, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, lena, id, 250_000, "claimed damage")

	// Too early.
	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "the dispute window is open", func() {
		SettleUndisputed(cross(cur), id)
	})

	testing.SkipHeights(100)
	holderBefore := ClaimableOf(lena)
	depositorBefore := ClaimableOf(dan)
	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	SettleUndisputed(cross(cur), id)
	uassert.Equal(t, int64(250_000), Award(id))
	uassert.Equal(t, holderBefore+250_000, ClaimableOf(lena))
	uassert.Equal(t, depositorBefore+750_000, ClaimableOf(dan))
	b.conserved(t, 0)
}

// LapseDispute is the one that decides who bears a disappeared arbiter: the
// holder, who chose them. The award is 0 — an unsubstantiated claim fails.
func TestLapseDisputeRefundsTheDepositor(cur realm, t *testing.T) {
	b := begin()
	id := std(cur, lena, dan, judge)
	fundAs(cur, dan, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, lena, id, ceiling, "claimed damage")
	disputeAs(cur, dan, id, "disputed")

	// Too early: the arbiter still has their window.
	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "the arbiter has until height", func() {
		LapseDispute(cross(cur), id)
	})

	testing.SkipHeights(100)
	uassert.Equal(t, "LapseDispute", PendingValve(id))
	contestedBefore := Contested()
	holderBefore := ClaimableOf(lena)
	depositorBefore := ClaimableOf(dan)
	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	LapseDispute(cross(cur), id)

	uassert.Equal(t, DepositSettled, Status(id))
	uassert.Equal(t, int64(0), Award(id))
	uassert.Equal(t, contestedBefore-dep, Contested())
	uassert.Equal(t, holderBefore, ClaimableOf(lena)) // the holder gets nothing
	uassert.Equal(t, depositorBefore+dep, ClaimableOf(dan))
	b.conserved(t, 0)

	// A late arbiter ruling cannot reopen a settled agreement.
	testing.SetRealm(testing.NewUserRealm(judge))
	testing.SetOriginCaller(judge)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "agreement is settled", func() {
		ResolveDispute(cross(cur), id, ceiling)
	})
}

// The arbiter may still rule AFTER their deadline, as long as nobody lapsed it
// first: a late ruling beats a stranded deposit.
func TestLateArbiterRulingStillWorks(cur realm, t *testing.T) {
	b := begin()
	id := std(cur, lena, dan, judge)
	fundAs(cur, dan, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, lena, id, 200_000, "claimed damage")
	disputeAs(cur, dan, id, "disputed")
	testing.SkipHeights(500) // well past the arbiter deadline
	resolveAs(cur, judge, id, 50_000)
	uassert.Equal(t, int64(50_000), Award(id))
	b.conserved(t, 0)
}

// --- cancellation before funding ---

func TestCancelUnfunded(cur realm, t *testing.T) {
	b := begin()
	// The depositor refuses.
	id := std(cur, lena, dan, judge)
	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "only the holder or the depositor", func() {
		CancelUnfunded(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(nil)
	CancelUnfunded(cross(cur), id)
	uassert.Equal(t, DepositCancelled, Status(id))

	// Funding a cancelled agreement is refused by the status guard.
	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(ugnot(dep))
	testing.IssueCoins(Address(), ugnot(dep))
	uassert.AbortsContains(t, cur, "agreement is cancelled", func() { Fund(cross(cur), id) })

	// The holder withdraws their own offer.
	id2 := std(cur, lena, erin, judge)
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	CancelUnfunded(cross(cur), id2)
	uassert.Equal(t, DepositCancelled, Status(id2))

	// A funded agreement cannot be cancelled.
	id3 := std(cur, lena, dan, judge)
	fundAs(cur, dan, id3, dep)
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "agreement is funded", func() { CancelUnfunded(cross(cur), id3) })

	// The one reverted receipt is out-of-band surplus.
	b.conserved(t, dep)
}

// --- open-time validation ---

func TestOpenValidation(cur realm, t *testing.T) {
	// Armed inline before every call: testing.SetRealm arms only its own frame.
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "holder and depositor must differ", func() {
		OpenAgreement(cross(cur), lena, dep, ceiling, MinTerm, 100, 100, judge, "")
	})
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "the arbiter may not be either party", func() {
		OpenAgreement(cross(cur), dan, dep, ceiling, MinTerm, 100, 100, dan, "")
	})
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "deposit must be", func() {
		OpenAgreement(cross(cur), dan, MinDeposit-1, MinClaim, MinTerm, 100, 100, judge, "")
	})
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "forfeit ceiling must be", func() {
		OpenAgreement(cross(cur), dan, dep, dep+1, MinTerm, 100, 100, judge, "")
	})
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "forfeit ceiling must be", func() {
		OpenAgreement(cross(cur), dan, dep, MinClaim-1, MinTerm, 100, 100, judge, "")
	})
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "term must be", func() {
		OpenAgreement(cross(cur), dan, dep, ceiling, MinTerm-1, 100, 100, judge, "")
	})
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "claim window must be", func() {
		OpenAgreement(cross(cur), dan, dep, ceiling, MinTerm, MinWindow-1, 100, judge, "")
	})
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "dispute window must be", func() {
		OpenAgreement(cross(cur), dan, dep, ceiling, MinTerm, 100, MaxWindow+1, judge, "")
	})
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "memo must be", func() {
		OpenAgreement(cross(cur), dan, dep, ceiling, MinTerm, 100, 100, judge, strings.Repeat("m", MaxMemoLen+1))
	})
	// A ceiling equal to the whole deposit is legitimate: everything forfeitable.
	id := openAs(cur, lena, dan, judge, dep, dep, MinTerm, 100, 100)
	uassert.Equal(t, dep, ForfeitCeiling(id))
}

// --- the per-holder slot bound, at its boundary ---

func TestPerHolderQuotaBoundary(cur realm, t *testing.T) {
	already := AgreementsOf(erin)
	for i := already; i < MaxAgreementsPerHolder; i++ {
		openAs(cur, erin, dan, judge, MinDeposit, MinClaim, MinTerm, MinWindow, MinWindow)
	}
	uassert.Equal(t, int64(MaxAgreementsPerHolder), AgreementsOf(erin))
	testing.SetRealm(testing.NewUserRealm(erin))
	testing.SetOriginCaller(erin)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "stored agreements", func() {
		OpenAgreement(cross(cur), dan, MinDeposit, MinClaim, MinTerm, MinWindow, MinWindow, judge, "")
	})
}

// --- non-payable paths refuse attached coins ---

func TestNonPayablePathsRefuseCoins(cur realm, t *testing.T) {
	id := std(cur, lena, dan, judge)

	// assertNoSend() is the first statement of every non-payable entrypoint, so
	// the refusal is reached before any authorization check and the caller
	// identity below is immaterial. Straight-line, because testing.SetRealm
	// arms only the frame that calls it.
	const want = "does not accept coins"

	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() {
		OpenAgreement(cross(cur), dan, dep, ceiling, MinTerm, 100, 100, judge, "")
	})

	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { Release(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { FileClaim(cross(cur), id, 1_000, "x") })

	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { AcceptClaim(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { Dispute(cross(cur), id, "x") })

	testing.SetRealm(testing.NewUserRealm(judge))
	testing.SetOriginCaller(judge)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { ResolveDispute(cross(cur), id, 0) })

	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { ReleaseUnclaimed(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { SettleUndisputed(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { LapseDispute(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { CancelUnfunded(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { ClaimAll(cross(cur)) })

	testing.SetRealm(testing.NewUserRealm(dan))
	testing.SetOriginCaller(dan)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { Claim(cross(cur), 1) })

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { WithdrawFees(cross(cur)) })

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { SweepDenom(cross(cur), Denom) })

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { SetFeeBps(cross(cur), 0) })

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { SetFeeRecipient(cross(cur), zed) })

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { TransferAdmin(cross(cur), zed) })

	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsContains(t, cur, want, func() { AcceptAdmin(cross(cur)) })

	testing.SetOriginSend(nil)
}

// --- the admin reaches fee revenue and nothing else ---

func TestAdminSurface(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "admin only", func() { SetFeeBps(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "fee must be", func() { SetFeeBps(cross(cur), MaxFeeBps+1) })

	// Two-step admin transfer.
	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "no admin transfer staged", func() { AcceptAdmin(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), zed)
	uassert.Equal(t, zed, PendingAdmin())
	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	AcceptAdmin(cross(cur))
	uassert.Equal(t, zed, Admin())
	// Hand it back so later tests see the harness admin.
	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	AcceptAdmin(cross(cur))
	uassert.Equal(t, testAdmin, Admin())
}

// --- Sweep reserves BOTH buckets and the ledger ---

func TestSweepReservesLockedContestedAndLiabilities(cur realm, t *testing.T) {
	b := begin()
	// A funded agreement: its deposit sits in `locked`.
	id := std(cur, lena, dan, judge)
	fundAs(cur, dan, id, dep)
	// A disputed agreement: its deposit sits in `contested`.
	id2 := std(cur, lena, erin, judge)
	fundAs(cur, erin, id2, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, lena, id2, 300_000, "claimed damage")
	disputeAs(cur, erin, id2, "disputed")
	// A settled agreement leaves claimable balances in the ledger.
	id3 := std(cur, lena, dan, judge)
	fundAs(cur, dan, id3, dep)
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	Release(cross(cur), id3)

	lockedNow := Locked()
	contestedNow := Contested()
	liabNow := Liabilities()
	uassert.True(t, lockedNow >= dep)
	uassert.True(t, contestedNow >= dep)
	uassert.True(t, liabNow >= dep)

	// Out-of-band surplus arrives (a raw transfer outside any entrypoint).
	testing.IssueCoins(Address(), ugnot(77_000))
	recipBefore := coinsOf(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SweepDenom(cross(cur), Denom)

	uassert.Equal(t, recipBefore+77_000, coinsOf(testAdmin))
	uassert.Equal(t, lockedNow, Locked())
	uassert.Equal(t, contestedNow, Contested())
	uassert.Equal(t, liabNow, Liabilities())
	uassert.Equal(t, Locked()+Contested()+Liabilities(), Held())
	b.conserved(t, 0)
}

// --- fee withdrawal is the fee recipient's, and only the fee pot ---

func TestWithdrawFees(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 500)
	id := std(cur, lena, dan, judge)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
	fundAs(cur, dan, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, lena, id, 200_000, "claimed damage")
	acceptAs(cur, dan, id)
	// 200,000 @ 500 bps = 10,000. Asserted as a DELTA: earlier tests in this file
	// left fees in the pot (realm globals persist, the banker does not), so an
	// absolute 10,000 here is a claim about test ORDER, not about the fee rule.
	uassert.Equal(t, b.fees+10_000, FeesAccrued())
	pot := FeesAccrued()

	testing.SetRealm(testing.NewUserRealm(zed))
	testing.SetOriginCaller(zed)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "fee recipient only", func() { WithdrawFees(cross(cur)) })

	recipBefore := coinsOf(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	WithdrawFees(cross(cur))
	// WithdrawFees pays the WHOLE pot, so the recipient gains the carried fees
	// too -- that is the rule, and pinning it to this agreement's 10,000 alone
	// would pass only by accident of ordering.
	uassert.Equal(t, recipBefore+pot, coinsOf(testAdmin))
	uassert.Equal(t, int64(0), FeesAccrued())
	b.conserved(t, 0)
}

// --- views and the keeper's valve hint ---

func TestViewsAndPendingValve(cur realm, t *testing.T) {
	id := std(cur, lena, dan, judge)
	uassert.True(t, HasAgreement(id))
	uassert.False(t, HasAgreement(id+10_000))
	uassert.Equal(t, "test memo", Memo(id))
	uassert.Equal(t, "", PendingValve(id)) // the fund window is open

	// Refund panics before the split is decided: a number that is not yet a fact
	// must not be readable as one.
	uassert.PanicsContains(t, cur, "the split is not decided", func() { Refund(id) })
	uassert.PanicsContains(t, cur, "unknown agreement", func() { Status(id + 10_000) })

	fundAs(cur, dan, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, lena, id, 150_000, "a reason")
	uassert.Equal(t, "a reason", ClaimReason(id))
	disputeAs(cur, dan, id, "a dispute")
	uassert.Equal(t, "a dispute", DisputeReason(id))
	resolveAs(cur, judge, id, 150_000)
	uassert.Equal(t, int64(150_000), Award(id))
	uassert.Equal(t, dep-150_000, Refund(id))
	uassert.True(t, IsSettled(id))
	uassert.True(t, SettledHeight(id) > 0)
	uassert.True(t, CreatedHeight(id) > 0)
	uassert.True(t, FundDeadline(id) > CreatedHeight(id))

	// AgreementInfo agrees with the single-field views.
	h, d, a, amt, ceil, fb, te, cd, dd, ad, ca, aw, st := AgreementInfo(id)
	uassert.Equal(t, Holder(id), h)
	uassert.Equal(t, Depositor(id), d)
	uassert.Equal(t, Arbiter(id), a)
	uassert.Equal(t, Amount(id), amt)
	uassert.Equal(t, ForfeitCeiling(id), ceil)
	uassert.Equal(t, FeeBpsOf(id), fb)
	uassert.Equal(t, TermEnd(id), te)
	uassert.Equal(t, ClaimDeadline(id), cd)
	uassert.Equal(t, DisputeDeadlineOf(id), dd)
	uassert.Equal(t, ArbiterDeadlineOf(id), ad)
	uassert.Equal(t, ClaimAmount(id), ca)
	uassert.Equal(t, Award(id), aw)
	uassert.Equal(t, Status(id), st)
}

// --- Render smoke, over every status this realm can be in ---

func TestRenderSmoke(cur realm, t *testing.T) {
	id := std(cur, lena, dan, judge)
	home := Render("")
	if !strings.Contains(home, "deposits — refundable security deposits") {
		t.Fatalf("home header missing:\n%s", home)
	}
	if !strings.Contains(home, "| "+itoa(id)+" |") {
		t.Fatalf("agreement row missing:\n%s", home)
	}
	if !strings.Contains(Render("agreement/"+itoa(id)), "awaiting funding") {
		t.Fatalf("open page must say it is awaiting funding")
	}
	fundAs(cur, dan, id, dep)
	if !strings.Contains(Render("agreement/"+itoa(id)), "term running") {
		t.Fatalf("funded page must show the running term")
	}
	testing.SkipHeights(MinTerm)
	if !strings.Contains(Render("agreement/"+itoa(id)), "claim window OPEN") {
		t.Fatalf("page must show the open claim window")
	}
	fileClaimAs(cur, lena, id, 300_000, "scuffed <b>floor</b>")
	page := Render("agreement/" + itoa(id))
	if !strings.Contains(page, "accept or dispute") {
		t.Fatalf("claimed page must show the depositor's options:\n%s", page)
	}
	if strings.Contains(page, "<b>floor</b>") {
		t.Fatalf("free text must be sanitized:\n%s", page)
	}
	disputeAs(cur, dan, id, "disputed")
	if !strings.Contains(Render("agreement/"+itoa(id)), "awaiting the arbiter's ruling") {
		t.Fatalf("disputed page must show the arbiter deadline")
	}
	resolveAs(cur, judge, id, 100_000)
	settled := Render("agreement/" + itoa(id))
	if !strings.Contains(settled, "awarded to the holder 100000") {
		t.Fatalf("settled page must show the split:\n%s", settled)
	}
	if !strings.Contains(settled, "refunded to the depositor 900000") {
		t.Fatalf("settled page must show the refund:\n%s", settled)
	}
	// A no-arbiter agreement says so on its page, before anyone funds it.
	id2 := std(cur, lena, erin, "")
	if !strings.Contains(Render("agreement/"+itoa(id2)), "a claim cannot be disputed") {
		t.Fatalf("no-arbiter page must warn")
	}
	// Cancelled.
	testing.SetRealm(testing.NewUserRealm(lena))
	testing.SetOriginCaller(lena)
	testing.SetOriginSend(nil)
	CancelUnfunded(cross(cur), id2)
	if !strings.Contains(Render("agreement/"+itoa(id2)), "no coins were ever held") {
		t.Fatalf("cancelled page must say nothing was held")
	}
	// Unknown paths and ids degrade, they do not panic.
	uassert.Equal(t, "unknown path; try \"\" or \"agreement/<id>\"\n", Render("nope"))
	uassert.Equal(t, "bad agreement id\n", Render("agreement/abc"))
	uassert.Equal(t, "unknown agreement 999999\n", Render("agreement/999999"))
}
