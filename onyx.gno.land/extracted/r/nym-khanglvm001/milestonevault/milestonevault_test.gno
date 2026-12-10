package milestonevault

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
	"gno.land/p/nym-khanglvm001/escrow/v0"
)

var (
	realmAddr = chain.PackageAddress("gno.land/r/nym-khanglvm001/milestonevault")
	alice     = testutils.TestAddress("alice")   // funder
	bob       = testutils.TestAddress("bob")     // builder
	carol     = testutils.TestAddress("carol")   // reviewer
	dave      = testutils.TestAddress("dave")    // reviewer
	erin      = testutils.TestAddress("erin")    // reviewer
	mallory   = testutils.TestAddress("mallory") // outsider
	panel     = carol.String() + "," + dave.String() + "," + erin.String()
	plan      = "Design=1000000|Build=3000000|Launch=1000000"
)

const (
	planTotal    = int64(5_000_000)
	blocksPerDay = 17280 // testing.SkipHeights advances 5s per block
)

func reset() {
	vaults = avl.Tree{}
	lastID, deposited, released, refunded = 0, 0, 0, 0
	testing.SetOriginSend(nil)
}

func bal(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

func ugnot(n int64) chain.Coins { return chain.Coins{chain.NewCoin("ugnot", n)} }

// fund simulates gnokey -send: the chain credits the realm and exposes the
// envelope through OriginSend. Callers set the funder with testing.SetRealm
// first, because SetRealm applies to the frame that calls it.
func fund(_ int, rlm realm, _ address, builder string, quorum int, milestones string, total int64, hours int) int {
	testing.SetOriginSend(ugnot(total))
	testing.IssueCoins(realmAddr, ugnot(total))
	id := CreateVault(cross(rlm), "Docs grant", builder, panel, quorum, milestones, hours)
	testing.SetOriginSend(nil)
	return id
}

// solvent asserts the realm balance covers the escrow and the books balance.
func solvent(t *testing.T) {
	t.Helper()
	uassert.True(t, bal(realmAddr) >= Escrowed(), "realm balance covers escrow")
	uassert.Equal(t, deposited, released+refunded+Escrowed())
	vaults.Iterate("", "", func(_ string, raw any) bool {
		urequire.NoError(t, raw.(*escrow.Vault).CheckInvariants())
		return false
	})
}

func TestCreateVaultCustody(cur realm, t *testing.T) {
	reset()
	before := bal(realmAddr)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := fund(0, cur, alice, "", 2, plan, planTotal, 168)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, before+planTotal, bal(realmAddr))
	uassert.Equal(t, planTotal, Escrowed())
	v := mustGet(id)
	uassert.Equal(t, alice, v.Funder)
	uassert.Equal(t, 3, len(v.Milestones))
	uassert.Equal(t, 2, v.Quorum)
	uassert.Equal(t, "open", v.Status.String())
	solvent(t)

	testing.SetRealm(testing.NewUserRealm(alice))
	id2 := fund(0, cur, alice, bob.String(), 1, "Only=7", 7, 1)
	uassert.Equal(t, 2, id2)
	uassert.Equal(t, bob, mustGet(id2).Builder)
	locked, rel, ref, n := Stats()
	uassert.Equal(t, planTotal+7, locked)
	uassert.Equal(t, int64(0), rel+ref)
	uassert.Equal(t, 2, n)
	solvent(t)
}

func TestCreateVaultRejectsBadDeposits(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	cases := []struct {
		name string
		send chain.Coins
	}{
		{"nothing sent", nil},
		{"one ugnot short", ugnot(planTotal - 1)},
		{"one ugnot over", ugnot(planTotal + 1)},
		{"wrong denom", chain.Coins{chain.NewCoin("uatom", planTotal)}},
		{"extra denom", chain.Coins{chain.NewCoin("uatom", 1), chain.NewCoin("ugnot", planTotal)}},
	}
	for _, c := range cases {
		testing.SetOriginSend(c.send)
		uassert.AbortsWithMessage(t, cur, "milestonevault: send exactly 5000000ugnot, the sum of the milestones", func() {
			CreateVault(cross(cur), "Grant", "", panel, 2, plan, 24)
		}, c.name)
	}

	testing.SetOriginSend(ugnot(1))
	bad := []struct {
		msg, title, builder, reviewers, ms string
		quorum, hours                      int
	}{
		{escrow.ErrInvalidAmount.Error(), "G", "", panel, "A=0", 1, 24},
		{escrow.ErrInvalidAmount.Error(), "G", "", panel, "A=-1", 1, 24},
		{escrow.ErrOverflow.Error(), "G", "", panel, "A=9223372036854775807|B=1", 1, 24},
		{escrow.ErrInvalidMilestone.Error(), "G", "", panel, "no amount", 1, 24},
		{escrow.ErrInvalidReviewers.Error(), "G", "", "", "A=1", 1, 24},
		{escrow.ErrInvalidReviewers.Error(), "G", "", carol.String() + "," + carol.String(), "A=1", 1, 24},
		{escrow.ErrInvalidQuorum.Error(), "G", "", panel, "A=1", 4, 24},
		{escrow.ErrInvalidQuorum.Error(), "G", "", panel, "A=1", 0, 24},
		{escrow.ErrInvalidDuration.Error(), "G", "", panel, "A=1", 1, 0},
		{escrow.ErrInvalidDuration.Error(), "G", "", panel, "A=1", 1, 9000},
		{escrow.ErrInvalidBuilder.Error(), "G", carol.String(), panel, "A=1", 1, 24},
		{escrow.ErrInvalidBuilder.Error(), "G", alice.String(), panel, "A=1", 1, 24},
		{escrow.ErrInvalidTitle.Error(), "", "", panel, "A=1", 1, 24},
	}
	for _, c := range bad {
		uassert.AbortsWithMessage(t, cur, c.msg, func() {
			CreateVault(cross(cur), c.title, c.builder, c.reviewers, c.quorum, c.ms, c.hours)
		}, c.msg)
	}
	uassert.Equal(t, 0, VaultCount())
	uassert.Equal(t, int64(0), Escrowed())
}

func TestCreateVaultRequiresDirectCall(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	testing.SetOriginSend(ugnot(planTotal))
	uassert.AbortsWithMessage(t, cur, ErrDirectCall, func() {
		CreateVault(cross(cur), "Grant", "", panel, 2, plan, 24)
	})
}

func TestFullLifecycleExactPayouts(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := fund(0, cur, alice, "", 2, plan, planTotal, 168)
	bob0, alice0 := bal(bob), bal(alice)

	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimVault(cross(cur), id)
	uassert.Equal(t, "active", mustGet(id).Status.String())

	amounts := []int64{1_000_000, 3_000_000, 1_000_000}
	var paid int64
	for i, amt := range amounts {
		n := i + 1
		testing.SetRealm(testing.NewUserRealm(bob))
		SubmitMilestone(cross(cur), id, n, "https://github.com/org/repo/pull/1")

		testing.SetRealm(testing.NewUserRealm(carol))
		ApproveMilestone(cross(cur), id, n)
		uassert.Equal(t, bob0+paid, bal(bob), "below quorum: no payout")
		uassert.AbortsWithMessage(t, cur, escrow.ErrAlreadyApproved.Error(), func() { ApproveMilestone(cross(cur), id, n) })

		testing.SetRealm(testing.NewUserRealm(erin))
		ApproveMilestone(cross(cur), id, n)
		paid += amt
		uassert.Equal(t, bob0+paid, bal(bob), "quorum reached: exact payout")
		solvent(t)

		testing.SetRealm(testing.NewUserRealm(dave))
		if n < len(amounts) {
			uassert.AbortsWithMessage(t, cur, escrow.ErrNotSubmitted.Error(), func() { ApproveMilestone(cross(cur), id, n) }, "no double release")
		} else {
			uassert.AbortsWithMessage(t, cur, escrow.ErrNotActive.Error(), func() { ApproveMilestone(cross(cur), id, n) })
		}
	}
	v := mustGet(id)
	uassert.Equal(t, "completed", v.Status.String())
	uassert.Equal(t, planTotal, bal(bob)-bob0)
	uassert.Equal(t, alice0, bal(alice))
	uassert.Equal(t, int64(0), Escrowed())
	uassert.Equal(t, planTotal, released)
	solvent(t)

	testing.SkipHeights(30 * blocksPerDay)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, escrow.ErrClosed.Error(), func() { ClawbackExpired(cross(cur), id) })
}

func TestRevisionFlow(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := fund(0, cur, alice, bob.String(), 2, plan, planTotal, 168)
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimVault(cross(cur), id)
	SubmitMilestone(cross(cur), id, 1, "https://example.com/v1")
	testing.SetRealm(testing.NewUserRealm(carol))
	ApproveMilestone(cross(cur), id, 1)
	testing.SetRealm(testing.NewUserRealm(dave))
	RequestRevision(cross(cur), id, 1, "Missing the API section")
	m := mustGet(id).Milestones[0]
	uassert.Equal(t, "revision requested", m.Status.String())
	uassert.Equal(t, 0, len(m.Approvals))

	testing.SetRealm(testing.NewUserRealm(erin))
	uassert.AbortsWithMessage(t, cur, escrow.ErrNotSubmitted.Error(), func() { ApproveMilestone(cross(cur), id, 1) })
	testing.SetRealm(testing.NewUserRealm(bob))
	SubmitMilestone(cross(cur), id, 1, "https://example.com/v2")
	uassert.Equal(t, 2, m.Round)
	before := bal(bob)
	testing.SetRealm(testing.NewUserRealm(carol))
	ApproveMilestone(cross(cur), id, 1)
	uassert.Equal(t, before, bal(bob), "pre-revision approval did not carry over")
	testing.SetRealm(testing.NewUserRealm(erin))
	ApproveMilestone(cross(cur), id, 1)
	uassert.Equal(t, before+1_000_000, bal(bob))
	solvent(t)
}

func TestUnauthorizedCallers(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := fund(0, cur, alice, "", 1, plan, planTotal, 24)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, escrow.ErrInvalidBuilder.Error(), func() { ClaimVault(cross(cur), id) }, "funder cannot claim")
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, escrow.ErrInvalidBuilder.Error(), func() { ClaimVault(cross(cur), id) }, "reviewer cannot claim")
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, escrow.ErrNotFunder.Error(), func() { CancelUnclaimed(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimVault(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, escrow.ErrNotBuilder.Error(), func() { SubmitMilestone(cross(cur), id, 1, "x") })
	testing.SetRealm(testing.NewUserRealm(bob))
	SubmitMilestone(cross(cur), id, 1, "x")
	for _, who := range []address{bob, alice, mallory} {
		testing.SetRealm(testing.NewUserRealm(who))
		uassert.AbortsWithMessage(t, cur, escrow.ErrNotReviewer.Error(), func() { ApproveMilestone(cross(cur), id, 1) })
		uassert.AbortsWithMessage(t, cur, escrow.ErrNotReviewer.Error(), func() { RequestRevision(cross(cur), id, 1, "no") })
	}
	testing.SkipHeights(10 * blocksPerDay)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, escrow.ErrNotFunder.Error(), func() { ClawbackExpired(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, ErrNotFound, func() { ApproveMilestone(cross(cur), 99, 1) })
	uassert.AbortsWithMessage(t, cur, ErrNotFound, func() { ApproveMilestone(cross(cur), 0, 1) })
	uassert.AbortsWithMessage(t, cur, escrow.ErrBadIndex.Error(), func() { ApproveMilestone(cross(cur), id, 9) })
	uassert.Equal(t, planTotal, Escrowed(), "nothing moved")
	solvent(t)
}

func TestActionsRejectCoins(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := fund(0, cur, alice, "", 1, plan, planTotal, 24)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(ugnot(5))
	uassert.AbortsWithMessage(t, cur, ErrNoCoins, func() { ClaimVault(cross(cur), id) })
	testing.SetOriginSend(nil)
	ClaimVault(cross(cur), id)
}

func TestCancelUnclaimedRefund(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := fund(0, cur, alice, "", 2, plan, planTotal, 24)
	alice0 := bal(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	CancelUnclaimed(cross(cur), id)
	uassert.Equal(t, alice0+planTotal, bal(alice))
	uassert.Equal(t, "cancelled", mustGet(id).Status.String())
	uassert.AbortsWithMessage(t, cur, escrow.ErrNotOpen.Error(), func() { CancelUnclaimed(cross(cur), id) }, "no double refund")
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, escrow.ErrNotOpen.Error(), func() { ClaimVault(cross(cur), id) })
	uassert.Equal(t, int64(0), Escrowed())
	solvent(t)
}

func TestClawbackAfterDeadline(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := fund(0, cur, alice, "", 1, plan, planTotal, 24)
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimVault(cross(cur), id)
	SubmitMilestone(cross(cur), id, 1, "x")
	testing.SetRealm(testing.NewUserRealm(carol))
	ApproveMilestone(cross(cur), id, 1)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, escrow.ErrNotExpired.Error(), func() { ClawbackExpired(cross(cur), id) })
	testing.SkipHeights(blocksPerDay + 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, escrow.ErrExpired.Error(), func() { SubmitMilestone(cross(cur), id, 2, "late") })

	alice0, bob0 := bal(alice), bal(bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	ClawbackExpired(cross(cur), id)
	uassert.Equal(t, alice0+4_000_000, bal(alice))
	uassert.Equal(t, bob0, bal(bob))
	uassert.Equal(t, "clawed back", mustGet(id).Status.String())
	uassert.AbortsWithMessage(t, cur, escrow.ErrClosed.Error(), func() { ClawbackExpired(cross(cur), id) })
	uassert.Equal(t, int64(1_000_000), released)
	uassert.Equal(t, int64(4_000_000), refunded)
	solvent(t)
}

func TestReviewGraceProtectsOnTimeWork(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := fund(0, cur, alice, "", 2, plan, planTotal, 24)
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimVault(cross(cur), id)
	testing.SkipHeights(blocksPerDay - 10) // just before the deadline
	SubmitMilestone(cross(cur), id, 1, "https://example.com/on-time")
	testing.SkipHeights(blocksPerDay) // a day past the deadline

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, escrow.ErrInGrace.Error(), func() { ClawbackExpired(cross(cur), id) })
	out := Render("v/1")
	uassert.True(t, strings.Contains(out, "Review grace window"), out)

	bob0 := bal(bob)
	testing.SetRealm(testing.NewUserRealm(carol))
	ApproveMilestone(cross(cur), id, 1)
	testing.SetRealm(testing.NewUserRealm(dave))
	ApproveMilestone(cross(cur), id, 1)
	uassert.Equal(t, bob0+1_000_000, bal(bob), "late review still pays on-time work")

	alice0 := bal(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	ClawbackExpired(cross(cur), id)
	uassert.Equal(t, alice0+4_000_000, bal(alice))
	solvent(t)
}

func TestManyVaultsStayIsolated(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	a := fund(0, cur, alice, "", 1, "One=10|Two=20", 30, 24)
	testing.SetRealm(testing.NewUserRealm(mallory))
	b := fund(0, cur, mallory, "", 1, "Solo=500", 500, 24)
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimVault(cross(cur), a)
	SubmitMilestone(cross(cur), a, 1, "x")
	testing.SetRealm(testing.NewUserRealm(carol))
	ApproveMilestone(cross(cur), a, 1)
	uassert.Equal(t, int64(20), mustGet(a).Escrowed())
	uassert.Equal(t, int64(500), mustGet(b).Escrowed())
	uassert.Equal(t, int64(520), Escrowed())

	mallory0 := bal(mallory)
	testing.SetRealm(testing.NewUserRealm(mallory))
	CancelUnclaimed(cross(cur), b)
	uassert.Equal(t, mallory0+500, bal(mallory))
	uassert.Equal(t, int64(20), Escrowed())
	solvent(t)
}

func TestRender(cur realm, t *testing.T) {
	reset()
	empty := Render("")
	uassert.True(t, strings.Contains(empty, "# MilestoneVault"), empty)
	uassert.True(t, strings.Contains(empty, "No vaults here yet"), empty)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(ugnot(3))
	testing.IssueCoins(realmAddr, ugnot(3))
	CreateVault(cross(cur), "Fix **bold** <gno-form>", "", carol.String(), 1, "Spec=1|Ship=2", 48)
	testing.SetOriginSend(nil)

	home := Render("")
	uassert.True(t, strings.Contains(home, "| 0.000003 GNOT |"), home)
	uassert.True(t, strings.Contains(home, "Fix \\*\\*bold\\*\\* \\<gno\\-form\\>"), "titles are escaped: "+home)
	uassert.True(t, strings.Contains(home, "Create a vault"), home)
	uassert.True(t, strings.Contains(Render("open"), "#1"), "open filter")
	uassert.False(t, strings.Contains(Render("closed"), "#1"), "closed filter")

	detail := Render("v/1")
	uassert.True(t, strings.Contains(detail, "Claim vault"), detail)
	uassert.True(t, strings.Contains(detail, "func=ClaimVault&id=1"), detail)
	uassert.True(t, strings.Contains(detail, "Checks pass"), detail)
	uassert.True(t, strings.Contains(detail, "## Payout schedule"), detail)

	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimVault(cross(cur), 1)
	SubmitMilestone(cross(cur), 1, 1, "javascript:alert(1)")
	detail = Render("v/1")
	uassert.True(t, strings.Contains(detail, "Approve milestone 1"), detail)
	uassert.True(t, strings.Contains(detail, "<gno-form exec=\"RequestRevision\">"), detail)
	uassert.False(t, strings.Contains(detail, "](javascript"), "unsafe proof is not a link")

	inbox := Render("u/" + carol.String())
	uassert.True(t, strings.Contains(inbox, "Waiting for your review"), inbox)
	uassert.True(t, strings.Contains(inbox, "milestone 1"), inbox)
	uassert.True(t, strings.Contains(Render("u/nope"), "Not a valid address"), "bad address")

	js := Render("json")
	uassert.True(t, strings.Contains(js, `"escrowed":3`), js)
	uassert.True(t, strings.Contains(js, `"title":"Fix **bold** \u003cgno-form\u003e"`), js)
	uassert.True(t, strings.Contains(Render("json/v/1"), `"status":"in review"`), "json vault")
	uassert.Equal(t, `{"error":"vault not found"}`, Render("json/v/9"))
	uassert.True(t, strings.Contains(Render("v/9"), "Vault not found"), "missing vault")
	uassert.True(t, strings.Contains(Render("guide"), "gnokey maketx call"), "guide")
	uassert.True(t, strings.Contains(Render("nope"), "Page not found"), "404")
}

func TestRenderUserBounded(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	total := pageSize + 3
	for i := 0; i < total; i++ {
		fund(0, cur, alice, "", 1, "Ship=10", 10, 24)
	}

	out := Render("u/" + alice.String())
	uassert.True(t, strings.Contains(out, "#"+strconv.Itoa(total)+" "), "newest vault shown")
	uassert.True(t, strings.Contains(out, "#4 "), "20th newest vault shown")
	uassert.False(t, strings.Contains(out, "[#3 "), "older vault beyond pageSize omitted")
	uassert.False(t, strings.Contains(out, "[#1 "), "oldest vault omitted")
	uassert.True(t, strings.Contains(out, "Showing up to 20 matches"), "pagination notice shown")
}
