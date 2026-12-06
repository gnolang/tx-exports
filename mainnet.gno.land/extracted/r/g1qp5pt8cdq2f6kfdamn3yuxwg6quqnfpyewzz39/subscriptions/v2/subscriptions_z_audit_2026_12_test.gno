package subscriptions

// Regression tests for the three findings of the portfolio audit of
// 2026-12-04 (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md) that v2 fixes:
// W4A-1, W4A-2 and W2D-8. The W4A-1, W4A-2 and W2D-8 cases were first
// written by independent reviewers as tests that FAILED on v1's bytes;
// here each asserts the fixed behaviour. The remaining cases pin what
// the fixes must NOT change (pre-lapse renewal behaviour, a valid
// lowercase address still accepted) and the edges each guard has.
//
// This file uses only v1's API and v1's unexported state, so it also
// compiles against v1's bytes — which is how "each regression fails on
// v1" was measured.
//
// ISOLATION. Every test swaps in FRESH realm state on entry and restores
// the exact original objects on exit (auditIsolate / auditRestore), so
// nothing here depends on, or leaks into, the stateful suite in
// subscriptions_test.gno, which sorts first and runs first.

import (
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/feeledger"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

type auditState struct {
	admin, pendingAdmin, feeRecipient address
	feeBps, nextPlan, nextSub         int64
	plans, subs, activeByKey          *avl.Tree
	latestByKey, providerNum, subNum  *avl.Tree
	ledger                            *feeledger.Ledger
}

func auditIsolate() auditState {
	s := auditState{
		admin: admin, pendingAdmin: pendingAdmin, feeRecipient: feeRecipient,
		feeBps: feeBps, nextPlan: nextPlan, nextSub: nextSub,
		plans: plans, subs: subs, activeByKey: activeByKey,
		latestByKey: latestByKey, providerNum: providerNum, subNum: subNum,
		ledger: ledger,
	}
	var zero address
	admin, pendingAdmin, feeRecipient = testAdmin, zero, testAdmin
	feeBps, nextPlan, nextSub = 0, 0, 0
	plans, subs, activeByKey = avl.NewTree(), avl.NewTree(), avl.NewTree()
	latestByKey, providerNum, subNum = avl.NewTree(), avl.NewTree(), avl.NewTree()
	ledger = feeledger.MustNew(MaxFeeBps)
	return s
}

func auditRestore(s auditState) {
	admin, pendingAdmin, feeRecipient = s.admin, s.pendingAdmin, s.feeRecipient
	feeBps, nextPlan, nextSub = s.feeBps, s.nextPlan, s.nextSub
	plans, subs, activeByKey = s.plans, s.subs, s.activeByKey
	latestByKey, providerNum, subNum = s.latestByKey, s.providerNum, s.subNum
	ledger = s.ledger
}

func auditUpper(a address) address { return address(strings.ToUpper(string(a))) }

// --- W4A-1: a second Renew in the same block is refused in EVERY state ---
//
// v1's early bound is paidThrough - h <= periodBlocks. A renewal made at
// h >= paidThrough (lapsed / in grace) leaves paidThrough' - h <=
// periodBlocks, so in v1 an identical second Renew in the same block
// passed the bound and was charged again.

// Control, kept from the reviewer's file: before lapse the early bound
// refuses the same-block duplicate — in v1 and in v2 alike — so the
// failures v1 shows below are about the lapsed state, not the harness.
func TestAudit202612_W4A1_DuplicateRefusedBeforeLapse_Control(cur realm, t *testing.T) {
	saved := auditIsolate()
	defer auditRestore(saved)

	prov := testutils.TestAddress("a12w4aprovctl")
	who := testutils.TestAddress("a12w4asubctl")
	id := planAs(cur, prov, "w4a-control", 100, 50)
	sid := subscribeAs(cur, who, id, 100)
	renewAs(cur, who, sid, 100) // prepay one unstarted period: accepted

	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(ugnot(100))
	testing.IssueCoins(Address(), ugnot(100))
	uassert.AbortsContains(t, cur, "too early: at most one unstarted period may be prepaid", func() {
		Renew(cross(cur), sid)
	}, "before lapse the EARLY BOUND (unchanged from v1) refuses the duplicate")
}

func TestAudit202612_W4A1_DuplicateRefusedAtLapseBoundary(cur realm, t *testing.T) {
	saved := auditIsolate()
	defer auditRestore(saved)

	prov := testutils.TestAddress("a12w4aprovb")
	who := testutils.TestAddress("a12w4asubb")
	id := planAs(cur, prov, "w4a-boundary", 100, 50)
	sid := subscribeAs(cur, who, id, 100)
	pt := PaidThrough(sid)

	// Exactly at paidThrough: entitlement has just lapsed — the moment a
	// subscriber notices lost access and presses Renew.
	testing.SkipHeights(pt - runtime.ChainHeight())
	if Entitled(sid) {
		t.Fatal("fixture: entitlement should have lapsed at paidThrough")
	}
	renewAs(cur, who, sid, 100) // first renewal: legitimate
	balAfterFirst := BalanceOf(prov)

	// The accidental duplicate, same block, same subscriber, same price.
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(ugnot(100))
	testing.IssueCoins(Address(), ugnot(100))
	uassert.AbortsContains(t, cur, "already renewed in this block", func() {
		Renew(cross(cur), sid)
	}, "W4A-1: a second Renew in the same block must be refused")

	_, _, _, _, ptNow, periods, _ := SubInfo(sid)
	if ptNow != pt+50 || periods != 2 || BalanceOf(prov) != balAfterFirst {
		t.Errorf("W4A-1: duplicate same-block renewal ACCEPTED at h=%d: paidThrough %d -> %d "+
			"(want %d), periods=%d (want 2), provider credited %d extra ugnot",
			runtime.ChainHeight(), pt, ptNow, pt+50, periods, BalanceOf(prov)-balAfterFirst)
	}
}

func TestAudit202612_W4A1_DuplicateRefusedMidGrace(cur realm, t *testing.T) {
	saved := auditIsolate()
	defer auditRestore(saved)

	prov := testutils.TestAddress("a12w4aprovg")
	who := testutils.TestAddress("a12w4asubg")
	id := planAs(cur, prov, "w4a-grace", 100, 50)
	sid := subscribeAs(cur, who, id, 100)
	pt := PaidThrough(sid)

	testing.SkipHeights(pt + 10 - runtime.ChainHeight())
	renewAs(cur, who, sid, 100)
	balAfterFirst := BalanceOf(prov)

	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(ugnot(100))
	testing.IssueCoins(Address(), ugnot(100))
	uassert.AbortsContains(t, cur, "already renewed in this block", func() {
		Renew(cross(cur), sid)
	}, "W4A-1: a second Renew in the same block must be refused")

	_, _, _, _, ptNow, periods, _ := SubInfo(sid)
	if ptNow != pt+50 || periods != 2 || BalanceOf(prov) != balAfterFirst {
		t.Errorf("W4A-1: duplicate same-block renewal ACCEPTED mid-grace at h=%d: paidThrough %d -> %d "+
			"(want %d), periods=%d (want 2), provider credited %d extra ugnot",
			runtime.ChainHeight(), pt, ptNow, pt+50, periods, BalanceOf(prov)-balAfterFirst)
	}
}

// The guard's scope, stated as a test: it is ONE block. In the next block
// a further renewal is a prepayment the early bound caps, accepted by v2
// exactly as v1 accepts consecutive-block renewals before lapse. And
// RenewableFrom reports the refused block: after a lapsed renewal it
// answers the NEXT block, not the (already open) paidThrough - periodBlocks.
func TestAudit202612_W4A1_NextBlockRenewalAndRenewableFrom(cur realm, t *testing.T) {
	saved := auditIsolate()
	defer auditRestore(saved)

	prov := testutils.TestAddress("a12w4aprovn")
	who := testutils.TestAddress("a12w4asubn")
	id := planAs(cur, prov, "w4a-next", 100, 50)
	sid := subscribeAs(cur, who, id, 100)
	pt := PaidThrough(sid)

	testing.SkipHeights(pt + 10 - runtime.ChainHeight())
	h1 := runtime.ChainHeight()
	renewAs(cur, who, sid, 100)

	from, until := RenewableFrom(sid)
	uassert.Equal(t, h1+1, from, "after a lapsed renewal, RenewableFrom must name the next block")
	uassert.Equal(t, pt+50+49, until, "the late bound is unchanged")

	testing.SkipHeights(1)
	uassert.NotAborts(t, cur, func() { renewAs(cur, who, sid, 100) },
		"one block later a further renewal is a capped prepayment, not a duplicate")
	_, _, _, _, ptNow, periods, _ := SubInfo(sid)
	uassert.Equal(t, pt+100, ptNow, "each renewal still buys exactly one period, from paidThrough")
	uassert.Equal(t, int64(3), periods)

	// Now more than one unstarted period is prepaid: the early bound, as
	// in v1, refuses further renewals.
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(ugnot(100))
	testing.IssueCoins(Address(), ugnot(100))
	uassert.AbortsContains(t, cur, "too early: at most one unstarted period may be prepaid", func() {
		Renew(cross(cur), sid)
	})
}

// What W4A-1's fix must NOT change: before lapse, renewals in consecutive
// blocks (the last entitled block, then paidThrough) are accepted in v1,
// and stay accepted in v2; RenewableFrom after an on-time renewal is v1's
// paidThrough - periodBlocks.
func TestAudit202612_W4A1_PreLapseBehaviourUnchanged(cur realm, t *testing.T) {
	saved := auditIsolate()
	defer auditRestore(saved)

	prov := testutils.TestAddress("a12w4aprovp")
	who := testutils.TestAddress("a12w4asubp")
	id := planAs(cur, prov, "w4a-prelapse", 100, 50)
	sid := subscribeAs(cur, who, id, 100)
	pt := PaidThrough(sid)

	testing.SkipHeights(pt - 1 - runtime.ChainHeight())
	renewAs(cur, who, sid, 100) // on time, last entitled block
	from, _ := RenewableFrom(sid)
	uassert.Equal(t, pt, from, "after an on-time renewal RenewableFrom is v1's paidThrough - periodBlocks")

	testing.SkipHeights(1) // h == pt
	uassert.NotAborts(t, cur, func() { renewAs(cur, who, sid, 100) },
		"v1 accepts this second renewal one block later; v2 must too")
	_, _, _, _, ptNow, periods, _ := SubInfo(sid)
	uassert.Equal(t, pt+100, ptNow)
	uassert.Equal(t, int64(3), periods)
}

// --- W4A-2: this realm's own address as fee recipient / admin -----------
//
// v1 refused only the zero address. Pointing the fee recipient at
// Address() made WithdrawFees and SweepDenom require the realm to be its
// own caller, which no code path produces: the pot froze until the admin
// re-pointed it. A staged admin successor equal to the realm can never
// call AcceptAdmin either.
func TestAudit202612_W4A2_SelfRefusedAsFeeRecipientAndAdmin(cur realm, t *testing.T) {
	saved := auditIsolate()
	defer auditRestore(saved)

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the fee recipient", func() {
		SetFeeRecipient(cross(cur), Address())
	}, "W4A-2: the realm's own address must not be accepted as fee recipient")
	uassert.Equal(t, testAdmin, FeeRecipient(), "the fee recipient must be unchanged")

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the admin", func() {
		TransferAdmin(cross(cur), Address())
	}, "the realm's own address can never AcceptAdmin")
	var zero address
	uassert.Equal(t, zero, PendingAdmin(), "nothing must be staged")
}

// --- W2D-8: the all-uppercase spelling, and any invalid string ---------
//
// The reviewer's test, with its control kept: the uppercase spelling of a
// real address passes IsValid and differs from the lowercase address the
// owner signs with. v1 accepted it in both setters; the named successor
// could never accept and the named fee recipient could never withdraw.
func TestAudit202612_W2D8_AdminRolesRefuseUppercase(cur realm, t *testing.T) {
	saved := auditIsolate()
	defer auditRestore(saved)

	up := auditUpper(bob)
	if !up.IsValid() || up == bob {
		t.Fatalf("control failed: the uppercase spelling must pass IsValid and differ from the original")
	}

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "successor must be a valid address, written in lowercase", func() {
		TransferAdmin(cross(cur), up)
	}, "W2D-8: TransferAdmin must refuse a non-canonical successor spelling")

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "fee recipient must be a valid address, written in lowercase", func() {
		SetFeeRecipient(cross(cur), up)
	}, "W2D-8: SetFeeRecipient must refuse a non-canonical recipient spelling")

	var zero address
	uassert.Equal(t, zero, PendingAdmin())
	uassert.Equal(t, testAdmin, FeeRecipient())
}

// A lowercase string that is not an address at all: refused by IsValid,
// which the lowercase comparison alone would let through.
func TestAudit202612_W2D8_AdminRolesRefuseInvalid(cur realm, t *testing.T) {
	saved := auditIsolate()
	defer auditRestore(saved)

	junk := address("notanaddress")
	if junk.IsValid() || string(junk) != strings.ToLower(string(junk)) {
		t.Fatalf("control failed: the fixture must be lowercase and invalid")
	}

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "successor must be a valid address, written in lowercase", func() {
		TransferAdmin(cross(cur), junk)
	})

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "fee recipient must be a valid address, written in lowercase", func() {
		SetFeeRecipient(cross(cur), junk)
	})
}

// What the address guards must NOT change: a valid lowercase address is
// accepted by both setters, and the named parties can then act.
func TestAudit202612_W2D8_ValidLowercaseStillAccepted(cur realm, t *testing.T) {
	saved := auditIsolate()
	defer auditRestore(saved)

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeRecipient(cross(cur), bob)
	uassert.Equal(t, bob, FeeRecipient())

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), bob)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	AcceptAdmin(cross(cur))
	uassert.Equal(t, bob, Admin(), "the named successor accepts")
}
