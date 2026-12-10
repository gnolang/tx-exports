package reimbursements

import (
	"strings"
	"testing"

	"chain"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/coinio"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	owner1    = testutils.TestAddress("rbowner1")
	owner2    = testutils.TestAddress("rbowner2")
	approver1 = testutils.TestAddress("rbapprv1")
	approver2 = testutils.TestAddress("rbapprv2")
	claimant1 = testutils.TestAddress("rbclaim1")
	claimant2 = testutils.TestAddress("rbclaim2")
	mallory   = testutils.TestAddress("rbmallory")
	scratch   = testutils.TestAddress("rbscratch")
)

// HARNESS NOTES, carried from the budgets, invoices, crowdfund and
// treasury_board suites (measured there, relied on here):
//
//   - testing.SetRealm records the override per FRAME INDEX: stage the
//     caller INLINE in this test function's own frame before a uassert
//     call, or inside a helper that stages and calls in one frame of its
//     own. Never inside a uassert closure — that staging does not take.
//
//   - testing.SkipHeights REPLACES the whole context (OriginCaller,
//     CurrentRealm, OriginSend included). Re-stage after every skip.
//
//   - Realm globals PERSIST across tests while banker state resets per
//     test. begin() disarms any leftover envelope and re-seeds the
//     realm's bank to its carried liabilities, so solvency is asserted in
//     DELTA form and every test tidies up after itself.
//
//   - A panic caught by uassert does NOT roll back realm globals here,
//     whereas on-chain the whole transaction reverts. Every abort
//     asserted below happens strictly BEFORE this realm writes state, and
//     the cases where that is the POINT of the test
//     (TestApproveSolvencyRefusalConsumesNothing,
//     TestApproveSelfApprovalConsumesNothing) assert the untouched state
//     directly rather than relying on a rollback that does not happen in
//     this harness.
//
//   - The SEND envelope is process-global: a staged envelope must be
//     cleared (SetOriginSend(nil)) before the next non-payable call, or
//     rejectStraySend fires and the test asserts the harness leak instead
//     of the guard.
//
//   - Aborts* vs Panics* is chosen by the CALL SHAPE, not by the code
//     under test. A crossing entrypoint invoked as F(cross(cur), ...)
//     crosses a realm boundary, so its panic arrives as an ABORT. A view
//     called plainly from this same package crosses nothing, so its panic
//     is LOCAL and escapes Aborts* entirely. The view tests below use
//     PanicsWithMessage for exactly that reason.
//
// unsafe.CurrentRealm() is not available to a unit test, so `self` is
// seeded from the package path the same way the chain derives it.
func init() {
	self = chain.PackageAddress(
		"gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/reimbursements/v2")
}

type baseline struct {
	held      int64
	pooled    int64
	credit    int64
	fees      int64
	requests  int64
	submitted int64
}

func begin() baseline {
	testing.SetOriginSend(nil)
	if l := Liabilities(); l > 0 {
		testing.IssueCoins(Address(), ugnot(l))
	}
	return baseline{
		held:      Held(),
		pooled:    TotalPooled(),
		credit:    UnclaimedCredit(),
		fees:      FeesAccrued(),
		requests:  LiveRequests(),
		submitted: lifetimeSubmitted,
	}
}

func ugnot(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(Denom, n))
}

// assertSolvent asserts the two halves of H == P + L + S that can
// actually FAIL. The identity itself is definitional here, because
// Surplus() is defined as Held() - Liabilities(), so asserting it would
// be a tautology dressed as a check. What can fail is that the realm owes
// more than it holds, and that L decomposes exactly into claimant credit
// plus the fee pot — neither of which follows from any definition in this
// file.
//
// It also re-derives the P term the slow way. totalPooled is maintained
// O(1) for Render's sake, so it is a CACHE of the pools tree, and nothing
// in the realm ever recomputes it — exactly the shape that drifts
// silently. The sibling suite found that gap by sabotage rather than
// review.
func assertSolvent(t *testing.T) {
	uassert.True(t, Held() >= Liabilities())
	uassert.Equal(t, TotalPooled()+UnclaimedCredit()+FeesAccrued(), Liabilities())

	sum := int64(0)
	pools.Iterate("", "", func(_ string, v any) bool {
		n := v.(int64)
		// setPool removes a zeroed entry rather than storing it, so every
		// surviving entry must be strictly positive.
		uassert.True(t, n > 0)
		sum += n
		return false
	})
	uassert.Equal(t, sum, TotalPooled())
}

// assertCountersAgree re-derives the two per-identity request counters
// from the request tree. They are caches of the same shape as
// totalPooled, and they are the ones a dropRequest/dropDesk interaction
// can corrupt without any value moving — a silent denial-of-service on a
// claimant who can no longer submit.
func assertCountersAgree(t *testing.T) {
	byClaimant := avlCount()
	byDesk := avlCount()
	requests.Iterate("", "", func(_ string, v any) bool {
		r := v.(*request)
		byClaimant[r.claimant.String()]++
		byDesk[padID(r.deskID)]++
		return false
	})
	for k, n := range byClaimant {
		uassert.Equal(t, n, claimantOpen(k))
	}
	openByClaimant.Iterate("", "", func(k string, v any) bool {
		uassert.True(t, v.(int64) > 0)
		uassert.Equal(t, byClaimant[k], v.(int64))
		return false
	})
	// openByDesk is only asserted for LIVE desks: dropDesk removes a
	// closed desk's counter while its stranded requests remain, which is
	// documented behaviour and not drift.
	openByDesk.Iterate("", "", func(k string, v any) bool {
		uassert.True(t, v.(int64) > 0)
		uassert.Equal(t, byDesk[k], v.(int64))
		return false
	})
}

func avlCount() map[string]int64 { return make(map[string]int64) }

// --- staging helpers: each stages the caller and calls in one frame ---

func fundAs(cur realm, from address, amount int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(ugnot(amount))
	testing.IssueCoins(Address(), ugnot(amount))
	n := Fund(cross(cur))
	testing.SetOriginSend(nil)
	return n
}

func openDeskAs(cur realm, from, approver address,
	perPeriod, periodLength, total, expiresAt int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return OpenDesk(cross(cur), approver, "", perPeriod, periodLength,
		total, expiresAt)
}

// farExpiry is the furthest expiry a desk opened or amended at the current
// height may carry (v2, audit W4D-1: 0, "no expiry", is refused). v1's
// tests opened their desks with expiresAt = 0; v2's open them with this,
// which keeps every desk alive for the whole of any test below.
func farExpiry() int64 { return Height() + MaxDeskTerm }

func submitAs(cur realm, from address, deskID, amount int64, memo string) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Submit(cross(cur), deskID, amount, memo)
}

func approveAs(cur realm, from address, reqID int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Approve(cross(cur), reqID)
}

func rejectAs(cur realm, from address, reqID int64, reason string) {
	testing.SetRealm(testing.NewUserRealm(from))
	Reject(cross(cur), reqID, reason)
}

func retractAs(cur realm, from address, reqID int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	Retract(cross(cur), reqID)
}

func expireAs(cur realm, from address, reqID int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	ExpireRequest(cross(cur), reqID)
}

func claimAs(cur realm, from address) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Claim(cross(cur))
}

func closeDeskAs(cur realm, from address, id int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	CloseDesk(cross(cur), id)
}

func withdrawAllAs(cur realm, from address) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return WithdrawPoolAll(cross(cur))
}

func balanceOf(addr address) int64 {
	return coinio.HeldAt(addr, Denom)
}

// --- the pool ---

func TestFundMakesAnOwner(cur realm, t *testing.T) {
	b := begin()
	uassert.Equal(t, int64(0), PoolOf(owner1))

	pool := fundAs(cur, owner1, MinFunding)
	uassert.Equal(t, MinFunding, pool)
	uassert.Equal(t, MinFunding, PoolOf(owner1))
	uassert.Equal(t, b.pooled+MinFunding, TotalPooled())
	uassert.Equal(t, b.held+MinFunding, Held())
	uassert.Equal(t, b.credit, UnclaimedCredit())
	uassert.Equal(t, b.fees, FeesAccrued())
	assertSolvent(t)

	// Funding again accumulates into the same pool.
	pool = fundAs(cur, owner1, 2*MinFunding)
	uassert.Equal(t, 3*MinFunding, pool)

	// A second owner's pool is independent.
	fundAs(cur, owner2, MinFunding)
	uassert.Equal(t, 3*MinFunding, PoolOf(owner1))
	uassert.Equal(t, MinFunding, PoolOf(owner2))
	assertSolvent(t)

	uassert.Equal(t, 3*MinFunding, withdrawAllAs(cur, owner1))
	uassert.Equal(t, MinFunding, withdrawAllAs(cur, owner2))
	uassert.Equal(t, b.pooled, TotalPooled())
	// setPool removes a zeroed entry rather than storing 0.
	uassert.Equal(t, int64(0), PoolOf(owner1))
}

func TestFundGuards(cur realm, t *testing.T) {
	begin()

	// coinio's receipt shape: a realm-routed payment is refused by the
	// primitive, not by anything this file could forget to write.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	testing.SetOriginSend(ugnot(MinFunding))
	uassert.AbortsWithMessage(t, cur,
		"coinio: payment must be a direct EOA call with -send (realms and maketx-run are rejected)",
		func() { Fund(cross(cur)) })
	testing.SetOriginSend(nil)

	// Wrong denomination.
	testing.SetRealm(testing.NewUserRealm(owner1))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("foocoin", MinFunding)))
	uassert.AbortsWithMessage(t, cur, "coinio: send exactly one coin type: ugnot",
		func() { Fund(cross(cur)) })
	testing.SetOriginSend(nil)

	// Below the minimum.
	testing.SetRealm(testing.NewUserRealm(owner1))
	testing.SetOriginSend(ugnot(MinFunding - 1))
	testing.IssueCoins(Address(), ugnot(MinFunding-1))
	uassert.AbortsWithMessage(t, cur, "fund at least 1000000ugnot",
		func() { Fund(cross(cur)) })
	testing.SetOriginSend(nil)
	assertSolvent(t)
}

func TestWithdrawPoolGuards(cur realm, t *testing.T) {
	b := begin()
	fundAs(cur, owner1, 3*MinFunding)

	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "amount exceeds pool",
		func() { WithdrawPool(cross(cur), 3*MinFunding+1) })

	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "amount must be positive",
		func() { WithdrawPool(cross(cur), 0) })

	// A partial withdrawal reports the REMAINDER; the all-form reports the
	// AMOUNT. The asymmetry is deliberate and documented.
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.Equal(t, 2*MinFunding, WithdrawPool(cross(cur), MinFunding))
	uassert.Equal(t, 2*MinFunding, withdrawAllAs(cur, owner1))

	testing.SetRealm(testing.NewUserRealm(owner2))
	uassert.AbortsWithMessage(t, cur, "no pool to withdraw",
		func() { WithdrawPoolAll(cross(cur)) })
	uassert.Equal(t, b.pooled, TotalPooled())
	assertSolvent(t)
}

// --- desks ---

func TestOpenDeskGuards(cur realm, t *testing.T) {
	begin()

	// An unfunded address cannot open a desk at all.
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "fund a pool before opening a desk",
		func() {
			OpenDesk(cross(cur), approver1, "", MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
		})

	fundAs(cur, owner1, 10*MinFunding)

	// An all-uppercase spelling passes IsValid() — the bech32 decoder
	// lowercases before checksumming — and would brick the desk, because
	// Approve authenticates against cur.Previous().Address(), which is
	// always canonical. Measured here rather than argued.
	upper := address(strings.ToUpper(string(approver1)))
	uassert.True(t, upper.IsValid())
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur,
		"approver is not a valid address in canonical (lowercase) form",
		func() {
			OpenDesk(cross(cur), upper, "", MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
		})

	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur,
		"approver is not a valid address in canonical (lowercase) form",
		func() {
			OpenDesk(cross(cur), address("not-an-address"), "",
				MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
		})

	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "label exceeds 64 bytes",
		func() {
			OpenDesk(cross(cur), approver1, strings.Repeat("x", MaxLabelLen+1),
				MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
		})

	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "perPeriod must be at least 1000ugnot",
		func() {
			OpenDesk(cross(cur), approver1, "", MinPerPeriod-1,
				MinPeriodBlocks, 0, farExpiry())
		})

	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur,
		"periodLength must be 0 (lifetime) or at least 100 blocks",
		func() {
			OpenDesk(cross(cur), approver1, "", MinPerPeriod,
				MinPeriodBlocks-1, 0, farExpiry())
		})

	// A label at exactly the bound is accepted: the check is > and not >=.
	id := openDeskWithLabel(cur, owner1, approver1,
		strings.Repeat("y", MaxLabelLen))
	uassert.Equal(t, MaxLabelLen, len(DeskLabel(id)))
	closeDeskAs(cur, owner1, id)

	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

func openDeskWithLabel(cur realm, from, approver address, label string) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return OpenDesk(cross(cur), approver, label, MinPerPeriod,
		MinPeriodBlocks, 0, farExpiry())
}

func TestOpenDeskPerOwnerCap(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner2, MinFunding)

	ids := []int64{}
	for i := int64(0); i < MaxDesksPerOwner; i++ {
		ids = append(ids, openDeskAs(cur, owner2, approver1,
			MinPerPeriod, MinPeriodBlocks, 0, farExpiry()))
	}
	uassert.Equal(t, MaxDesksPerOwner, DesksOf(owner2))

	testing.SetRealm(testing.NewUserRealm(owner2))
	uassert.AbortsWithMessage(t, cur, "owner already has 16 live desks",
		func() {
			OpenDesk(cross(cur), approver1, "", MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
		})

	// Closing one frees exactly one slot — the counter is not merely
	// decremented somewhere, it is decremented to a value that admits one
	// more desk and no more.
	closeDeskAs(cur, owner2, ids[0])
	uassert.Equal(t, MaxDesksPerOwner-1, DesksOf(owner2))
	again := openDeskAs(cur, owner2, approver1, MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
	ids = append(ids[1:], again)

	testing.SetRealm(testing.NewUserRealm(owner2))
	uassert.AbortsWithMessage(t, cur, "owner already has 16 live desks",
		func() {
			OpenDesk(cross(cur), approver1, "", MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
		})

	for _, id := range ids {
		closeDeskAs(cur, owner2, id)
	}
	uassert.Equal(t, int64(0), DesksOf(owner2))
	withdrawAllAs(cur, owner2)
	assertSolvent(t)
}

func TestCloseDeskIsOwnerOnlyAndIdsAreNotReused(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, MinPerPeriod, MinPeriodBlocks, 0, farExpiry())

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "owner only",
		func() { CloseDesk(cross(cur), id) })
	// The approver is not the owner either: appointing someone to decide
	// does not appoint them to end the arrangement.
	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur, "owner only",
		func() { CloseDesk(cross(cur), id) })

	closeDeskAs(cur, owner1, id)
	uassert.PanicsWithMessage(t, cur, "unknown desk id",
		func() { DeskInfo(id) })

	next := openDeskAs(cur, owner1, approver1, MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
	uassert.Equal(t, id+1, next)
	closeDeskAs(cur, owner1, next)

	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

func TestAmendDeskDirectionality(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 100*MinFunding)
	// v2: every amendment restates the desk's expiry (0 is refused), so
	// the per-window cap is the only term these steps move.
	exp := farExpiry()
	id := openDeskAs(cur, owner1, approver1, 10*MinPerPeriod,
		MinPeriodBlocks, 0, exp)

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "owner only",
		func() { AmendDesk(cross(cur), id, MinPerPeriod, 0, exp) })

	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "perPeriod must be at least 1000ugnot",
		func() { AmendDesk(cross(cur), id, MinPerPeriod-1, 0, exp) })

	// A TIGHTENING applies immediately.
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.True(t, AmendDesk(cross(cur), id, 2*MinPerPeriod, 0, exp))
	_, _, perPeriod, _, _, _, _, _, _ := DeskInfo(id)
	uassert.Equal(t, 2*MinPerPeriod, perPeriod)
	_, _, _, pending := PendingTerms(id)
	uassert.False(t, pending)

	// A LOOSENING is queued for the next boundary; the live terms do not
	// move and the queued ones are visible.
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.False(t, AmendDesk(cross(cur), id, 9*MinPerPeriod, 0, exp))
	_, _, perPeriod, _, _, _, _, _, _ = DeskInfo(id)
	uassert.Equal(t, 2*MinPerPeriod, perPeriod)
	qPer, _, _, pending := PendingTerms(id)
	uassert.True(t, pending)
	uassert.Equal(t, 9*MinPerPeriod, qPer)

	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

func TestReapDeskRequiresExpiry(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	now := Height()
	never := openDeskAs(cur, owner1, approver1, MinPerPeriod, MinPeriodBlocks, 0, farExpiry())
	soon := openDeskAs(cur, owner1, approver1, MinPerPeriod, MinPeriodBlocks, 0,
		now+MinPeriodBlocks)

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "spendbook: allowance has not expired",
		func() { ReapDesk(cross(cur), never) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "spendbook: allowance has not expired",
		func() { ReapDesk(cross(cur), soon) })

	testing.SkipHeights(MinPeriodBlocks + 1)
	uassert.True(t, IsDeskExpired(soon))
	uassert.False(t, IsDeskExpired(never))

	// Permissionless: mallory, who owns nothing here, may reap it.
	testing.SetRealm(testing.NewUserRealm(mallory))
	ReapDesk(cross(cur), soon)
	uassert.PanicsWithMessage(t, cur, "unknown desk id",
		func() { DeskInfo(soon) })

	// A desk whose expiry is still ahead cannot be reaped by anyone. (v1's
	// `never` desk had no expiry at all; v2 refuses that, so it is opened
	// with the furthest expiry allowed.)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "spendbook: allowance has not expired",
		func() { ReapDesk(cross(cur), never) })

	closeDeskAs(cur, owner1, never)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

// TestAmendDeskQueuedExpiryTakesEffectAtTheBoundary replaces v1's
// TestAmendDeskQueuedExpiryIsLostAtTheOldExpiry, which pinned AUDIT Y1 as a
// change-detector and said it would fail "if a future spendbook version
// routes IsExpired through at(), which is exactly when this record needs
// re-reading". v2 imports that version, spendbook/v2. The setup is v1's; the
// assertions are the opposite ones.
//
// A widening amendment to ExpiresAt is still QUEUED. From the next window
// boundary it governs, with no further call: the desk is alive past the OLD
// expiry, nobody can reap it there, an approval past the old expiry
// succeeds, and every view agrees (PendingTerms no longer reports it as
// queued, DeskInfo reports it as the expiry).
func TestAmendDeskQueuedExpiryTakesEffectAtTheBoundary(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 100*MinFunding)
	now := Height()
	// The old expiry must sit AFTER the next window boundary, or spendbook
	// refuses to queue the loosening at all (ErrNoBoundary).
	oldExpiry := now + MinPeriodBlocks + 50
	extended := oldExpiry + 100_000
	id := openDeskAs(cur, owner1, approver1, MinPerPeriod, MinPeriodBlocks,
		0, oldExpiry)

	// Widening an expiry is a LOOSENING, so it queues rather than applies.
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.False(t, AmendDesk(cross(cur), id, MinPerPeriod, 0, extended))
	_, _, qExpiry, pending := PendingTerms(id)
	uassert.True(t, pending)
	uassert.Equal(t, extended, qExpiry)
	_, _, _, _, _, liveExpiry, _, _, _ := DeskInfo(id)
	uassert.Equal(t, oldExpiry, liveExpiry, "before the boundary the old expiry governs")

	// Past the old expiry, with no Approve and no restated amendment in
	// between. Every read agrees: the extension governs.
	testing.SkipHeights(MinPeriodBlocks + 51)
	uassert.True(t, Height() > oldExpiry)
	uassert.False(t, IsDeskExpired(id))
	_, _, _, pending2 := PendingTerms(id)
	uassert.False(t, pending2, "an amendment in force is not pending")
	_, _, _, _, _, liveExpiry2, _, _, _ := DeskInfo(id)
	uassert.Equal(t, extended, liveExpiry2)

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "spendbook: allowance has not expired",
		func() { ReapDesk(cross(cur), id) })

	// And the desk still settles: an approval past the old expiry.
	req := submitAs(cur, claimant1, id, MinPerPeriod, "past the old expiry")
	approveAs(cur, approver1, req)
	claimAs(cur, claimant1)

	closeDeskAs(cur, owner1, id)
	drainFees(cur)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

// TestAmendDeskQueuedExpiryRestatementAndEdges replaces v1's
// TestAmendDeskQueuedExpiryIsRescuableOnlyInsideTheWindow. Under spendbook
// v1 the "rescue" (restating the amendment after the boundary) was the only
// way to keep an extension; under spendbook/v2 it is unnecessary but still
// harmless. The edges v2 relies on for renewing a desk (W4D-1):
//
//   - BEFORE the boundary a restatement is queued again, not applied;
//   - AFTER the boundary it is equal to the terms in force and applies;
//   - a desk extended in time is alive past the old expiry even when
//     nobody restates anything (v1 refused the restatement with "allowance
//     has expired" there, because it read the old expiry);
//   - an extension asked for when the next boundary is NOT before the
//     current expiry is refused outright rather than queued to be lost.
func TestAmendDeskQueuedExpiryRestatementAndEdges(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 100*MinFunding)
	now := Height()
	oldExpiry := now + MinPeriodBlocks + 50
	extended := oldExpiry + 100_000
	id := openDeskAs(cur, owner1, approver1, MinPerPeriod, MinPeriodBlocks,
		0, oldExpiry)

	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.False(t, AmendDesk(cross(cur), id, MinPerPeriod, 0, extended))

	// BEFORE the boundary: still window 0, so the restatement is judged
	// against the unrolled terms and is queued again, not applied.
	testing.SkipHeights(10)
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.False(t, AmendDesk(cross(cur), id, MinPerPeriod, 0, extended))
	_, _, _, pending := PendingTerms(id)
	uassert.True(t, pending)

	// AFTER the boundary: Amend rolls the pending terms into the live ones
	// first, and the restatement is then equal to them and applies.
	testing.SkipHeights(MinPeriodBlocks)
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.True(t, AmendDesk(cross(cur), id, MinPerPeriod, 0, extended))
	_, _, _, pending = PendingTerms(id)
	uassert.False(t, pending)

	// Past what was the old expiry: alive, and not reapable.
	testing.SkipHeights(100)
	uassert.False(t, IsDeskExpired(id))
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "spendbook: allowance has not expired",
		func() { ReapDesk(cross(cur), id) })

	// A desk extended in time and NOT restated: past its old expiry the
	// owner can still amend it, because the extension governs.
	lateExpiry := Height() + MinPeriodBlocks + 50
	lateID := openDeskAs(cur, owner1, approver1, MinPerPeriod,
		MinPeriodBlocks, 0, lateExpiry)
	lateExtended := Height() + 200_000
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.False(t, AmendDesk(cross(cur), lateID, MinPerPeriod, 0, lateExtended))
	testing.SkipHeights(MinPeriodBlocks + 51)
	uassert.True(t, Height() > lateExpiry)
	uassert.False(t, IsDeskExpired(lateID))
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.True(t, AmendDesk(cross(cur), lateID, MinPerPeriod, 0, lateExtended))

	// An extension that would wait for a boundary at or after the current
	// expiry is refused, and the desk then expires on schedule.
	shortExpiry := Height() + MinPeriodBlocks/2
	shortID := openDeskAs(cur, owner1, approver1, MinPerPeriod,
		MinPeriodBlocks, 0, shortExpiry)
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "spendbook: no reachable next window boundary",
		func() { AmendDesk(cross(cur), shortID, MinPerPeriod, 0, shortExpiry+1_000) })
	testing.SkipHeights(MinPeriodBlocks / 2)
	uassert.True(t, IsDeskExpired(shortID))
	testing.SetRealm(testing.NewUserRealm(mallory))
	ReapDesk(cross(cur), shortID)

	closeDeskAs(cur, owner1, id)
	closeDeskAs(cur, owner1, lateID)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

// --- submitting ---

func TestSubmitIsPermissionlessAndReservesNothing(cur realm, t *testing.T) {
	b := begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())

	pooledBefore := TotalPooled()
	liabBefore := Liabilities()

	// claimant1 has no relationship to the desk, has never funded
	// anything, and is not known to anyone. That is the point.
	req := submitAs(cur, claimant1, id, 2*MinFunding, "taxi to the airport")
	uassert.Equal(t, b.requests+1, LiveRequests())
	uassert.Equal(t, int64(1), OpenRequestsOf(claimant1))
	uassert.Equal(t, int64(1), OpenRequestsAt(id))

	// NOTHING MOVED. This is the claim the package doc makes loudest, and
	// the one a reader is most likely to assume the other way.
	uassert.Equal(t, pooledBefore, TotalPooled())
	uassert.Equal(t, liabBefore, Liabilities())
	uassert.Equal(t, int64(0), CreditOf(claimant1))

	deskID, who, amount, feeBps, submittedAt, expiresAt := RequestInfo(req)
	uassert.Equal(t, id, deskID)
	uassert.Equal(t, claimant1, who)
	uassert.Equal(t, 2*MinFunding, amount)
	uassert.Equal(t, ApprovalFeeBps, feeBps)
	uassert.Equal(t, submittedAt+RequestTTL, expiresAt)
	uassert.Equal(t, "taxi to the airport", RequestMemo(req))
	uassert.False(t, IsRequestExpired(req))

	// Ten pending requests against a pool that can cover two are all ten
	// submittable: a pending request is not a reservation.
	for i := 0; i < 5; i++ {
		submitAs(cur, claimant2, id, 9*MinFunding, "conference travel")
	}
	uassert.Equal(t, int64(5), OpenRequestsOf(claimant2))
	uassert.Equal(t, liabBefore, Liabilities())
	assertCountersAgree(t)
	assertSolvent(t)

	// tidy
	retractAs(cur, claimant1, req)
	clearDesk(cur, id)
	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	uassert.Equal(t, b.requests, LiveRequests())
	assertCountersAgree(t)
}

// clearDesk retracts every pending request at a desk, as their claimants.
// Iterating and mutating in the same pass is what the realm deliberately
// does NOT do; a test may, because it owns the whole tree.
func clearDesk(cur realm, deskID int64) {
	for {
		var found int64
		var who address
		requests.Iterate("", "", func(_ string, v any) bool {
			r := v.(*request)
			if r.deskID == deskID {
				found, who = r.id, r.claimant
				return true
			}
			return false
		})
		if found == 0 {
			return
		}
		retractAs(cur, who, found)
		// PROGRESS IS ASSERTED, not assumed, and this line is the whole
		// reason the helper is worth reading. The sabotage sweep's
		// "Retract: the request is not removed" case left this loop
		// spinning forever: the realm defect was real and detectable, but
		// it reached the harness as "the suite did not run" -- a caught
		// defect wearing the costume of a broken tool, which is the most
		// expensive kind of wrong here. An unbounded drain loop in a test
		// helper converts any failure-to-remove bug into a hang. With this
		// check the same defect is a named panic in milliseconds.
		if requests.Has(padID(found)) {
			panic("clearDesk made no progress: Retract left request " +
				itoa(found) + " in the tree")
		}
	}
}

func TestSubmitGuards(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())

	testing.SetRealm(testing.NewUserRealm(claimant1))
	uassert.AbortsWithMessage(t, cur, "unknown desk id",
		func() { Submit(cross(cur), id+999, MinRequestAmount, "x") })

	testing.SetRealm(testing.NewUserRealm(claimant1))
	uassert.AbortsWithMessage(t, cur, "request at least 1000ugnot",
		func() { Submit(cross(cur), id, MinRequestAmount-1, "x") })

	testing.SetRealm(testing.NewUserRealm(claimant1))
	uassert.AbortsWithMessage(t, cur, "memo is required: describe the expense",
		func() { Submit(cross(cur), id, MinRequestAmount, "") })

	testing.SetRealm(testing.NewUserRealm(claimant1))
	uassert.AbortsWithMessage(t, cur, "memo exceeds 160 bytes",
		func() {
			Submit(cross(cur), id, MinRequestAmount,
				strings.Repeat("m", MaxMemoLen+1))
		})

	// At exactly the bound it is accepted: the check is > and not >=.
	ok := submitAs(cur, claimant1, id, MinRequestAmount,
		strings.Repeat("m", MaxMemoLen))
	uassert.Equal(t, MaxMemoLen, len(RequestMemo(ok)))

	// A stray send on a non-payable entrypoint is refused rather than
	// silently becoming sweepable surplus.
	testing.SetRealm(testing.NewUserRealm(claimant1))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, "this entrypoint does not accept coins",
		func() { Submit(cross(cur), id, MinRequestAmount, "stray") })
	testing.SetOriginSend(nil)

	retractAs(cur, claimant1, ok)
	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

func TestSubmitPerClaimantCap(cur realm, t *testing.T) {
	b := begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())

	ids := []int64{}
	for i := int64(0); i < MaxOpenPerClaimant; i++ {
		ids = append(ids, submitAs(cur, claimant1, id, MinRequestAmount, "receipt"))
	}
	uassert.Equal(t, MaxOpenPerClaimant, OpenRequestsOf(claimant1))

	testing.SetRealm(testing.NewUserRealm(claimant1))
	uassert.AbortsWithMessage(t, cur, "you already have 16 pending requests",
		func() { Submit(cross(cur), id, MinRequestAmount, "one more") })

	// The cap is PER CLAIMANT: a second address is unaffected, which is
	// exactly why the package doc calls this a grief-cost multiplier and
	// not a defence.
	other := submitAs(cur, claimant2, id, MinRequestAmount, "unaffected")
	uassert.Equal(t, int64(1), OpenRequestsOf(claimant2))

	// Retracting one frees exactly one slot.
	retractAs(cur, claimant1, ids[0])
	uassert.Equal(t, MaxOpenPerClaimant-1, OpenRequestsOf(claimant1))
	ids = append(ids[1:], submitAs(cur, claimant1, id, MinRequestAmount, "refilled"))
	testing.SetRealm(testing.NewUserRealm(claimant1))
	uassert.AbortsWithMessage(t, cur, "you already have 16 pending requests",
		func() { Submit(cross(cur), id, MinRequestAmount, "still full") })

	for _, r := range ids {
		retractAs(cur, claimant1, r)
	}
	retractAs(cur, claimant2, other)
	uassert.Equal(t, int64(0), OpenRequestsOf(claimant1))
	uassert.Equal(t, b.requests, LiveRequests())
	assertCountersAgree(t)

	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

func TestSubmitPerDeskCap(cur realm, t *testing.T) {
	b := begin()
	fundAs(cur, owner1, 10*MinFunding)
	busy := openDeskAs(cur, owner1, approver1, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())
	calm := openDeskAs(cur, owner1, approver2, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())

	// MaxOpenPerDesk is 64 and MaxOpenPerClaimant is 16, so filling one
	// desk takes four distinct claimants — which is also the measurement
	// proving the two caps are independent rather than one masking the
	// other.
	fillers := []address{claimant1, claimant2, mallory, scratch}
	for _, who := range fillers {
		for i := int64(0); i < MaxOpenPerClaimant; i++ {
			submitAs(cur, who, busy, MinRequestAmount, "filling")
		}
	}
	uassert.Equal(t, MaxOpenPerDesk, OpenRequestsAt(busy))

	testing.SetRealm(testing.NewUserRealm(owner2))
	uassert.AbortsWithMessage(t, cur, "this desk already has 64 pending requests",
		func() { Submit(cross(cur), busy, MinRequestAmount, "turned away") })

	// The other desk is untouched: filling one desk denies that desk only.
	spare := submitAs(cur, owner2, calm, MinRequestAmount, "other desk")
	uassert.Equal(t, int64(1), OpenRequestsAt(calm))

	retractAs(cur, owner2, spare)
	clearDesk(cur, busy)
	uassert.Equal(t, int64(0), OpenRequestsAt(busy))
	uassert.Equal(t, b.requests, LiveRequests())
	assertCountersAgree(t)

	closeDeskAs(cur, owner1, busy)
	closeDeskAs(cur, owner1, calm)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

// --- approving: the core ---

func TestApproveSettlesAtomically(cur realm, t *testing.T) {
	b := begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())
	req := submitAs(cur, claimant1, id, 2*MinFunding, "hotel")

	gross := 2 * MinFunding
	fee := gross * ApprovalFeeBps / 10000
	net := gross - fee

	credited := approveAs(cur, approver1, req)
	uassert.Equal(t, net, credited)

	// The gross left the owner's pool; the net plus the fee landed in the
	// ledger; H did not move at all. That last clause is the reason
	// Approve has no payout to fail.
	uassert.Equal(t, 8*MinFunding, PoolOf(owner1))
	uassert.Equal(t, b.pooled+8*MinFunding, TotalPooled())
	uassert.Equal(t, net, CreditOf(claimant1))
	uassert.Equal(t, b.fees+fee, FeesAccrued())
	uassert.Equal(t, b.held+10*MinFunding, Held())
	assertSolvent(t)

	// The request is gone, not marked.
	uassert.Equal(t, b.requests, LiveRequests())
	uassert.Equal(t, int64(0), OpenRequestsOf(claimant1))
	uassert.Equal(t, int64(0), OpenRequestsAt(id))
	uassert.PanicsWithMessage(t, cur, "unknown request id",
		func() { RequestInfo(req) })
	assertCountersAgree(t)

	// The desk's authority was consumed by the GROSS, so the desk bounds
	// the OWNER'S OUTFLOW rather than the claimant's receipt.
	approvedWindow, approvedTotal, _, approvals, rejections, pending := DeskUsage(id)
	uassert.Equal(t, gross, approvedWindow)
	uassert.Equal(t, gross, approvedTotal)
	uassert.Equal(t, int64(1), approvals)
	uassert.Equal(t, int64(0), rejections)
	uassert.Equal(t, int64(0), pending)
	uassert.Equal(t, 5*MinFunding-gross, Remaining(id))

	// And the claimant pulls it out separately.
	before := balanceOf(claimant1)
	uassert.Equal(t, net, claimAs(cur, claimant1))
	uassert.Equal(t, before+net, balanceOf(claimant1))
	uassert.Equal(t, int64(0), CreditOf(claimant1))

	testing.SetRealm(testing.NewUserRealm(claimant1))
	uassert.AbortsWithMessage(t, cur, "no credit to claim",
		func() { Claim(cross(cur)) })

	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	drainFees(cur)
	assertSolvent(t)
}

func drainFees(cur realm) {
	if FeesAccrued() > 0 {
		testing.SetRealm(testing.NewUserRealm(scratch))
		WithdrawFees(cross(cur))
	}
}

func TestApproveIsApproverOnly(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())
	req := submitAs(cur, claimant1, id, MinFunding, "parking")

	// Not the owner's call to make. This is the realm's whole point: the
	// owner delegated the DECISION, and cannot take it back by acting
	// directly — only by closing the desk.
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "approver only",
		func() { Approve(cross(cur), req) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "approver only",
		func() { Approve(cross(cur), req) })
	// Not even the claimant, obviously.
	testing.SetRealm(testing.NewUserRealm(claimant1))
	uassert.AbortsWithMessage(t, cur, "approver only",
		func() { Approve(cross(cur), req) })
	// Nor another desk's approver.
	testing.SetRealm(testing.NewUserRealm(approver2))
	uassert.AbortsWithMessage(t, cur, "approver only",
		func() { Approve(cross(cur), req) })

	retractAs(cur, claimant1, req)
	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

func TestApproveSelfApprovalConsumesNothing(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())

	// The approver submits at their own desk. Permitted at Submit — an
	// approver may legitimately file expenses — and refused at Approve.
	req := submitAs(cur, approver1, id, MinFunding, "my own lunch")

	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur,
		"an approver cannot approve their own request",
		func() { Approve(cross(cur), req) })

	// Nothing consumed, in either the pool or the window. Asserted
	// directly rather than relying on a rollback this harness does not
	// perform.
	uassert.Equal(t, 10*MinFunding, PoolOf(owner1))
	uassert.Equal(t, 5*MinFunding, Remaining(id))
	uassert.Equal(t, int64(0), CreditOf(approver1))

	// The blocker view reports the same reason the entrypoint does.
	uassert.Equal(t,
		"the desk's approver is the claimant; self-approval is refused",
		ApprovalBlocker(req))

	// The rule is PER-APPROVAL, not per-desk: routing the same claim
	// through a second desk the same address also approves does not help.
	id2 := openDeskAs(cur, owner1, approver1, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())
	req2 := submitAs(cur, approver1, id2, MinFunding, "same lunch, other desk")
	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur,
		"an approver cannot approve their own request",
		func() { Approve(cross(cur), req2) })

	// What DOES work is a second approver. The conflict is the identity,
	// not the request.
	id3 := openDeskAs(cur, owner1, approver2, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())
	req3 := submitAs(cur, approver1, id3, MinFunding, "reviewed by someone else")
	net := approveAs(cur, approver2, req3)
	uassert.True(t, net > 0)
	uassert.Equal(t, net, CreditOf(approver1))

	claimAs(cur, approver1)
	retractAs(cur, approver1, req)
	retractAs(cur, approver1, req2)
	closeDeskAs(cur, owner1, id)
	closeDeskAs(cur, owner1, id2)
	closeDeskAs(cur, owner1, id3)
	withdrawAllAs(cur, owner1)
	drainFees(cur)
	assertSolvent(t)
	assertCountersAgree(t)
}

func TestApproveSolvencyRefusalConsumesNothing(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 2*MinFunding)
	// Authority far exceeds the pool: the desk permits 50 GNOT, the owner
	// holds 2.
	id := openDeskAs(cur, owner1, approver1, 50*MinFunding, MinPeriodBlocks, 0, farExpiry())
	req := submitAs(cur, claimant1, id, 3*MinFunding, "over the pool")

	// Approvable is the honest figure and reports the pool, not the terms.
	uassert.Equal(t, 50*MinFunding, Remaining(id))
	uassert.Equal(t, 2*MinFunding, Approvable(id))
	uassert.Equal(t, "the owner's pool cannot cover this request",
		ApprovalBlocker(req))

	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur, "owner's pool cannot cover this request",
		func() { Approve(cross(cur), req) })

	// The ORDER is the claim: solvency is checked BEFORE the allowance is
	// consumed, so a refusal for insolvency burns no window capacity. If
	// the two were swapped this assertion is what fails, and nothing else
	// in the suite would notice.
	uassert.Equal(t, 50*MinFunding, Remaining(id))
	approvedWindow, approvedTotal, _, approvals, _, _ := DeskUsage(id)
	uassert.Equal(t, int64(0), approvedWindow)
	uassert.Equal(t, int64(0), approvedTotal)
	uassert.Equal(t, int64(0), approvals)
	uassert.Equal(t, 2*MinFunding, PoolOf(owner1))
	uassert.Equal(t, int64(0), CreditOf(claimant1))

	// Funding the gap makes the same request settle, unchanged.
	fundAs(cur, owner1, 2*MinFunding)
	uassert.Equal(t, "", ApprovalBlocker(req))
	net := approveAs(cur, approver1, req)
	uassert.True(t, net > 0)
	uassert.Equal(t, 3*MinFunding, DeskApprovedTotal(id))

	claimAs(cur, claimant1)
	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	drainFees(cur)
	assertSolvent(t)
}

// DeskApprovedTotal is a test-local reader for the desk's lifetime gross,
// which DeskUsage returns positionally. Named here so the assertion above
// reads as the claim it is making rather than as a tuple index.
func DeskApprovedTotal(id int64) int64 {
	_, total, _, _, _, _ := DeskUsage(id)
	return total
}

func TestApproveRespectsTheWindowCap(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 100*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 2*MinFunding, MinPeriodBlocks, 0, farExpiry())

	a := submitAs(cur, claimant1, id, 2*MinFunding, "first")
	b2 := submitAs(cur, claimant1, id, MinRequestAmount, "second, same window")
	approveAs(cur, approver1, a)
	uassert.Equal(t, int64(0), Remaining(id))

	// The second request is authorized-exhausted, not insolvent: the pool
	// is full. The blocker view must name the right one of the two.
	uassert.True(t, PoolOf(owner1) > MinRequestAmount)
	uassert.Equal(t,
		"the desk's authority does not cover this request at this height "+
			"(window cap spent, lifetime cap reached, or expired)",
		ApprovalBlocker(b2))
	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur, "spendbook: amount exceeds the window cap",
		func() { Approve(cross(cur), b2) })

	// The window is ANCHORED, so crossing the boundary refills it and the
	// in-window figure RESETS rather than carrying. windowAt/spentInWindow
	// are pinned to the primitive here: the assertion can only hold if
	// this realm's index agreed with spendbook's at the moment of write.
	testing.SkipHeights(MinPeriodBlocks)
	uassert.Equal(t, 2*MinFunding, Remaining(id))
	approvedWindow, approvedTotal, _, _, _, _ := DeskUsage(id)
	uassert.Equal(t, int64(0), approvedWindow)
	uassert.Equal(t, 2*MinFunding, approvedTotal)

	net := approveAs(cur, approver1, b2)
	uassert.True(t, net > 0)
	approvedWindow, approvedTotal, _, _, _, _ = DeskUsage(id)
	uassert.Equal(t, MinRequestAmount, approvedWindow)
	uassert.Equal(t, 2*MinFunding+MinRequestAmount, approvedTotal)

	claimAs(cur, claimant1)
	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	drainFees(cur)
	assertSolvent(t)
}

func TestApproveRefusesAnExpiredRequest(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 5*MinFunding, 0, 0, farExpiry())
	req := submitAs(cur, claimant1, id, MinFunding, "stale receipt")

	testing.SkipHeights(RequestTTL)
	uassert.True(t, IsRequestExpired(req))
	uassert.Equal(t, "the request has expired", ApprovalBlocker(req))

	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur,
		"request has expired; anyone may ExpireRequest it",
		func() { Approve(cross(cur), req) })
	uassert.Equal(t, int64(0), CreditOf(claimant1))
	uassert.Equal(t, 10*MinFunding, PoolOf(owner1))
	uassert.Equal(t, 5*MinFunding, Remaining(id))

	// Permissionless clearing, with the storage refund as the incentive.
	testing.SetRealm(testing.NewUserRealm(mallory))
	ExpireRequest(cross(cur), req)
	uassert.PanicsWithMessage(t, cur, "unknown request id",
		func() { RequestInfo(req) })
	uassert.Equal(t, int64(0), OpenRequestsOf(claimant1))
	uassert.Equal(t, int64(0), OpenRequestsAt(id))
	assertCountersAgree(t)

	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

func TestExpireRequestRefusedBeforeExpiry(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 5*MinFunding, 0, 0, farExpiry())
	req := submitAs(cur, claimant1, id, MinFunding, "fresh")

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "request has not expired yet",
		func() { ExpireRequest(cross(cur), req) })

	// Exactly one block short is still too early; the comparison is
	// now >= expiresAt, so the boundary block itself is clearable.
	testing.SkipHeights(RequestTTL - 1)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "request has not expired yet",
		func() { ExpireRequest(cross(cur), req) })
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(mallory))
	ExpireRequest(cross(cur), req)

	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
	assertCountersAgree(t)
}

// --- rejecting and retracting ---

func TestRejectMovesNothingAndConsumesNoAuthority(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 2*MinFunding, MinPeriodBlocks, 0, farExpiry())

	testing.SetRealm(testing.NewUserRealm(mallory))
	req := Submit(cross(cur), id, 2*MinFunding, "a lavish dinner")

	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "approver only",
		func() { Reject(cross(cur), req, "no") })
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "approver only",
		func() { Reject(cross(cur), req, "yes please") })
	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur, "reason exceeds 160 bytes",
		func() {
			Reject(cross(cur), req, strings.Repeat("r", MaxMemoLen+1))
		})

	rejectAs(cur, approver1, req, "not a business expense")

	// Nothing moved, and the window is INTACT — an approver must be able
	// to say no as often as necessary without spending the owner's cap.
	uassert.Equal(t, 10*MinFunding, PoolOf(owner1))
	uassert.Equal(t, int64(0), CreditOf(mallory))
	uassert.Equal(t, 2*MinFunding, Remaining(id))
	_, _, _, approvals, rejections, pending := DeskUsage(id)
	uassert.Equal(t, int64(0), approvals)
	uassert.Equal(t, int64(1), rejections)
	uassert.Equal(t, int64(0), pending)
	uassert.PanicsWithMessage(t, cur, "unknown request id",
		func() { RequestInfo(req) })
	assertCountersAgree(t)

	// Rejecting an EXPIRED request is allowed, so an approver who wants
	// the record to carry a reason need not race the expiry.
	stale := submitAs(cur, mallory, id, MinRequestAmount, "also no")
	testing.SkipHeights(RequestTTL + 1)
	rejectAs(cur, approver1, stale, "expired and also declined")
	uassert.Equal(t, int64(2), DeskRejectionCount(id))

	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

func DeskRejectionCount(id int64) int64 {
	_, _, _, _, rejections, _ := DeskUsage(id)
	return rejections
}

func TestRetractIsClaimantOnly(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())
	req := submitAs(cur, claimant1, id, MinFunding, "mine")

	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur, "claimant only",
		func() { Retract(cross(cur), req) })
	testing.SetRealm(testing.NewUserRealm(owner1))
	uassert.AbortsWithMessage(t, cur, "claimant only",
		func() { Retract(cross(cur), req) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "claimant only",
		func() { Retract(cross(cur), req) })

	retractAs(cur, claimant1, req)
	uassert.Equal(t, 10*MinFunding, PoolOf(owner1))
	uassert.Equal(t, 5*MinFunding, Remaining(id))
	assertCountersAgree(t)

	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

// --- the stranding rule ---

func TestClosedDeskStrandsItsRequests(cur realm, t *testing.T) {
	b := begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 5*MinFunding, 0, 0, farExpiry())
	keep := submitAs(cur, claimant1, id, MinFunding, "to be retracted")
	sweep := submitAs(cur, claimant2, id, MinFunding, "to be expired")
	uassert.Equal(t, int64(2), OpenRequestsAt(id))

	closeDeskAs(cur, owner1, id)

	// The documented consequence: the requests survive as records and can
	// never be approved. There is deliberately no cascade delete.
	uassert.Equal(t, b.requests+2, LiveRequests())
	deskID, _, _, _, _, _ := RequestInfo(keep)
	uassert.Equal(t, id, deskID)
	uassert.Equal(t,
		"the desk has been closed or reaped; this request can only be "+
			"retracted by its claimant or expired by anyone",
		ApprovalBlocker(keep))

	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur, "unknown desk id",
		func() { Approve(cross(cur), keep) })
	// Reject needs the desk too, so a closed desk's approver cannot even
	// decline. That is a consequence worth pinning rather than discovering.
	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur, "unknown desk id",
		func() { Reject(cross(cur), keep, "too late") })

	// Both escape hatches work. dropRequest must survive the missing
	// openByDesk counter (dropDesk removed it) rather than storing a
	// negative — this is the assertion that proves setDeskOpen's floor.
	retractAs(cur, claimant1, keep)
	uassert.Equal(t, int64(0), OpenRequestsAt(id))
	testing.SkipHeights(RequestTTL + 1)
	testing.SetRealm(testing.NewUserRealm(mallory))
	ExpireRequest(cross(cur), sweep)
	uassert.Equal(t, int64(0), OpenRequestsAt(id))
	uassert.Equal(t, b.requests, LiveRequests())
	assertCountersAgree(t)

	// And a new desk at the same owner starts with a clean counter even
	// though the old desk's id is gone forever.
	again := openDeskAs(cur, owner1, approver1, 5*MinFunding, 0, 0, farExpiry())
	uassert.Equal(t, int64(0), OpenRequestsAt(again))
	closeDeskAs(cur, owner1, again)

	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

func TestCreditSurvivesTheDeskThatSettledIt(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())
	req := submitAs(cur, claimant1, id, 2*MinFunding, "settled before closing")
	net := approveAs(cur, approver1, req)

	closeDeskAs(cur, owner1, id)

	// Closing the desk does not claw back what was already settled. The
	// claimant can still pull it, and the owner's WithdrawPoolAll cannot
	// reach it because it left the pool at approval time.
	uassert.Equal(t, net, CreditOf(claimant1))
	withdrawAllAs(cur, owner1)
	uassert.Equal(t, int64(0), PoolOf(owner1))
	uassert.Equal(t, net, CreditOf(claimant1))
	uassert.Equal(t, net, claimAs(cur, claimant1))

	drainFees(cur)
	assertSolvent(t)
}

func TestOwnerEmptyingThePoolBlocksApprovalButNotSettledCredit(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 5*MinFunding, MinPeriodBlocks, 0, farExpiry())
	settled := submitAs(cur, claimant1, id, 2*MinFunding, "approved in time")
	pendingReq := submitAs(cur, claimant2, id, 2*MinFunding, "approved too late")
	net := approveAs(cur, approver1, settled)

	// The owner leaves. There is no lock: this is the documented
	// divergence from an escrow, and the honest consequence is that the
	// pending request can no longer be settled.
	withdrawAllAs(cur, owner1)
	uassert.Equal(t, int64(0), Approvable(id))
	uassert.Equal(t, "the owner's pool cannot cover this request",
		ApprovalBlocker(pendingReq))
	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur, "owner's pool cannot cover this request",
		func() { Approve(cross(cur), pendingReq) })

	// What the owner could NOT reach is the already-settled credit.
	uassert.Equal(t, net, CreditOf(claimant1))
	uassert.Equal(t, net, claimAs(cur, claimant1))

	retractAs(cur, claimant2, pendingReq)
	closeDeskAs(cur, owner1, id)
	drainFees(cur)
	assertSolvent(t)
}

// --- fees and surplus ---

func TestFeesAccrueAndWithdrawToTheFixedCollector(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 100*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 50*MinFunding, MinPeriodBlocks, 0, farExpiry())

	drainFees(cur)
	uassert.Equal(t, int64(0), FeesAccrued())

	testing.SetRealm(testing.NewUserRealm(scratch))
	uassert.AbortsWithMessage(t, cur, "no fees accrued",
		func() { WithdrawFees(cross(cur)) })

	req := submitAs(cur, claimant1, id, 10*MinFunding, "big one")
	gross := 10 * MinFunding
	fee := gross * ApprovalFeeBps / 10000
	approveAs(cur, approver1, req)
	uassert.Equal(t, fee, FeesAccrued())

	// Rounding favours the claimant: a gross that does not divide evenly
	// floors the fee down.
	odd := submitAs(cur, claimant1, id, MinRequestAmount+99, "odd amount")
	oddFee := (MinRequestAmount + 99) * ApprovalFeeBps / 10000
	approveAs(cur, approver1, odd)
	uassert.Equal(t, fee+oddFee, FeesAccrued())

	// Anyone may trigger the withdrawal; the destination is compile-time.
	before := balanceOf(FeeCollector)
	testing.SetRealm(testing.NewUserRealm(mallory))
	paid := WithdrawFees(cross(cur))
	uassert.Equal(t, fee+oddFee, paid)
	uassert.Equal(t, before+paid, balanceOf(FeeCollector))
	uassert.Equal(t, int64(0), FeesAccrued())

	claimAs(cur, claimant1)
	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

func TestSweepSurplusCannotReachLiabilities(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)

	// A settled approval is staged FIRST so the ledger holds both a
	// claimant credit and a fee, making Liabilities() strictly greater
	// than the pool. Without it the reserve could be sized from
	// totalPooled alone and every assertion below would still pass —
	// which is exactly what the sabotage sweep found. The three terms are
	// asserted distinct rather than merely non-zero.
	deskID := openDeskAs(cur, owner1, approver1, 500_000, MinPeriodBlocks, 0, farExpiry())
	req := submitAs(cur, claimant1, deskID, 100_000, "hotel")
	approveAs(cur, approver1, req)
	uassert.True(t, UnclaimedCredit() > 0)
	uassert.True(t, FeesAccrued() > 0)
	uassert.True(t, Liabilities() > TotalPooled())

	// With a liability in the way and nothing out of band, the primitive
	// ABORTS rather than reporting a successful transfer of zero.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "coinio: no surplus to sweep for ugnot",
		func() { SweepSurplus(cross(cur), Denom) })

	// An out-of-band arrival is sweepable down to — and never below — the
	// tracked liabilities.
	testing.IssueCoins(Address(), ugnot(7_777))
	uassert.Equal(t, int64(7_777), Surplus())
	liab := Liabilities()
	testing.SetRealm(testing.NewUserRealm(mallory))
	swept := SweepSurplus(cross(cur), Denom)
	uassert.Equal(t, int64(7_777), swept)
	uassert.Equal(t, liab, Held())
	uassert.Equal(t, int64(0), Surplus())

	// A foreign denom is swept in full: it is in no term of the invariant.
	testing.IssueCoins(Address(), chain.NewCoins(chain.NewCoin("foocoin", 42)))
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.Equal(t, int64(42), SweepSurplus(cross(cur), "foocoin"))

	// The credit survived the sweep: that is the claim, not that the sweep
	// returned a number.
	uassert.True(t, CreditOf(claimant1) > 0)
	claimAs(cur, claimant1)
	drainFees(cur)
	closeDeskAs(cur, owner1, deskID)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

// --- views and render ---

func TestViewsOnUnknownIdsPanicLocally(cur realm, t *testing.T) {
	begin()

	// PanicsWithMessage, not AbortsWithMessage, and the distinction is the
	// CALL SHAPE: these are plain accessors invoked from inside the same
	// package, so nothing crosses a realm boundary and the panic never
	// becomes an abort. Grepping the house idiom is how the wrong family
	// gets copied.
	uassert.PanicsWithMessage(t, cur, "unknown desk id",
		func() { DeskInfo(999_999) })
	uassert.PanicsWithMessage(t, cur, "unknown desk id",
		func() { DeskUsage(999_999) })
	uassert.PanicsWithMessage(t, cur, "unknown desk id",
		func() { DeskLabel(999_999) })
	uassert.PanicsWithMessage(t, cur, "unknown desk id",
		func() { Remaining(999_999) })
	uassert.PanicsWithMessage(t, cur, "unknown desk id",
		func() { Approvable(999_999) })
	uassert.PanicsWithMessage(t, cur, "unknown desk id",
		func() { PendingTerms(999_999) })
	uassert.PanicsWithMessage(t, cur, "unknown desk id",
		func() { IsDeskExpired(999_999) })

	uassert.PanicsWithMessage(t, cur, "unknown request id",
		func() { RequestInfo(999_999) })
	uassert.PanicsWithMessage(t, cur, "unknown request id",
		func() { RequestMemo(999_999) })
	uassert.PanicsWithMessage(t, cur, "unknown request id",
		func() { IsRequestExpired(999_999) })
	uassert.PanicsWithMessage(t, cur, "unknown request id",
		func() { ApprovalBlocker(999_999) })
}

func TestRenderPages(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	// The label and the memo are BOTH hostile, and they have to be: the
	// sabotage sweep found that a benign label left three of the four
	// sanitize call sites (the index desk list, the index pending list,
	// and the desk page) with no test that could fail. A test that renders
	// only safe text proves the page renders, never that it escapes.
	id := openDeskWithLabel(cur, owner1, approver1,
		"travel desk <script>alert(1)</script>")
	req := submitAs(cur, claimant1, id, MinRequestAmount, "train fare <b>")

	index := Render("")
	uassert.True(t, strings.Contains(index, "# Reimbursements"))
	uassert.True(t, strings.Contains(index, "H == P + L + S"))
	uassert.True(t, strings.Contains(index, "travel desk"))
	// Free text reaches markdown only through the ecosystem sanitizer, so
	// neither raw tag may survive into the page: the label via the desk
	// list, the memo via the pending list.
	uassert.False(t, strings.Contains(index, "<script>"))
	uassert.False(t, strings.Contains(index, "<b>"))
	uassert.True(t, strings.Contains(index, "conservation: OK"))
	uassert.True(t, strings.Contains(index, RealmPath+":desk/"+itoa(id)))
	uassert.True(t, strings.Contains(index, RealmPath+":request/"+itoa(req)))
	// The index must say the thing a reader is most likely to assume
	// wrongly.
	uassert.True(t, strings.Contains(index,
		"A pending request is **not** a reservation"))

	deskPage := Render("desk/" + itoa(id))
	uassert.True(t, strings.Contains(deskPage, "# Desk #"+itoa(id)))
	uassert.True(t, strings.Contains(deskPage, owner1.String()))
	uassert.True(t, strings.Contains(deskPage, approver1.String()))
	uassert.True(t, strings.Contains(deskPage, "approvable: "))
	uassert.False(t, strings.Contains(deskPage, "<script>"))

	reqPage := Render("request/" + itoa(req))
	uassert.True(t, strings.Contains(reqPage, "# Request #"+itoa(req)))
	uassert.True(t, strings.Contains(reqPage, claimant1.String()))
	uassert.True(t, strings.Contains(reqPage, "**Approvable now.**"))
	// Free text reaches markdown only through the sanitizer.
	uassert.False(t, strings.Contains(reqPage, "<b>"))

	// Unknown and malformed paths render a warning rather than panicking:
	// a render that aborts takes the whole page down.
	uassert.True(t, strings.Contains(Render("nope"), "unknown path"))
	uassert.True(t, strings.Contains(Render("desk/x"), "invalid desk id"))
	uassert.True(t, strings.Contains(Render("request/x"), "invalid request id"))
	uassert.True(t, strings.Contains(Render("desk/999999"), "unknown desk id"))
	uassert.True(t, strings.Contains(Render("request/999999"), "unknown request id"))

	// A blocked request says so on its own page.
	withdrawAllAs(cur, owner1)
	uassert.True(t, strings.Contains(Render("request/"+itoa(req)),
		"**Not approvable:**"))

	retractAs(cur, claimant1, req)
	closeDeskAs(cur, owner1, id)
	assertSolvent(t)
}

func TestEmptyRenderIsHonest(cur realm, t *testing.T) {
	begin()
	// Only meaningful while the realm carries no live desks or requests;
	// the suite's tidy discipline is what makes that reachable, and the
	// guard below says so rather than asserting a state the test did not
	// establish.
	uassert.Equal(t, 0, desks.Size())
	uassert.Equal(t, 0, requests.Size())
	index := Render("")
	uassert.True(t, strings.Contains(index,
		"None yet. Fund a pool, then OpenDesk an approver."))
	uassert.True(t, strings.Contains(index, "None pending."))
}

// TestLifetimeCountersAdvance exists because the sabotage sweep found that
// NOTHING asserted any of them. Three sabotages — the approval COUNT, the
// approved GROSS and the claimed NET never advancing — all survived a green
// 30-test suite. That is worse than it sounds: lifetimeApprovals was added
// during review specifically to fix a two-axes labelling defect (a per-desk
// sum shrinking when a desk closed, printed under a lifetime label), so the
// counter introduced as a correction shipped with no test of its own.
//
// Every assertion here is a DELTA. Realm globals persist across tests, so an
// absolute figure would couple this test to suite order; and the two money
// counters are asserted against the values the entrypoints RETURNED rather
// than against recomputed fee arithmetic, so the test cannot agree with a
// wrong fee for the same wrong reason the realm does.
func TestLifetimeCountersAdvance(cur realm, t *testing.T) {
	begin()
	funded0, submitted0 := lifetimeFunded, lifetimeSubmitted
	approvals0, approved0 := lifetimeApprovals, lifetimeApproved
	rejected0, retracted0 := lifetimeRejected, lifetimeRetracted
	expired0, claimed0 := lifetimeExpired, lifetimeClaimed
	returned0 := lifetimeReturned

	fundAs(cur, owner1, 10*MinFunding)
	uassert.Equal(t, funded0+10*MinFunding, lifetimeFunded)

	id := openDeskAs(cur, owner1, approver1, 500_000, MinPeriodBlocks, 0, farExpiry())
	r1 := submitAs(cur, claimant1, id, 100_000, "flight")
	r2 := submitAs(cur, claimant1, id, 10_000, "taxi")
	r3 := submitAs(cur, claimant1, id, 10_000, "parking")
	r4 := submitAs(cur, claimant2, id, 10_000, "coffee")
	uassert.Equal(t, submitted0+4, lifetimeSubmitted)

	approveAs(cur, approver1, r1)
	uassert.Equal(t, approvals0+1, lifetimeApprovals)
	// The GROSS, before the fee — a different axis from the net below, and
	// the distinction the two counters exist to keep straight.
	uassert.Equal(t, approved0+100_000, lifetimeApproved)

	rejectAs(cur, approver1, r2, "not reimbursable")
	uassert.Equal(t, rejected0+1, lifetimeRejected)

	retractAs(cur, claimant1, r3)
	uassert.Equal(t, retracted0+1, lifetimeRetracted)

	testing.SkipHeights(RequestTTL + 1)
	expireAs(cur, mallory, r4)
	uassert.Equal(t, expired0+1, lifetimeExpired)

	claimed := claimAs(cur, claimant1)
	uassert.Equal(t, claimed0+claimed, lifetimeClaimed)
	// Net strictly below gross: the fee came out in between, so the two
	// counters cannot be the same figure under a different name.
	uassert.True(t, claimed < 100_000)

	closeDeskAs(cur, owner1, id)
	returned := withdrawAllAs(cur, owner1)
	uassert.Equal(t, returned0+returned, lifetimeReturned)

	drainFees(cur)
	assertSolvent(t)
	assertCountersAgree(t)
}

// TestApprovalBlockerNamesExpiry covers the view's expiry branch. The view
// must report in the same order Approve checks, or a claimant reads one
// reason while the entrypoint refuses for another.
func TestApprovalBlockerNamesExpiry(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 500_000, MinPeriodBlocks, 0, farExpiry())
	req := submitAs(cur, claimant1, id, 10_000, "stationery")

	// Funded, in-window, not self-approval: nothing blocks it.
	uassert.Equal(t, "", ApprovalBlocker(req))

	testing.SkipHeights(RequestTTL + 1)
	// The pool still covers it and the authority still covers it, so expiry
	// is the ONLY reason left — which is what makes this assertion able to
	// fail if the expiry branch is removed.
	uassert.Equal(t, "the request has expired", ApprovalBlocker(req))

	expireAs(cur, mallory, req)
	closeDeskAs(cur, owner1, id)
	withdrawAllAs(cur, owner1)
	assertSolvent(t)
}

// TestApprovalBlockerReportsExpiryBeforeInsolvency pins the ORDER, which is a
// strictly stronger claim than the test above and needs its own fixture to
// say anything at all. TestApprovalBlockerNamesExpiry keeps the pool solvent
// on purpose, so swapping the view's expiry and solvency branches leaves its
// assertion passing — the sabotage sweep's ordering case would report
// UNCAUGHT against it and be right.
//
// Making the order observable needs a request that is BOTH expired AND
// unaffordable, so the two branches disagree about which reason to name.
// Approve checks expiry first, so the view must say "expired"; a view that
// reports insolvency here sends the claimant to ask the owner for a top-up
// that cannot help, because the request is already dead.
func TestApprovalBlockerReportsExpiryBeforeInsolvency(cur realm, t *testing.T) {
	begin()
	fundAs(cur, owner1, 10*MinFunding)
	id := openDeskAs(cur, owner1, approver1, 500_000, MinPeriodBlocks, 0, farExpiry())
	req := submitAs(cur, claimant1, id, 100_000, "conference")

	// Both failure conditions are now armed. Each is PROVEN rather than
	// assumed — a fixture that merely looks ambiguous pins the ordering no
	// better than the previous test does.
	withdrawAllAs(cur, owner1)
	testing.SkipHeights(RequestTTL + 1)
	// Arm 1, insolvency: asserted directly.
	uassert.Equal(t, int64(0), PoolOf(owner1))
	// Arm 2, expiry: proven at the END by expireAs succeeding, since
	// ExpireRequest aborts with "request has not expired yet" while the
	// request is live. That is a stronger proof than reading the height
	// back, and it needs no extra import.

	// Expiry wins, because Approve checks it first.
	uassert.Equal(t, "the request has expired", ApprovalBlocker(req))

	// And the entrypoint agrees — the view earns its keep only by predicting
	// the refusal a claimant would actually hit. Staged as the APPROVER, so
	// the "approver only" guard is not what produces the abort.
	testing.SetRealm(testing.NewUserRealm(approver1))
	uassert.AbortsWithMessage(t, cur,
		"request has expired; anyone may ExpireRequest it",
		func() { Approve(cross(cur), req) })

	expireAs(cur, mallory, req) // proves arm 2
	closeDeskAs(cur, owner1, id)
	assertSolvent(t)
}

// TestCheckedAddRefusesOverflow tests the helper directly. Every call site
// guard in the realm is unreachable inside a test — reaching one needs a pool
// or a counter within one step of int64 max — so the helper itself is the
// only place the overflow rule can be proven, and tools/
// test_reimbursements_sabotage.sh names those call sites as uncovered.
func TestCheckedAddRefusesOverflow(t *testing.T) {
	const maxInt64 = int64(9223372036854775807)
	const minInt64 = int64(-9223372036854775808)

	sum, ok := checkedAdd(2, 3)
	uassert.True(t, ok)
	uassert.Equal(t, int64(5), sum)

	// Positive overflow wraps negative; negative overflow wraps positive.
	// Both directions are asserted: the guard is two clauses and a test of
	// one clause passes with the other deleted.
	_, ok = checkedAdd(maxInt64, 1)
	uassert.False(t, ok)
	_, ok = checkedAdd(minInt64, -1)
	uassert.False(t, ok)

	// The boundary itself is not an overflow.
	sum, ok = checkedAdd(maxInt64-1, 1)
	uassert.True(t, ok)
	uassert.Equal(t, maxInt64, sum)
}

// TestPadIDOrdersNumerically pins the avl key encoding. The trees are
// iterated in key order for Render and for the stranded-request count, so a
// lexical ordering silently reorders every listing once ids reach two digits.
func TestPadIDOrdersNumerically(t *testing.T) {
	uassert.Equal(t, len(padID(1)), len(padID(999)))
	uassert.Equal(t, len(zeros), len(padID(1)))
	// The assertion that fails if the padding is dropped: unpadded, "2"
	// sorts AFTER "10".
	uassert.True(t, padID(2) < padID(10))
	uassert.True(t, padID(9) < padID(100))
	uassert.True(t, padID(99) < padID(100))
}

func TestAddressAndHeightAreTheClockNobodyChooses(cur realm, t *testing.T) {
	begin()
	uassert.Equal(t, self, Address())
	h := Height()
	testing.SkipHeights(5)
	uassert.Equal(t, h+5, Height())
}
