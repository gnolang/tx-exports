package deposits

// Regression tests for the four findings of the portfolio audit of
// 2026-12-04 (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md) that v2 fixes.
// Each was first written by an independent reviewer as a test that FAILED
// on v1's bytes (W2D-2 and W2D-8 in wave 2, W3C-4 and W3C-5 in wave 3);
// here each asserts the fixed behaviour. The self-address cases are new.
//
// This file sorts after deposits_test.gno, so the stateful suite runs first
// and its absolute assertions are undisturbed. Every test here uses its own
// parties and drains every ledger credit it creates.

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	auHolder = testutils.TestAddress("au12dphold")
	auDep    = testutils.TestAddress("au12dpdep")
	auJudge  = testutils.TestAddress("au12dpjudge")
	auAnyone = testutils.TestAddress("au12dpanyone")
	auNext   = testutils.TestAddress("au12dpnext")
)

func auUpper(a address) address { return address(strings.ToUpper(string(a))) }

// auOpen opens the standard agreement as `holder`, armed in this frame.
func auOpen(cur realm, holder, depositor, arbiter address) int64 {
	testing.SetRealm(testing.NewUserRealm(holder))
	testing.SetOriginCaller(holder)
	testing.SetOriginSend(nil)
	return OpenAgreement(cross(cur), depositor, dep, ceiling, MinTerm, 100, 100, arbiter, "")
}

// auDrain pulls every credit the parties hold so the shared ledger is left as
// it was found.
func auDrain(cur realm) {
	for _, a := range []address{auHolder, auDep} {
		if ClaimableOf(a) > 0 {
			if l := Locked() + Contested() + Liabilities(); l > Held() {
				testing.IssueCoins(Address(), ugnot(l-Held()))
			}
			claimAllAs(cur, a)
		}
	}
}

// --- W2D-2: OpenAgreement's depositor and arbiter ---

// W2D-2a. v1 let the uppercase spelling of either party through as the
// arbiter, so "the arbiter may not be either party" did not hold. v2 refuses
// the respelling outright, and the separation rule still fires on the
// canonical values.
func TestAudit202612_W2D2a_ArbiterSeparationHoldsAgainstRespelling(cur realm, t *testing.T) {
	upHolder, upDep := auUpper(auHolder), auUpper(auDep)
	if !upHolder.IsValid() || upHolder == auHolder || !upDep.IsValid() || upDep == auDep {
		t.Fatalf("control: each uppercase spelling must pass IsValid and differ from the lowercase one")
	}
	before := NumAgreements()
	uassert.AbortsWithMessage(t, cur, "arbiter must be a valid address, written in lowercase", func() {
		auOpen(cur, auHolder, auDep, upHolder)
	}, "the HOLDER's own account, respelled, must not become the arbiter")
	uassert.AbortsWithMessage(t, cur, "arbiter must be a valid address, written in lowercase", func() {
		auOpen(cur, auHolder, auDep, upDep)
	}, "the DEPOSITOR's own account, respelled, must not become the arbiter")
	// The rule itself, on canonical values: both parties, lowercase.
	uassert.AbortsWithMessage(t, cur, "the arbiter may not be either party", func() {
		auOpen(cur, auHolder, auDep, auHolder)
	})
	uassert.AbortsWithMessage(t, cur, "the arbiter may not be either party", func() {
		auOpen(cur, auHolder, auDep, auDep)
	})
	uassert.Equal(t, before, NumAgreements(), "no refused open may allocate an id")
}

// W2D-2b. In v1 an arbiter named by the uppercase spelling of a real,
// neutral address could never rule (ResolveDispute compares the lowercase
// caller), so every dispute lapsed to a full refund. v2 refuses that
// spelling at open; the same arbiter in lowercase rules normally.
func TestAudit202612_W2D2b_ArbiterMustBeTheSpellingThatCanRule(cur realm, t *testing.T) {
	b := begin()
	up := auUpper(auJudge)
	if !up.IsValid() || up == auJudge {
		t.Fatalf("control: the uppercase spelling must pass IsValid and differ")
	}
	uassert.AbortsWithMessage(t, cur, "arbiter must be a valid address, written in lowercase", func() {
		auOpen(cur, auHolder, auDep, up)
	})
	uassert.AbortsWithMessage(t, cur, "arbiter must be a valid address, written in lowercase", func() {
		auOpen(cur, auHolder, auDep, address("g1-not-an-address"))
	})

	// Positive control: the canonical spelling is named, and it can rule.
	id := auOpen(cur, auHolder, auDep, auJudge)
	fundAs(cur, auDep, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, auHolder, id, 300_000, "broken window")
	disputeAs(cur, auDep, id, "it was already broken")
	uassert.NotAborts(t, cur, func() { resolveAs(cur, auJudge, id, 300_000) },
		"the named arbiter must be able to rule on the dispute")
	uassert.Equal(t, int64(300_000), Award(id))
	b.conserved(t, 0)
	auDrain(cur)
}

// W2D-2, the depositor. An uppercase depositor could never Fund (v1 accepted
// it; the offer was dead on arrival and its uppercase spelling was also how
// "holder and depositor must differ" could be walked through).
func TestAudit202612_W2D2c_DepositorMustBeCanonical(cur realm, t *testing.T) {
	up := auUpper(auDep)
	uassert.AbortsWithMessage(t, cur, "depositor must be a valid address, written in lowercase", func() {
		auOpen(cur, auHolder, up, auJudge)
	})
	uassert.AbortsWithMessage(t, cur, "depositor must be a valid address, written in lowercase", func() {
		auOpen(cur, auHolder, auUpper(auHolder), auJudge)
	}, "the holder's own account, respelled, must not become the depositor")
	uassert.AbortsWithMessage(t, cur, "depositor must be a valid address, written in lowercase", func() {
		auOpen(cur, auHolder, address("g1-not-an-address"), auJudge)
	})
	var zero address
	uassert.AbortsWithMessage(t, cur, "depositor must be a valid address, written in lowercase", func() {
		auOpen(cur, auHolder, zero, auJudge)
	})
}

// New: this realm's own address is neither a depositor nor an arbiter. An
// arbiter named as the realm could never rule (every dispute would lapse); a
// depositor named as the realm could never Fund.
func TestAudit202612_W2D2d_ThisRealmIsNeitherDepositorNorArbiter(cur realm, t *testing.T) {
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the arbiter", func() {
		auOpen(cur, auHolder, auDep, Address())
	})
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the depositor", func() {
		auOpen(cur, auHolder, Address(), auJudge)
	})
	// The zero address remains the documented "no arbiter".
	var none address
	id := auOpen(cur, auHolder, auDep, none)
	uassert.Equal(t, none, Arbiter(id))
	testing.SetRealm(testing.NewUserRealm(auHolder))
	testing.SetOriginCaller(auHolder)
	testing.SetOriginSend(nil)
	CancelUnfunded(cross(cur), id)
}

// --- W2D-8: admin setters taking an address ---

// v1 accepted the uppercase spelling as fee recipient and admin successor;
// the named recipient could never withdraw and the named successor could
// never accept. v2 refuses invalid, non-lowercase and this realm's address,
// and still accepts a canonical one.
func TestAudit202612_W2D8_AdminSettersRefuseNonCanonicalAndSelf(cur realm, t *testing.T) {
	begin() // the realm holds what it owes, so a WithdrawFees below can pay
	savedAdmin, savedPending, savedFR := admin, pendingAdmin, feeRecipient
	defer func() { admin, pendingAdmin, feeRecipient = savedAdmin, savedPending, savedFR }()
	up := auUpper(auNext)
	if !up.IsValid() || up == auNext {
		t.Fatalf("control: the uppercase spelling must pass IsValid and differ")
	}

	for _, bad := range []address{up, address("g1-not-an-address"), address("")} {
		testing.SetRealm(testing.NewUserRealm(admin))
		testing.SetOriginCaller(admin)
		testing.SetOriginSend(nil)
		uassert.AbortsWithMessage(t, cur, "successor must be a valid address, written in lowercase", func() {
			TransferAdmin(cross(cur), bad)
		})
		testing.SetRealm(testing.NewUserRealm(admin))
		testing.SetOriginCaller(admin)
		testing.SetOriginSend(nil)
		uassert.AbortsWithMessage(t, cur, "recipient must be a valid address, written in lowercase", func() {
			SetFeeRecipient(cross(cur), bad)
		})
	}
	testing.SetRealm(testing.NewUserRealm(admin))
	testing.SetOriginCaller(admin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the admin", func() {
		TransferAdmin(cross(cur), Address())
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	testing.SetOriginCaller(admin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "this realm cannot be the fee recipient", func() {
		SetFeeRecipient(cross(cur), Address())
	})
	uassert.Equal(t, savedPending, PendingAdmin(), "a refused successor must not be staged")
	uassert.Equal(t, savedFR, FeeRecipient(), "a refused recipient must not be set")

	// Positive control: the canonical spelling is staged and can accept;
	// the canonical recipient is set and is the one WithdrawFees admits.
	testing.SetRealm(testing.NewUserRealm(admin))
	testing.SetOriginCaller(admin)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), auNext)
	testing.SetRealm(testing.NewUserRealm(auNext))
	testing.SetOriginCaller(auNext)
	testing.SetOriginSend(nil)
	uassert.NotAborts(t, cur, func() { AcceptAdmin(cross(cur)) }, "the nominated successor must be able to accept")
	uassert.Equal(t, auNext, Admin())

	testing.SetRealm(testing.NewUserRealm(auNext))
	testing.SetOriginCaller(auNext)
	testing.SetOriginSend(nil)
	SetFeeRecipient(cross(cur), auNext)
	uassert.Equal(t, auNext, FeeRecipient())
	testing.SetRealm(testing.NewUserRealm(auNext))
	testing.SetOriginCaller(auNext)
	testing.SetOriginSend(nil)
	r := revive(func() { WithdrawFees(cross(cur)) })
	// Past the recipient gate, the only refusal left is an empty pot.
	if msg, ok := r.(string); r != nil && (!ok || msg != "no fees accrued") {
		t.Errorf("the named fee recipient must pass the recipient gate; got: %v", r)
	}
}

// --- W3C-4: the deadlines are the first CLOSED height ---

// The dispute window is unchanged and half-open: Dispute is accepted one
// height before DisputeDeadlineOf and refused at it, where SettleUndisputed
// opens. The page says "before height X", which is what is true.
func TestAudit202612_W3C4a_DisputeDeadlineIsTheFirstClosedHeight(cur realm, t *testing.T) {
	b := begin()

	// One block before the deadline: still disputable, and the page says so
	// in terms that are true.
	id := auOpen(cur, auHolder, auDep, auJudge)
	fundAs(cur, auDep, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, auHolder, id, ceiling, "damage")
	dd := DisputeDeadlineOf(id)
	uassert.Equal(t, Height()+100, dd, "the view's value is v1's: claim height + dispute window")
	page := Render("agreement/" + itoa(id))
	uassert.True(t, strings.Contains(page, "may accept or dispute before height "+itoa(dd)),
		"the claimed page must say BEFORE the deadline:\n"+page)
	uassert.False(t, strings.Contains(page, "until height"), "no inclusive-sounding deadline:\n"+page)
	testing.SkipHeights(dd - 1 - Height())
	uassert.True(t, IsDisputable(id))
	disputeAs(cur, auDep, id, "not my damage")
	uassert.Equal(t, DepositDisputed, Status(id))
	resolveAs(cur, auJudge, id, 0)

	// AT the deadline: refused, and the other side's valve is open.
	id2 := auOpen(cur, auHolder, auDep, auJudge)
	fundAs(cur, auDep, id2, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, auHolder, id2, ceiling, "damage")
	dd2 := DisputeDeadlineOf(id2)
	testing.SkipHeights(dd2 - Height())
	uassert.False(t, IsDisputable(id2))
	uassert.Equal(t, "SettleUndisputed", PendingValve(id2))
	testing.SetRealm(testing.NewUserRealm(auDep))
	testing.SetOriginCaller(auDep)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "the dispute window closed at height "+itoa(dd2), func() {
		Dispute(cross(cur), id2, "too late")
	})
	testing.SetRealm(testing.NewUserRealm(auAnyone))
	testing.SetOriginCaller(auAnyone)
	testing.SetOriginSend(nil)
	SettleUndisputed(cross(cur), id2)
	uassert.Equal(t, ceiling, Award(id2))
	b.conserved(t, 0)
	auDrain(cur)
}

// The arbiter window is unchanged and half-open: LapseDispute is refused one
// height before ArbiterDeadlineOf and open at it. The page says a ruling is
// sure to pre-empt the lapse only BEFORE that height.
func TestAudit202612_W3C4b_ArbiterDeadlineIsTheFirstLapsableHeight(cur realm, t *testing.T) {
	b := begin()
	id := auOpen(cur, auHolder, auDep, auJudge)
	fundAs(cur, auDep, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, auHolder, id, ceiling, "damage")
	disputeAs(cur, auDep, id, "not my damage")
	ad := ArbiterDeadlineOf(id)
	uassert.Equal(t, Height()+100, ad, "the view's value is v1's: dispute height + dispute window")
	page := Render("agreement/" + itoa(id))
	uassert.True(t, strings.Contains(page, "only before height "+itoa(ad)),
		"the disputed page must say BEFORE the deadline:\n"+page)
	uassert.False(t, strings.Contains(page, "by height"), "no inclusive-sounding deadline:\n"+page)

	testing.SkipHeights(ad - 1 - Height())
	testing.SetRealm(testing.NewUserRealm(auAnyone))
	testing.SetOriginCaller(auAnyone)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "the arbiter has until height", func() { LapseDispute(cross(cur), id) },
		"one height before ArbiterDeadlineOf the lapse is still refused")

	testing.SkipHeights(1)
	uassert.Equal(t, ad, Height())
	uassert.Equal(t, "LapseDispute", PendingValve(id))
	testing.SetRealm(testing.NewUserRealm(auAnyone))
	testing.SetOriginCaller(auAnyone)
	testing.SetOriginSend(nil)
	uassert.NotAborts(t, cur, func() { LapseDispute(cross(cur), id) },
		"AT ArbiterDeadlineOf the lapse is open, as the corrected doc says")
	uassert.Equal(t, int64(0), Award(id))
	b.conserved(t, 0)
	auDrain(cur)
}

// The other two deadline lines on the page use the same wording.
func TestAudit202612_W3C4c_FundAndClaimLinesSayBefore(cur realm, t *testing.T) {
	id := auOpen(cur, auHolder, auDep, auJudge)
	page := Render("agreement/" + itoa(id))
	uassert.True(t, strings.Contains(page, "Fund is accepted before height "+itoa(FundDeadline(id))),
		"the open page:\n"+page)
	uassert.False(t, strings.Contains(page, "until height"), page)

	fundAs(cur, auDep, id, dep)
	testing.SkipHeights(MinTerm)
	page = Render("agreement/" + itoa(id))
	uassert.True(t, strings.Contains(page, "before height "+itoa(ClaimDeadline(id))),
		"the open-claim-window page:\n"+page)
	uassert.False(t, strings.Contains(page, "until height"), page)

	testing.SetRealm(testing.NewUserRealm(auHolder))
	testing.SetOriginCaller(auHolder)
	testing.SetOriginSend(nil)
	Release(cross(cur), id)
	auDrain(cur)
}

// --- W3C-5: no arbiter, no dispute offered ---

func TestAudit202612_W3C5_NoArbiterPageDoesNotOfferDispute(cur realm, t *testing.T) {
	b := begin()
	var none address
	id := auOpen(cur, auHolder, auDep, none)
	fundAs(cur, auDep, id, dep)
	testing.SkipHeights(MinTerm)
	fileClaimAs(cur, auHolder, id, ceiling, "damage")

	uassert.False(t, IsDisputable(id))
	page := Render("agreement/" + itoa(id))
	uassert.False(t, strings.Contains(page, "accept or dispute"),
		"the page must not offer a dispute that Dispute() refuses:\n"+page)
	uassert.True(t, strings.Contains(page, "this claim cannot be disputed"),
		"the page must say why:\n"+page)
	uassert.True(t, strings.Contains(page, "from height "+itoa(DisputeDeadlineOf(id))+" anyone may call SettleUndisputed"),
		"the page must say when the claim stands:\n"+page)

	acceptAs(cur, auDep, id)
	uassert.Equal(t, ceiling, Award(id))
	b.conserved(t, 0)
	auDrain(cur)
}
