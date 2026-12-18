package bounty_panel

import (
	"strings"
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	testAdmin = testutils.TestAddress("bpadmin")
	funder1   = testutils.TestAddress("bpfunder1")
	funder2   = testutils.TestAddress("bpfunder2")
	res1      = testutils.TestAddress("bpresolver1")
	res2      = testutils.TestAddress("bpresolver2")
	res3      = testutils.TestAddress("bpresolver3")
	con1      = testutils.TestAddress("bpcontrib1")
	con2      = testutils.TestAddress("bpcontrib2")
	con3      = testutils.TestAddress("bpcontrib3")
	mallory   = testutils.TestAddress("bpmallory")
)

// Harness notes (carried from the grants/bounties suites): init runs
// with an empty origin context under test, so the seed deploy captures
// the roles directly here; banker state resets per test while realm
// globals persist, so the monetary invariant is asserted in DELTA form
// after re-seeding carried liabilities; testing.SetRealm only affects
// the frame that calls it, so every staged call re-stages.
//
// One harness artifact is load-bearing and is called out at each use:
// a panic caught by uassert does NOT roll back realm globals in the
// test VM, whereas on-chain it aborts and reverts the whole
// transaction. Tests that deliberately abort mid-mutation therefore
// assert on the fields written BEFORE the abort point and never reuse
// the dirtied path afterwards.
func init() {
	admin = testAdmin
	feeRecipient = testAdmin
	self = chain.PackageAddress("gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/bounty_panel")
}

type baseline struct{ held, open, users, fees int64 }

// begin re-seeds the realm address with the liabilities carried over
// from earlier tests (the banker resets, realm globals do not) and
// snapshots the four accounting terms.
func begin() baseline {
	if l := Liabilities(); l > 0 {
		testing.IssueCoins(Address(), ugnot(l))
	}
	return baseline{held: Held(), open: OpenTotal(), users: UsersTotal(), fees: FeesAccrued()}
}

// snap is begin() without seeding — for the int64-saturation tests,
// which must not mint the saturating amount into the bank.
func snap() baseline {
	return baseline{held: Held(), open: OpenTotal(), users: UsersTotal(), fees: FeesAccrued()}
}

// conserved asserts ΔH == ΔB + ΔU + ΔF + extraSurplus, the realm's
// stated monetary invariant in delta form.
func (b baseline) conserved(t *testing.T, extraSurplus int64) {
	t.Helper()
	dH := Held() - b.held
	dB := OpenTotal() - b.open
	dU := UsersTotal() - b.users
	dF := FeesAccrued() - b.fees
	if dH != dB+dU+dF+extraSurplus {
		t.Fatalf("conservation violated: ΔH=%d ΔB=%d ΔU=%d ΔF=%d ΔS=%d", dH, dB, dU, dF, extraSurplus)
	}
	if Liabilities() != OpenTotal()+UsersTotal()+FeesAccrued() {
		t.Fatalf("Liabilities() = %d, want B+U+F", Liabilities())
	}
}

// openSum recomputes Σ amount over Open bounties — the application
// invariant B == openTotal, checked independently of the counter.
func openSum() int64 {
	sum := int64(0)
	for id := int64(1); id <= NumBounties(); id++ {
		_, _, amount, _, _, _, status, _, _, _, _ := BountyInfo(id)
		if status == StatusOpen {
			sum += amount
		}
	}
	return sum
}

// voteSum recomputes Σ votes over a bounty's submissions — must always
// equal the number of live ballots, which is what makes the re-vote
// decrement correct.
func voteSum(t *testing.T, id int64) {
	t.Helper()
	sum := int64(0)
	for _, a := range []address{con1, con2, con3, mallory, funder1, funder2, res1, res2, res3} {
		if _, _, v, ok := SubmissionOf(id, a); ok {
			sum += v
		}
	}
	if sum != VotesCast(id) {
		t.Fatalf("ballot invariant violated on #%d: Σ votes=%d, live ballots=%d", id, sum, VotesCast(id))
	}
}

func appInvariant(t *testing.T) {
	t.Helper()
	if got := openSum(); got != OpenTotal() {
		t.Fatalf("app invariant violated: openTotal=%d, Σ open=%d", OpenTotal(), got)
	}
}

func coinsOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

func ugnot(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(Denom, n))
}

func panelCSV(addrs ...address) string {
	out := ""
	for i, a := range addrs {
		if i > 0 {
			out += ","
		}
		out += a.String()
	}
	return out
}

// createAs performs a chain-faithful funded CreateBounty and then
// CLEARS the send envelope, because every other entrypoint in this
// realm rejects attached coins.
func createAs(cur realm, from address, n int64, title, desc, panel string, threshold, submitBlocks, resolveBlocks int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(ugnot(n))
	testing.IssueCoins(Address(), ugnot(n))
	id := CreateBounty(cross(cur), title, desc, panel, threshold, submitBlocks, resolveBlocks, MaxFeeBps)
	testing.SetOriginSend(nil)
	return id
}

// NOTE ON STAGING: every caller is staged with testing.SetRealm INLINE
// in the test function's own frame, never through a helper. The
// override is recorded per FRAME INDEX (tests/stdlibs/testing
// context_testing.go: ctx.RealmFrames[frameIdx]), so a helper that
// sets the realm and returns leaves the test frame untouched and the
// previous staging silently wins. createAs above is safe only because
// it makes the call it stages from inside its own frame.

// --- 1. deployment state ---

func TestInitialConfig(t *testing.T) {
	if Admin() != testAdmin || FeeRecipient() != testAdmin {
		t.Fatal("seeded roles mismatch")
	}
	if FeeBps() != 0 || NumBounties() != 0 || OpenTotal() != 0 || Held() != 0 {
		t.Fatal("initial state not zero")
	}
	var zero address
	if Address() == zero {
		t.Fatal("realm address is zero")
	}
	if MaxFeeBps != 1000 {
		t.Fatalf("MaxFeeBps = %d, want 1000", MaxFeeBps)
	}
}

// --- 2. creation ---

func TestCreateBounty(cur realm, t *testing.T) {
	b := begin()
	h := runtime.ChainHeight()
	id := createAs(cur, funder1, 500000, "port the indexer", "a fine description",
		panelCSV(res1, res2, res3), 2, 100, 1000)
	if id != 1 {
		t.Fatalf("first id = %d", id)
	}
	f, title, amount, snapBps, subDl, resDl, status, winner, nsubs, psize, thr := BountyInfo(id)
	var zero address
	if f != funder1 || title != "port the indexer" || amount != 500000 || snapBps != 0 ||
		status != StatusOpen || winner != zero || nsubs != 0 || psize != 3 || thr != 2 {
		t.Fatalf("bounty fields wrong: %v %q %d %d %s %v %d %d %d",
			f, title, amount, snapBps, status, winner, nsubs, psize, thr)
	}
	if subDl != h+100 || resDl != h+100+1000 {
		t.Fatalf("deadlines = %d/%d, want %d/%d", subDl, resDl, h+100, h+100+1000)
	}
	if Description(id) != "a fine description" {
		t.Fatal("description mismatch")
	}
	// The panel is fixed, sorted and queryable; non-members are not in it.
	if !IsPanelMember(id, res1) || !IsPanelMember(id, res2) || !IsPanelMember(id, res3) {
		t.Fatal("panel member missing")
	}
	if IsPanelMember(id, funder1) || IsPanelMember(id, con1) || IsPanelMember(id, mallory) {
		t.Fatal("non-member reported as panel member")
	}
	if Panel(id) == "" {
		t.Fatal("Panel() empty")
	}
	if VotesCast(id) != 0 {
		t.Fatal("fresh bounty has ballots")
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestCreateRejectsEnvelope(cur realm, t *testing.T) {
	b := begin()
	p := panelCSV(res1, res2)

	// Non-EOA and malformed envelopes — the coinio.Receive guards.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "direct EOA call", func() {
		CreateBounty(cross(cur), "evil", "d", p, 1, 100, 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "exactly one coin type", func() {
		CreateBounty(cross(cur), "no coins", "d", p, 1, 100, 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("foo", 5), chain.NewCoin(Denom, 5)))
	uassert.AbortsContains(t, cur, "exactly one coin type", func() {
		CreateBounty(cross(cur), "mixed", "d", p, 1, 100, 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(chain.Coins{chain.NewCoin(Denom, 0)})
	uassert.AbortsContains(t, cur, "amount must be positive", func() {
		CreateBounty(cross(cur), "zero", "d", p, 1, 100, 100, MaxFeeBps)
	})
	// A non-ugnot envelope is not silently accepted as escrow.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("gjunk", 500)))
	uassert.AbortsContains(t, cur, "ugnot", func() {
		CreateBounty(cross(cur), "wrong denom", "d", p, 1, 100, 100, MaxFeeBps)
	})

	testing.SetOriginSend(nil)
	if NumBounties() != 1 {
		t.Fatalf("rejected creates leaked state: NumBounties = %d", NumBounties())
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestCreateRejectsInputs(cur realm, t *testing.T) {
	b := begin()
	p := panelCSV(res1, res2, res3)

	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "title must be", func() {
		CreateBounty(cross(cur), "", "d", p, 1, 100, 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "title may only contain", func() {
		CreateBounty(cross(cur), "[x](y)", "d", p, 1, 100, 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "description must be", func() {
		CreateBounty(cross(cur), "ok title", "", p, 1, 100, 100, MaxFeeBps)
	})
	longDesc := ""
	for i := 0; i <= MaxDescLen; i++ {
		longDesc += "x"
	}
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "description must be", func() {
		CreateBounty(cross(cur), "ok title", longDesc, p, 1, 100, 100, MaxFeeBps)
	})

	// Both windows are independently bounded.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "submitBlocks out of range", func() {
		CreateBounty(cross(cur), "t", "d", p, 1, 0, 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "submitBlocks out of range", func() {
		CreateBounty(cross(cur), "t", "d", p, 1, MaxDurationBlocks+1, 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "resolveBlocks out of range", func() {
		CreateBounty(cross(cur), "t", "d", p, 1, 100, 0, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "resolveBlocks out of range", func() {
		CreateBounty(cross(cur), "t", "d", p, 1, 100, MaxDurationBlocks+1, MaxFeeBps)
	})

	testing.SetOriginSend(nil)
	if NumBounties() != 1 {
		t.Fatalf("rejected creates leaked state: NumBounties = %d", NumBounties())
	}
	appInvariant(t)
	b.conserved(t, 0)
}

// TestPanelIntegrity is the gate on the single piece of genuinely new
// state in this realm. A malformed panel is not a cosmetic problem: a
// mistyped resolver silently shrinks the effective panel and can put
// the threshold permanently out of reach.
func TestPanelIntegrity(cur realm, t *testing.T) {
	b := begin()

	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "panel contains an empty entry", func() {
		CreateBounty(cross(cur), "t", "d", "", 1, 100, 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "panel contains an empty entry", func() {
		CreateBounty(cross(cur), "t", "d", panelCSV(res1)+",", 1, 100, 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "panel contains an empty entry", func() {
		CreateBounty(cross(cur), "t", "d", ","+panelCSV(res1), 1, 100, 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "panel contains an invalid address", func() {
		CreateBounty(cross(cur), "t", "d", "not-an-address", 1, 100, 100, MaxFeeBps)
	})
	// A single bad member among good ones must reject the WHOLE panel.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "panel contains an invalid address", func() {
		CreateBounty(cross(cur), "t", "d", panelCSV(res1, res2)+",g1deadbeef", 1, 100, 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "panel contains a duplicate address", func() {
		CreateBounty(cross(cur), "t", "d", panelCSV(res1, res2, res1), 2, 100, 100, MaxFeeBps)
	})

	// Oversize panel.
	big := ""
	for i := int64(0); i <= MaxPanelSize; i++ {
		if i > 0 {
			big += ","
		}
		big += testutils.TestAddress("bppanel" + strconv.Itoa(int(i))).String()
	}
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "panel exceeds", func() {
		CreateBounty(cross(cur), "t", "d", big, 1, 100, 100, MaxFeeBps)
	})

	// Threshold must land inside [1, panelSize] — 0, negative and
	// panelSize+1 are all unreachable-resolution shapes.
	p := panelCSV(res1, res2, res3)
	for _, bad := range []int64{0, -1, 4, 1 << 40} {
		testing.SetRealm(testing.NewUserRealm(mallory))
		testing.SetOriginCaller(mallory)
		testing.SetOriginSend(ugnot(100))
		uassert.AbortsContains(t, cur, "threshold must be in", func() {
			CreateBounty(cross(cur), "t", "d", p, bad, 100, 100, MaxFeeBps)
		})
	}

	// Whitespace around entries is tolerated, and MaxPanelSize exactly
	// is accepted (the bound is inclusive).
	exact := ""
	for i := int64(0); i < MaxPanelSize; i++ {
		if i > 0 {
			exact += ", "
		}
		exact += testutils.TestAddress("bppanel" + strconv.Itoa(int(i))).String()
	}
	id := createAs(cur, funder2, 1000, "max panel", "d", exact, MaxPanelSize, 100, 100)
	if _, _, _, _, _, _, _, _, _, psize, thr := BountyInfo(id); psize != MaxPanelSize || thr != MaxPanelSize {
		t.Fatalf("max panel = %d/%d, want %d/%d", psize, thr, MaxPanelSize, MaxPanelSize)
	}
	if !IsPanelMember(id, testutils.TestAddress("bppanel0")) {
		t.Fatal("trimmed entry not registered")
	}

	// Cleanup: no submissions yet, so the funder may cancel.
	testing.SetRealm(testing.NewUserRealm(funder2))
	testing.SetOriginCaller(funder2)
	CancelBounty(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(funder2))
	testing.SetOriginCaller(funder2)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestCreationFeeCeiling(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SetFeeBps(cross(cur), 250)

	// The funder signs for a ceiling; a live fee above it aborts rather
	// than silently escrowing under worse terms.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(5000))
	uassert.AbortsContains(t, cur, "exceeds the caller's maximum", func() {
		CreateBounty(cross(cur), "ceiling", "d", panelCSV(res1), 1, 100, 100, 100)
	})
	// Exactly at the ceiling is accepted.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(5000))
	testing.IssueCoins(Address(), ugnot(5000))
	id := CreateBounty(cross(cur), "at ceiling", "d", panelCSV(res1), 1, 100, 100, 250)
	testing.SetOriginSend(nil)
	if _, _, _, snapBps, _, _, _, _, _, _, _ := BountyInfo(id); snapBps != 250 {
		t.Fatalf("snapshot bps = %d, want 250", snapBps)
	}

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SetFeeBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	CancelBounty(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

// --- 3. submission ---

func TestSubmitFlowAndBars(cur realm, t *testing.T) {
	b := begin()
	id := int64(1) // funder1's open bounty, panel {res1,res2,res3}

	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, "ipfs://work-one")
	testing.SetRealm(testing.NewUserRealm(con2))
	testing.SetOriginCaller(con2)
	Submit(cross(cur), id, "ipfs://work-two")
	if _, _, _, _, _, _, _, _, nsubs, _, _ := BountyInfo(id); nsubs != 2 {
		t.Fatalf("numSubs = %d, want 2", nsubs)
	}
	uri, _, votes, ok := SubmissionOf(id, con1)
	if !ok || uri != "ipfs://work-one" || votes != 0 {
		t.Fatalf("SubmissionOf(con1) = %q/%d/%v", uri, votes, ok)
	}

	// Re-submitting replaces the caller's OWN reference only; the count
	// is stable and nobody else's entry moves.
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, "ipfs://work-one-revised")
	if _, _, _, _, _, _, _, _, nsubs, _, _ := BountyInfo(id); nsubs != 2 {
		t.Fatalf("numSubs after re-submit = %d, want 2", nsubs)
	}
	if u, _, _, _ := SubmissionOf(id, con1); u != "ipfs://work-one-revised" {
		t.Fatal("re-submit did not replace the caller's own reference")
	}
	if u, _, _, _ := SubmissionOf(id, con2); u != "ipfs://work-two" {
		t.Fatal("re-submit altered another contributor's submission")
	}

	// The funder cannot submit to their own bounty, and no panel
	// resolver may submit to a bounty they judge — the structural bar
	// that stops a resolver voting for their own work.
	testing.SetRealm(testing.NewUserRealm(funder1))
	testing.SetOriginCaller(funder1)
	uassert.AbortsWithMessage(t, cur, "the funder cannot submit to their own bounty", func() {
		Submit(cross(cur), id, "self deal")
	})
	for _, r := range []address{res1, res2, res3} {
		testing.SetRealm(testing.NewUserRealm(r))
		testing.SetOriginCaller(r)
		uassert.AbortsWithMessage(t, cur, "a panel resolver cannot submit to a bounty they judge", func() {
			Submit(cross(cur), id, "judge and be judged")
		})
	}

	// URI bounds and unknown bounty.
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	uassert.AbortsContains(t, cur, "uri must be", func() { Submit(cross(cur), id, "") })
	longURI := ""
	for i := 0; i <= MaxURILen; i++ {
		longURI += "u"
	}
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	uassert.AbortsContains(t, cur, "uri must be", func() { Submit(cross(cur), id, longURI) })
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	uassert.AbortsWithMessage(t, cur, "unknown bounty id", func() { Submit(cross(cur), 999, "ghost") })

	voteSum(t, id)
	appInvariant(t)
	b.conserved(t, 0)
}

func TestSubmissionWindowCloses(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, funder2, 40000, "short window", "d", panelCSV(res1, res2), 1, 5, 100)

	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, "in time")

	testing.SkipHeights(5) // height == submitDeadline

	testing.SetRealm(testing.NewUserRealm(con2))
	testing.SetOriginCaller(con2)
	uassert.AbortsWithMessage(t, cur, "submission window has closed", func() {
		Submit(cross(cur), id, "too late")
	})
	// Editing an existing submission is equally closed — this is what
	// makes a resolver's vote apply to content that can no longer move.
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	uassert.AbortsWithMessage(t, cur, "submission window has closed", func() {
		Submit(cross(cur), id, "late edit")
	})

	// Voting opens at exactly the same height the window closed.
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id, con1)
	if _, _, _, _, _, _, status, winner, _, _, _ := BountyInfo(id); status != StatusAwarded || winner != con1 {
		t.Fatalf("1-of-2 award failed: %s/%v", status, winner)
	}
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	ClaimAll(cross(cur))
	voteSum(t, id)
	appInvariant(t)
	b.conserved(t, 0)
}

// --- 4. resolution: the delta this realm exists for ---

func TestVoteAuthorizationAndWindow(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, funder1, 100000, "auth probe", "d", panelCSV(res1, res2, res3), 2, 10, 100)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, "work")

	// Before the submission window closes, nobody can vote — not even a
	// real resolver.
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	uassert.AbortsWithMessage(t, cur, "voting opens when the submission window closes", func() {
		Vote(cross(cur), id, con1)
	})

	testing.SkipHeights(10)

	// The funder is NOT a resolver here, and neither is the admin, a
	// contributor, a stranger, or an arbitrary code realm. This is the
	// separation of resolution authority from funding authority.
	for _, bad := range []address{funder1, testAdmin, con1, mallory, res1} {
		if bad == res1 {
			continue
		}
		testing.SetRealm(testing.NewUserRealm(bad))
		testing.SetOriginCaller(bad)
		uassert.AbortsWithMessage(t, cur, "only a panel resolver may vote", func() {
			Vote(cross(cur), id, con1)
		})
	}
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	uassert.AbortsWithMessage(t, cur, "only a panel resolver may vote", func() {
		Vote(cross(cur), id, con1)
	})

	// A resolver may only name an address that actually submitted.
	for _, notSub := range []address{con2, mallory, funder1, Address()} {
		testing.SetRealm(testing.NewUserRealm(res1))
		testing.SetOriginCaller(res1)
		uassert.AbortsWithMessage(t, cur, "candidate must have submitted to this bounty", func() {
			Vote(cross(cur), id, notSub)
		})
	}
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	uassert.AbortsWithMessage(t, cur, "unknown bounty id", func() { Vote(cross(cur), 999, con1) })

	if _, _, _, _, _, _, status, _, _, _, _ := BountyInfo(id); status != StatusOpen {
		t.Fatal("rejected votes changed status")
	}
	if BalanceOf(con1) != 0 {
		t.Fatal("rejected votes credited a balance")
	}
	voteSum(t, id)

	// After the resolution deadline the panel loses the ability to
	// award — the window is closed on both ends.
	testing.SkipHeights(100)
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	uassert.AbortsWithMessage(t, cur, "resolution window has closed", func() {
		Vote(cross(cur), id, con1)
	})

	// Funds are not trapped: the permissionless valve still applies.
	testing.SkipHeights(ExpiryGraceBlocks)
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	ExpireBounty(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(funder1))
	testing.SetOriginCaller(funder1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

// TestThresholdTallyAndRevote is the core correctness proof for the
// M-of-N mechanism: one live vote per resolver, changeable until the
// threshold lands, per-submission counts always summing to the live
// ballot count, and the Mth vote awarding atomically.
func TestThresholdTallyAndRevote(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, funder1, 100000, "tally probe", "d", panelCSV(res1, res2, res3), 2, 5, 500)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, "alpha")
	testing.SetRealm(testing.NewUserRealm(con2))
	testing.SetOriginCaller(con2)
	Submit(cross(cur), id, "beta")
	testing.SetRealm(testing.NewUserRealm(con3))
	testing.SetOriginCaller(con3)
	Submit(cross(cur), id, "gamma")
	testing.SkipHeights(5)

	check := func(a address, want int64) {
		t.Helper()
		if _, _, v, _ := SubmissionOf(id, a); v != want {
			t.Fatalf("votes(%v) = %d, want %d", a, v, want)
		}
	}

	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id, con1)
	check(con1, 1)
	voteSum(t, id)
	if c, ok := VoteOf(id, res1); !ok || c != con1.String() {
		t.Fatalf("VoteOf(res1) = %q/%v", c, ok)
	}
	if _, ok := VoteOf(id, res2); ok {
		t.Fatal("res2 reported as having voted")
	}

	// Re-casting the identical vote is rejected — it would otherwise be
	// a free way to double-count toward the threshold.
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	uassert.AbortsWithMessage(t, cur, "already voted for this submission", func() {
		Vote(cross(cur), id, con1)
	})
	check(con1, 1)

	// Changing a vote decrements the previous submission. The counts
	// must never drift above the number of live ballots.
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id, con2)
	check(con1, 0)
	check(con2, 1)
	voteSum(t, id)
	if VotesCast(id) != 1 {
		t.Fatalf("VotesCast = %d after a change, want 1", VotesCast(id))
	}
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id, con3)
	check(con2, 0)
	check(con3, 1)
	voteSum(t, id)

	// A second resolver splitting off does not reach the threshold.
	testing.SetRealm(testing.NewUserRealm(res2))
	testing.SetOriginCaller(res2)
	Vote(cross(cur), id, con1)
	check(con1, 1)
	check(con3, 1)
	voteSum(t, id)
	if _, _, _, _, _, _, status, _, _, _, _ := BountyInfo(id); status != StatusOpen {
		t.Fatal("split vote awarded below threshold")
	}
	if BalanceOf(con1) != 0 || BalanceOf(con3) != 0 {
		t.Fatal("split vote credited a balance")
	}

	// The Mth vote for one submission awards it in the same call.
	testing.SetRealm(testing.NewUserRealm(res3))
	testing.SetOriginCaller(res3)
	Vote(cross(cur), id, con3)
	check(con3, 2)
	_, _, amount, _, _, _, status, winner, _, _, _ := BountyInfo(id)
	if status != StatusAwarded || winner != con3 {
		t.Fatalf("threshold award failed: %s/%v", status, winner)
	}
	if BalanceOf(con3) != amount {
		t.Fatalf("winner credited %d, want %d", BalanceOf(con3), amount)
	}
	if BalanceOf(con1) != 0 || BalanceOf(con2) != 0 {
		t.Fatal("non-winner credited")
	}
	voteSum(t, id)
	appInvariant(t)

	testing.SetRealm(testing.NewUserRealm(con3))
	testing.SetOriginCaller(con3)
	ClaimAll(cross(cur))
	b.conserved(t, 0)
}

// TestAwardIsTerminal proves the three properties the objective names
// directly: no double payout, no unauthorized claim, no second
// resolution of a settled bounty.
func TestAwardIsTerminal(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, funder1, 60000, "terminal probe", "d", panelCSV(res1, res2), 1, 3, 200)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, "alpha")
	testing.SetRealm(testing.NewUserRealm(con2))
	testing.SetOriginCaller(con2)
	Submit(cross(cur), id, "beta")
	testing.SkipHeights(3)

	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id, con1)
	if _, _, _, _, _, _, status, winner, _, _, _ := BountyInfo(id); status != StatusAwarded || winner != con1 {
		t.Fatalf("award failed: %s/%v", status, winner)
	}
	credited := BalanceOf(con1)

	// Every path that could move the escrow a second time is shut.
	testing.SetRealm(testing.NewUserRealm(res2))
	testing.SetOriginCaller(res2)
	uassert.AbortsWithMessage(t, cur, "bounty is not open", func() { Vote(cross(cur), id, con2) })
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	uassert.AbortsWithMessage(t, cur, "bounty is not open", func() { Vote(cross(cur), id, con2) })
	testing.SetRealm(testing.NewUserRealm(con3))
	testing.SetOriginCaller(con3)
	uassert.AbortsWithMessage(t, cur, "bounty is not open", func() { Submit(cross(cur), id, "late") })
	testing.SetRealm(testing.NewUserRealm(funder1))
	testing.SetOriginCaller(funder1)
	uassert.AbortsWithMessage(t, cur, "bounty is not open", func() { CancelBounty(cross(cur), id) })
	testing.SkipHeights(200 + ExpiryGraceBlocks)
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	uassert.AbortsWithMessage(t, cur, "bounty is not open", func() { ExpireBounty(cross(cur), id) })

	if BalanceOf(con1) != credited {
		t.Fatalf("balance moved after award: %d, want %d", BalanceOf(con1), credited)
	}

	// The winner's balance is claimable only by the winner. Nobody
	// else's call can reach it — balances are keyed by the runtime-
	// derived caller address, never by a parameter.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	uassert.AbortsContains(t, cur, "insufficient balance", func() { Claim(cross(cur), credited) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	uassert.AbortsWithMessage(t, cur, "nothing to claim", func() { ClaimAll(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(con2))
	testing.SetOriginCaller(con2)
	uassert.AbortsWithMessage(t, cur, "nothing to claim", func() { ClaimAll(cross(cur)) })

	before := coinsOf(con1)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	ClaimAll(cross(cur))
	if coinsOf(con1)-before != credited {
		t.Fatalf("claimed %d, want %d", coinsOf(con1)-before, credited)
	}
	// Claiming twice pays nothing the second time.
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	uassert.AbortsWithMessage(t, cur, "nothing to claim", func() { ClaimAll(cross(cur)) })
	if BalanceOf(con1) != 0 {
		t.Fatal("balance survived a full claim")
	}
	appInvariant(t)
	b.conserved(t, 0)
}

// TestFeeSnapshotSurvivesAdminChange closes the settlement-time race:
// the fee a bounty settles at is the one it was created under, so an
// admin cannot raise the fee after seeing a bounty funded.
func TestFeeSnapshotSurvivesAdminChange(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SetFeeBps(cross(cur), 250)
	id := createAs(cur, funder1, 100000, "snapshot probe", "d", panelCSV(res1), 1, 3, 200)
	// Admin swings the fee to the cap in both directions after funding.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SetFeeBps(cross(cur), MaxFeeBps)

	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, "alpha")
	testing.SkipHeights(3)
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id, con1)

	// 250 bps of 100000 == 2500; the live 1000 bps is not applied.
	if BalanceOf(con1) != 97500 {
		t.Fatalf("winner credited %d, want 97500 (snapshot 250 bps)", BalanceOf(con1))
	}
	if FeesAccrued()-b.fees != 2500 {
		t.Fatalf("fee accrued %d, want 2500", FeesAccrued()-b.fees)
	}
	// credited + fee == amount exactly: no rounding leak in either
	// direction across the feeledger boundary.
	if (BalanceOf(con1)-b.users)+(FeesAccrued()-b.fees) != 100000 {
		t.Fatal("credited + fee != amount")
	}

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SetFeeBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	ClaimAll(cross(cur))
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	WithdrawFees(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestFeeRoundingFavorsWinner(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SetFeeBps(cross(cur), 250)

	// 3 * 250 / 10000 == 0.075 -> floor 0. The fee never rounds up
	// against the winner, and there is no minimum fee.
	id := createAs(cur, funder1, 3, "dust", "d", panelCSV(res1), 1, 1, 200)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, "alpha")
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id, con1)
	if BalanceOf(con1) != 3 {
		t.Fatalf("dust bounty credited %d, want 3", BalanceOf(con1))
	}
	if FeesAccrued() != b.fees {
		t.Fatal("dust bounty accrued a fee")
	}
	fee, credited := FeeOn(3)
	if fee != 0 || credited != 3 {
		t.Fatalf("FeeOn(3) = %d/%d", fee, credited)
	}

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SetFeeBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

// --- 5. the two exits that are not an award ---

// TestCancelRequiresNoSubmissions is the anti-harvest guarantee: once a
// contributor has done work, the funder can no longer take the escrow
// back unilaterally. This is the behaviour that differs deliberately
// from the sibling grants realm.
func TestCancelRequiresNoSubmissions(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, funder1, 70000, "harvest probe", "d", panelCSV(res1, res2), 2, 50, 200)

	// Only the funder may cancel at all.
	for _, bad := range []address{testAdmin, mallory, res1, con1} {
		testing.SetRealm(testing.NewUserRealm(bad))
		testing.SetOriginCaller(bad)
		uassert.AbortsWithMessage(t, cur, "only the bounty funder may cancel", func() {
			CancelBounty(cross(cur), id)
		})
	}
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	uassert.AbortsWithMessage(t, cur, "only the bounty funder may cancel", func() {
		CancelBounty(cross(cur), id)
	})

	// With no submissions, the funder may cancel and is refunded in full.
	empty := createAs(cur, funder1, 11000, "no takers", "d", panelCSV(res1), 1, 50, 200)
	testing.SetRealm(testing.NewUserRealm(funder1))
	testing.SetOriginCaller(funder1)
	CancelBounty(cross(cur), empty)
	if _, _, _, _, _, _, status, _, _, _, _ := BountyInfo(empty); status != StatusCancelled {
		t.Fatal("cancel did not finalize")
	}
	if BalanceOf(funder1) != 11000 {
		t.Fatalf("cancel refunded %d, want 11000 (fee-free)", BalanceOf(funder1))
	}
	testing.SetRealm(testing.NewUserRealm(funder1))
	testing.SetOriginCaller(funder1)
	ClaimAll(cross(cur))

	// One submission closes the door permanently.
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, "real work")
	testing.SetRealm(testing.NewUserRealm(funder1))
	testing.SetOriginCaller(funder1)
	uassert.AbortsWithMessage(t, cur,
		"cannot cancel a bounty that has submissions; it must be resolved or expire", func() {
			CancelBounty(cross(cur), id)
		})
	if _, _, _, _, _, _, status, _, _, _, _ := BountyInfo(id); status != StatusOpen {
		t.Fatal("rejected cancel changed status")
	}
	if BalanceOf(funder1) != 0 {
		t.Fatal("rejected cancel credited the funder")
	}

	// It stays closed even after the resolution window lapses: the only
	// remaining exits are an award or the permissionless valve.
	testing.SkipHeights(50 + 200 + ExpiryGraceBlocks)
	testing.SetRealm(testing.NewUserRealm(funder1))
	testing.SetOriginCaller(funder1)
	uassert.AbortsWithMessage(t, cur,
		"cannot cancel a bounty that has submissions; it must be resolved or expire", func() {
			CancelBounty(cross(cur), id)
		})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	ExpireBounty(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(funder1))
	testing.SetOriginCaller(funder1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

// TestExpiryValveIsPermissionless proves escrow cannot be trapped by an
// absent or deadlocked panel, and that the refund follows the funder
// rather than whoever happened to call.
func TestExpiryValveIsPermissionless(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, funder2, 90000, "deadlock probe", "d", panelCSV(res1, res2, res3), 3, 3, 10)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, "alpha")
	testing.SetRealm(testing.NewUserRealm(con2))
	testing.SetOriginCaller(con2)
	Submit(cross(cur), id, "beta")
	testing.SkipHeights(3)

	// A permanently split panel: 3-of-3 required, votes spread 2/1.
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id, con1)
	testing.SetRealm(testing.NewUserRealm(res2))
	testing.SetOriginCaller(res2)
	Vote(cross(cur), id, con1)
	testing.SetRealm(testing.NewUserRealm(res3))
	testing.SetOriginCaller(res3)
	Vote(cross(cur), id, con2)
	voteSum(t, id)
	if _, _, _, _, _, _, status, _, _, _, _ := BountyInfo(id); status != StatusOpen {
		t.Fatal("split panel awarded")
	}

	// Not expirable until the deadline AND the grace have both passed.
	testing.SkipHeights(10 + ExpiryGraceBlocks - 1)
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	uassert.AbortsWithMessage(t, cur, "bounty is not expirable yet", func() {
		ExpireBounty(cross(cur), id)
	})
	testing.SkipHeights(1)

	// Anyone may fire the valve — here a party with no role at all —
	// and the money goes to the funder, not the caller.
	mBefore, fBefore := BalanceOf(mallory), BalanceOf(funder2)
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	ExpireBounty(cross(cur), id)
	if _, _, _, _, _, _, status, _, _, _, _ := BountyInfo(id); status != StatusExpired {
		t.Fatal("expire did not finalize")
	}
	if BalanceOf(mallory) != mBefore {
		t.Fatal("expiry paid the caller")
	}
	if BalanceOf(funder2)-fBefore != 90000 {
		t.Fatalf("funder refunded %d, want 90000 (fee-free)", BalanceOf(funder2)-fBefore)
	}
	if FeesAccrued() != b.fees {
		t.Fatal("expiry refund charged a fee")
	}
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	uassert.AbortsWithMessage(t, cur, "bounty is not open", func() { ExpireBounty(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(funder2))
	testing.SetOriginCaller(funder2)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

// --- 6. roles, fees, surplus ---

func TestAdminAndFeeRoleBoundaries(cur realm, t *testing.T) {
	b := begin()
	for _, bad := range []address{mallory, funder1, res1} {
		testing.SetRealm(testing.NewUserRealm(bad))
		testing.SetOriginCaller(bad)
		uassert.AbortsWithMessage(t, cur, "admin only", func() { SetFeeBps(cross(cur), 100) })
		testing.SetRealm(testing.NewUserRealm(bad))
		testing.SetOriginCaller(bad)
		uassert.AbortsWithMessage(t, cur, "admin only", func() { SetFeeRecipient(cross(cur), bad) })
		testing.SetRealm(testing.NewUserRealm(bad))
		testing.SetOriginCaller(bad)
		uassert.AbortsWithMessage(t, cur, "admin only", func() { TransferAdmin(cross(cur), bad) })
		testing.SetRealm(testing.NewUserRealm(bad))
		testing.SetOriginCaller(bad)
		uassert.AbortsWithMessage(t, cur, "only the fee recipient may withdraw fees", func() {
			WithdrawFees(cross(cur))
		})
		testing.SetRealm(testing.NewUserRealm(bad))
		testing.SetOriginCaller(bad)
		uassert.AbortsWithMessage(t, cur, "only the fee recipient may sweep surplus", func() {
			SweepDenom(cross(cur), Denom)
		})
	}
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	uassert.AbortsWithMessage(t, cur, "admin only", func() { SetFeeBps(cross(cur), 100) })

	// The hard cap is enforced against the admin too.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	uassert.AbortsContains(t, cur, "fee bps out of range", func() { SetFeeBps(cross(cur), MaxFeeBps+1) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	uassert.AbortsContains(t, cur, "fee bps out of range", func() { SetFeeBps(cross(cur), -1) })
	var zero address
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	uassert.AbortsWithMessage(t, cur, "empty fee recipient", func() { SetFeeRecipient(cross(cur), zero) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	uassert.AbortsWithMessage(t, cur, "empty admin address", func() { TransferAdmin(cross(cur), zero) })
	if Admin() != testAdmin || FeeRecipient() != testAdmin || FeeBps() != 0 {
		t.Fatal("rejected admin calls mutated state")
	}
	b.conserved(t, 0)
}

func TestFeeRecipientRotationAndWithdrawal(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SetFeeBps(cross(cur), 500)
	id := createAs(cur, funder1, 200000, "fee probe", "d", panelCSV(res1), 1, 2, 200)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, "alpha")
	testing.SkipHeights(2)
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id, con1)
	if FeesAccrued()-b.fees != 10000 {
		t.Fatalf("fee = %d, want 10000", FeesAccrued()-b.fees)
	}

	// Rotating the role carries the pot accrued so far with it.
	newRecipient := testutils.TestAddress("bpfeerec2")
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SetFeeRecipient(cross(cur), newRecipient)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	uassert.AbortsWithMessage(t, cur, "only the fee recipient may withdraw fees", func() {
		WithdrawFees(cross(cur))
	})
	before := coinsOf(newRecipient)
	pot := FeesAccrued()
	testing.SetRealm(testing.NewUserRealm(newRecipient))
	testing.SetOriginCaller(newRecipient)
	WithdrawFees(cross(cur))
	if coinsOf(newRecipient)-before != pot {
		t.Fatalf("withdrew %d, want %d", coinsOf(newRecipient)-before, pot)
	}
	if FeesAccrued() != 0 {
		t.Fatal("pot survived withdrawal")
	}
	testing.SetRealm(testing.NewUserRealm(newRecipient))
	testing.SetOriginCaller(newRecipient)
	uassert.AbortsWithMessage(t, cur, "no fees accrued", func() { WithdrawFees(cross(cur)) })

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SetFeeRecipient(cross(cur), testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SetFeeBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestSweepCannotReachEscrowOrBalances(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, funder1, 25000, "open during sweep", "d", panelCSV(res1), 1, 500, 500)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, "alpha")

	// Out-of-band coins arrive at the realm address.
	testing.IssueCoins(Address(), ugnot(4444))
	testing.IssueCoins(Address(), chain.NewCoins(chain.NewCoin("gjunk", 12)))
	b.conserved(t, 4444)
	if Surplus() != 4444 {
		t.Fatalf("Surplus = %d, want 4444", Surplus())
	}

	openBefore, usersBefore, feesBefore := OpenTotal(), UsersTotal(), FeesAccrued()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SweepDenom(cross(cur), Denom)
	if Surplus() != 0 {
		t.Fatalf("Surplus after sweep = %d", Surplus())
	}
	if OpenTotal() != openBefore || UsersTotal() != usersBefore || FeesAccrued() != feesBefore {
		t.Fatal("sweep reached escrow, balances or the fee pot")
	}
	jBefore := banker.NewReadonlyBanker().GetCoin(testAdmin, "gjunk")
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SweepDenom(cross(cur), "gjunk")
	if banker.NewReadonlyBanker().GetCoin(testAdmin, "gjunk")-jBefore != 12 {
		t.Fatal("foreign denom not swept")
	}
	// With no surplus left, a repeat sweep ABORTS rather than reaching
	// into reserved escrow — coinio refuses a zero-surplus sweep
	// outright, which is the stronger of the two safe behaviours.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	uassert.AbortsContains(t, cur, "no surplus to sweep", func() {
		SweepDenom(cross(cur), Denom)
	})
	if Surplus() != 0 || OpenTotal() != openBefore {
		t.Fatal("repeat sweep moved escrow")
	}
	// A denom the realm never held is equally refused.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	uassert.AbortsContains(t, cur, "no surplus to sweep", func() {
		SweepDenom(cross(cur), "gnever")
	})
	b.conserved(t, 0)

	// The still-open bounty resolves normally afterwards.
	testing.SkipHeights(500)
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id, con1)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestClaimInvalidInputs(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	uassert.AbortsContains(t, cur, "amount must be positive", func() { Claim(cross(cur), 0) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	uassert.AbortsContains(t, cur, "amount must be positive", func() { Claim(cross(cur), -5) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	uassert.AbortsContains(t, cur, "insufficient balance", func() { Claim(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	uassert.AbortsWithMessage(t, cur, "nothing to claim", func() { ClaimAll(cross(cur)) })
	b.conserved(t, 0)
}

// --- 7. the stray-send guard ---

// TestStraySendRejected covers every non-payable entrypoint. In a
// fund-holding realm a stray send is not merely lost: it would land as
// surplus and become sweepable protocol revenue. Aborting reverts the
// transfer to the sender instead.
func TestStraySendRejected(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, funder1, 30000, "stray probe", "d", panelCSV(res1), 1, 100, 200)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, "alpha")

	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(ugnot(5))
	msg := "this entrypoint does not accept coins"
	uassert.AbortsWithMessage(t, cur, msg, func() { Submit(cross(cur), id, "paid") })
	uassert.AbortsWithMessage(t, cur, msg, func() { Vote(cross(cur), id, con1) })
	uassert.AbortsWithMessage(t, cur, msg, func() { CancelBounty(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, msg, func() { ExpireBounty(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, msg, func() { Claim(cross(cur), 1) })
	uassert.AbortsWithMessage(t, cur, msg, func() { ClaimAll(cross(cur)) })
	uassert.AbortsWithMessage(t, cur, msg, func() { WithdrawFees(cross(cur)) })
	uassert.AbortsWithMessage(t, cur, msg, func() { SweepDenom(cross(cur), Denom) })
	uassert.AbortsWithMessage(t, cur, msg, func() { SetFeeBps(cross(cur), 10) })
	uassert.AbortsWithMessage(t, cur, msg, func() { SetFeeRecipient(cross(cur), mallory) })
	uassert.AbortsWithMessage(t, cur, msg, func() { TransferAdmin(cross(cur), mallory) })

	// The guard fires before authorization, so it cannot be used to
	// probe roles, and it leaves no state behind.
	if Surplus() != 0 {
		t.Fatalf("stray send became surplus: %d", Surplus())
	}
	testing.SetOriginSend(nil)

	// Documented scope — and what this block does and does NOT prove.
	// The guard is IsUserCall-scoped, so a realm-routed call is
	// ADMITTED even with an origin envelope staged: that envelope was
	// delivered to the INTERMEDIARY realm's address and never reaches
	// this one. What is asserted here is exactly that admission, and
	// the identity it credits. It is NOT asserted that no coins
	// arrived: testing.SetOriginSend stages an envelope value without
	// moving any coin, so a surplus check here would be vacuous. The
	// real-coins property — stray transfers land as sweepable surplus
	// and can never become escrow — is carried by
	// TestSweepCannotReachEscrowOrBalances, which mints and moves.
	router := chain.PackageAddress("gno.land/r/demo/router")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/router"))
	testing.SetOriginSend(ugnot(5))
	Submit(cross(cur), id, "routed submission")
	testing.SetOriginSend(nil)
	uri, _, _, ok := SubmissionOf(id, router)
	if !ok {
		t.Fatal("realm-routed submit was rejected; the guard is IsUserCall-scoped and must admit it")
	}
	if uri != "routed submission" {
		t.Fatalf("routed submission recorded as %q", uri)
	}
	if _, _, _, ok := SubmissionOf(id, mallory); ok {
		t.Fatal("routed submit was credited to the origin caller rather than the calling realm")
	}

	testing.SkipHeights(100)
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id, con1)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

// --- 8. cross-realm identity ---

// TestRealmCallerIsAFirstClassParticipant: a code realm submits under
// its OWN address, wins, and claims with its own identity. Identity is
// derived from cur.Previous() at every step, so it stays consistent end
// to end and nothing accepts an identity as a parameter.
func TestRealmCallersCanWinAndClaim(cur realm, t *testing.T) {
	b := begin()
	realmAddr := chain.PackageAddress("gno.land/r/demo/contributor")
	id := createAs(cur, funder1, 8000, "realm friendly", "d", panelCSV(res1), 1, 3, 200)

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/contributor"))
	Submit(cross(cur), id, "realm work")
	if _, _, _, ok := SubmissionOf(id, realmAddr); !ok {
		t.Fatal("realm submission not keyed by the realm address")
	}
	testing.SkipHeights(3)
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id, realmAddr)
	if BalanceOf(realmAddr) != 8000 {
		t.Fatalf("realm winner credited %d, want 8000", BalanceOf(realmAddr))
	}
	// Another realm cannot claim it.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/thief"))
	uassert.AbortsWithMessage(t, cur, "nothing to claim", func() { ClaimAll(cross(cur)) })

	before := coinsOf(realmAddr)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/contributor"))
	ClaimAll(cross(cur))
	if coinsOf(realmAddr)-before != 8000 {
		t.Fatalf("realm claimed %d, want 8000", coinsOf(realmAddr)-before)
	}
	appInvariant(t)
	b.conserved(t, 0)
}

// --- 9. interleaving ---

// TestAdversarialInterleaving runs several bounties with different
// panels, thresholds and windows concurrently and checks that no
// operation on one can reach another.
func TestAdversarialInterleaving(cur realm, t *testing.T) {
	b := begin()
	a := createAs(cur, funder1, 30000, "lane a", "d", panelCSV(res1, res2), 1, 6, 300)
	c := createAs(cur, funder2, 50000, "lane c", "d", panelCSV(res2, res3), 2, 6, 300)

	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), a, "a-one")
	testing.SetRealm(testing.NewUserRealm(con2))
	testing.SetOriginCaller(con2)
	Submit(cross(cur), c, "c-two")
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), c, "c-one")

	// A resolver on one panel only is powerless on the other.
	testing.SkipHeights(6)
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	uassert.AbortsWithMessage(t, cur, "only a panel resolver may vote", func() {
		Vote(cross(cur), c, con1)
	})
	testing.SetRealm(testing.NewUserRealm(res3))
	testing.SetOriginCaller(res3)
	uassert.AbortsWithMessage(t, cur, "only a panel resolver may vote", func() {
		Vote(cross(cur), a, con1)
	})
	// A submitter to one bounty is not a candidate in the other.
	testing.SetRealm(testing.NewUserRealm(res2))
	testing.SetOriginCaller(res2)
	uassert.AbortsWithMessage(t, cur, "candidate must have submitted to this bounty", func() {
		Vote(cross(cur), a, con2)
	})

	// res2 sits on BOTH panels and must hold independent ballots.
	testing.SetRealm(testing.NewUserRealm(res2))
	testing.SetOriginCaller(res2)
	Vote(cross(cur), c, con1)
	testing.SetRealm(testing.NewUserRealm(res2))
	testing.SetOriginCaller(res2)
	Vote(cross(cur), a, con1)
	// a is 1-of-2, so that vote settled it; c is 2-of-2 and still open.
	if _, _, _, _, _, _, sa, _, _, _, _ := BountyInfo(a); sa != StatusAwarded {
		t.Fatal("lane a did not settle")
	}
	if _, _, _, _, _, _, sc, _, _, _, _ := BountyInfo(c); sc != StatusOpen {
		t.Fatal("lane a's award settled lane c")
	}
	if vc, _ := VoteOf(c, res2); vc != con1.String() {
		t.Fatal("ballot crossed bounties")
	}
	voteSum(t, a)
	voteSum(t, c)

	testing.SetRealm(testing.NewUserRealm(res3))
	testing.SetOriginCaller(res3)
	Vote(cross(cur), c, con1)
	if _, _, _, _, _, _, sc, wc, _, _, _ := BountyInfo(c); sc != StatusAwarded || wc != con1 {
		t.Fatalf("lane c resolution wrong: %s/%v", sc, wc)
	}
	// con1 won both; the balances add rather than overwrite.
	if BalanceOf(con1) != 80000 {
		t.Fatalf("con1 balance = %d, want 80000", BalanceOf(con1))
	}
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Claim(cross(cur), 30000)
	if BalanceOf(con1) != 50000 {
		t.Fatalf("partial claim left %d, want 50000", BalanceOf(con1))
	}
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

// --- 10. render ---

func TestRenderSanitizesUntrustedText(cur realm, t *testing.T) {
	b := begin()
	evil := "](http://evil) <script>x</script> ![i](http://evil/i.png)"
	id := createAs(cur, funder1, 12000, "render probe", evil, panelCSV(res1), 1, 100, 200)
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	Submit(cross(cur), id, evil)

	board := Render("")
	if board == "" {
		t.Fatal("empty board render")
	}
	detail := Render(strconv.FormatInt(id, 10))
	for _, bad := range []string{"<script>", "](http://evil)", "![i](http://evil/i.png)"} {
		if contains(detail, bad) {
			t.Fatalf("unsanitized %q survived into the detail render", bad)
		}
	}
	// Bad paths degrade to a warning rather than panicking a viewer.
	if !contains(Render("not-a-number"), "invalid bounty id") {
		t.Fatal("non-numeric path not handled")
	}
	if !contains(Render("999999"), "unknown bounty id") {
		t.Fatal("unknown id not handled")
	}
	// Conservation is surfaced to readers.
	if !contains(board, "conservation: OK") {
		t.Fatal("board does not report conservation")
	}

	testing.SetRealm(testing.NewUserRealm(funder1))
	testing.SetOriginCaller(funder1)
	uassert.AbortsContains(t, cur, "cannot cancel a bounty that has submissions", func() {
		CancelBounty(cross(cur), id)
	})
	testing.SkipHeights(100)
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id, con1)
	if !contains(Render(strconv.FormatInt(id, 10)), "winner:") {
		t.Fatal("awarded detail render omits the winner")
	}
	testing.SetRealm(testing.NewUserRealm(con1))
	testing.SetOriginCaller(con1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func contains(haystack, needle string) bool {
	if len(needle) > len(haystack) {
		return false
	}
	for i := 0; i+len(needle) <= len(haystack); i++ {
		if haystack[i:i+len(needle)] == needle {
			return true
		}
	}
	return false
}

// --- 11. int64 saturation ---

// TestCreateEscrowOverflow: the open-escrow counter is checked, not
// wrapped. A wrap would make openTotal understate liabilities and turn
// real escrow into sweepable surplus.
func TestCreateEscrowOverflow(cur realm, t *testing.T) {
	const maxInt64 = int64(1<<63 - 1)
	b := snap()
	fBig := testutils.TestAddress("bpfunderBig")
	p := panelCSV(res1)

	big := maxInt64 - OpenTotal() - 10
	testing.SetRealm(testing.NewUserRealm(fBig))
	testing.SetOriginCaller(fBig)
	testing.SetOriginSend(ugnot(big))
	id := CreateBounty(cross(cur), "fills escrow", "d", p, 1, 1000, 1000, MaxFeeBps)
	testing.SetOriginSend(nil)
	appInvariant(t)

	testing.SetRealm(testing.NewUserRealm(fBig))
	testing.SetOriginCaller(fBig)
	testing.SetOriginSend(ugnot(100))
	numBefore := NumBounties()
	uassert.AbortsWithMessage(t, cur, "open escrow overflow", func() {
		CreateBounty(cross(cur), "one too many", "d", p, 1, 1000, 1000, MaxFeeBps)
	})
	testing.SetOriginSend(nil)
	if NumBounties() != numBefore {
		t.Fatal("failed create mutated the id counter")
	}

	testing.SetRealm(testing.NewUserRealm(fBig))
	testing.SetOriginCaller(fBig)
	CancelBounty(cross(cur), id)
	testing.IssueCoins(Address(), ugnot(big))
	testing.SetRealm(testing.NewUserRealm(fBig))
	testing.SetOriginCaller(fBig)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

// TestSaturatedAwardCannotTrapFunds is the strongest fund-safety claim
// in the realm. It drives the ledger to the int64 boundary so that
// award() ALWAYS fails, then shows that (a) the failed award leaves the
// bounty open and the escrow accounted, (b) the refund path fails the
// same way while saturated, and (c) once the ledger drains, the
// permissionless valve still returns the escrow to the funder. A
// permanently un-awardable bounty is therefore still not a stuck one.
func TestSaturatedAwardCannotTrapFunds(cur realm, t *testing.T) {
	const maxInt64 = int64(1<<63 - 1)
	b := snap()
	fMax := testutils.TestAddress("bpfunderMax")
	wMax := testutils.TestAddress("bpwinnerMax")
	wRec := testutils.TestAddress("bpwinnerRec")
	p3 := panelCSV(res1, res2, res3)

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SetFeeBps(cross(cur), 0)

	// Fill the ledger with one enormous award.
	openCarried := OpenTotal()
	big := maxInt64 - Liabilities() - 50
	testing.SetRealm(testing.NewUserRealm(fMax))
	testing.SetOriginCaller(fMax)
	testing.SetOriginSend(ugnot(big))
	id1 := CreateBounty(cross(cur), "huge bounty", "d", panelCSV(res1), 1, 2, 1000, MaxFeeBps)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(wMax))
	Submit(cross(cur), id1, "w")
	testing.SkipHeights(2)
	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id1, wMax)
	if _, _, _, _, _, _, s, _, _, _, _ := BountyInfo(id1); s != StatusAwarded {
		t.Fatal("setup award failed")
	}
	appInvariant(t)

	// A second bounty whose award must now overflow the ledger.
	testing.SetRealm(testing.NewUserRealm(fMax))
	testing.SetOriginCaller(fMax)
	testing.SetOriginSend(ugnot(openCarried + 100))
	id2 := CreateBounty(cross(cur), "doomed bounty", "d", p3, 3, 2, 20, MaxFeeBps)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(wRec))
	Submit(cross(cur), id2, "w")
	testing.SkipHeights(2)

	testing.SetRealm(testing.NewUserRealm(res1))
	testing.SetOriginCaller(res1)
	Vote(cross(cur), id2, wRec)
	testing.SetRealm(testing.NewUserRealm(res2))
	testing.SetOriginCaller(res2)
	Vote(cross(cur), id2, wRec)
	if _, _, _, _, _, _, s, _, _, _, _ := BountyInfo(id2); s != StatusOpen {
		t.Fatal("awarded below threshold")
	}

	// The Mth vote reaches award() and aborts inside feeledger.
	openBefore := OpenTotal()
	testing.SetRealm(testing.NewUserRealm(res3))
	testing.SetOriginCaller(res3)
	uassert.AbortsWithMessage(t, cur, "feeledger: int64 overflow", func() {
		Vote(cross(cur), id2, wRec)
	})
	// Harness note: the caught panic does not roll back the vote tally
	// the way an on-chain abort would, so the assertions below are on
	// the escrow fields, which award() writes only AFTER the ledger
	// deposit succeeds. That ordering is the property under test.
	var noWinner address
	if _, _, _, _, _, _, s, w, _, _, _ := BountyInfo(id2); s != StatusOpen || w != noWinner {
		t.Fatalf("failed award finalized the bounty: %s/%v", s, w)
	}
	if OpenTotal() != openBefore {
		t.Fatal("failed award mutated openTotal")
	}
	if BalanceOf(wRec) != 0 {
		t.Fatal("failed award credited the winner")
	}
	appInvariant(t)

	// While saturated, the refund path hits the same joint check —
	// recorded honestly: in this state the escrow is temporarily
	// immovable in BOTH directions.
	testing.SkipHeights(20 + ExpiryGraceBlocks)
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	uassert.AbortsWithMessage(t, cur, "feeledger: int64 overflow", func() {
		ExpireBounty(cross(cur), id2)
	})

	// Draining the ledger restores both paths; the valve refunds the
	// funder, so the escrow was never actually trapped.
	testing.IssueCoins(Address(), ugnot(big))
	testing.SetRealm(testing.NewUserRealm(wMax))
	testing.SetOriginCaller(wMax)
	ClaimAll(cross(cur))
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	ExpireBounty(cross(cur), id2)
	if _, _, _, _, _, _, s, _, _, _, _ := BountyInfo(id2); s != StatusExpired {
		t.Fatal("valve did not fire after the ledger drained")
	}
	if BalanceOf(fMax) != openCarried+100 {
		t.Fatalf("funder refunded %d, want %d", BalanceOf(fMax), openCarried+100)
	}
	testing.IssueCoins(Address(), ugnot(openCarried+100))
	testing.SetRealm(testing.NewUserRealm(fMax))
	testing.SetOriginCaller(fMax)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

// --- 12. final state ---

// TestValveDrainsEverythingLeftOpen applies the no-stuck-funds claim to
// the whole suite rather than to one scenario: whatever state the
// preceding tests left behind, a single party with no role in any of it
// can return every remaining escrow to its own funder, using only the
// permissionless valve.
func TestValveDrainsEverythingLeftOpen(cur realm, t *testing.T) {
	b := begin()
	testing.SkipHeights(MaxDurationBlocks) // past every resolveDeadline

	drained := int64(0)
	for id := int64(1); id <= NumBounties(); id++ {
		funder, _, amount, _, _, _, status, _, _, _, _ := BountyInfo(id)
		if status != StatusOpen {
			continue
		}
		before := BalanceOf(funder)
		testing.SetRealm(testing.NewUserRealm(mallory))
		testing.SetOriginCaller(mallory)
		ExpireBounty(cross(cur), id)
		if got := BalanceOf(funder) - before; got != amount {
			t.Fatalf("#%d refunded %d to its funder, want %d", id, got, amount)
		}
		drained++
	}
	if drained == 0 {
		t.Fatal("expected at least one bounty left open by the suite")
	}
	if OpenTotal() != 0 {
		t.Fatalf("valve left %d in escrow", OpenTotal())
	}

	// Everyone claims down, so the only liability left is the fee pot.
	for _, a := range []address{
		funder1, funder2, con1, con2, con3, mallory, res1, res2, res3, testAdmin,
		testutils.TestAddress("bpfunderBig"), testutils.TestAddress("bpfunderMax"),
		testutils.TestAddress("bpwinnerMax"), testutils.TestAddress("bpwinnerRec"),
		testutils.TestAddress("bpfeerec2"),
		chain.PackageAddress("gno.land/r/demo/contributor"),
		chain.PackageAddress("gno.land/r/demo/router"),
	} {
		if BalanceOf(a) == 0 {
			continue
		}
		testing.SetRealm(testing.NewUserRealm(a))
		testing.SetOriginCaller(a)
		ClaimAll(cross(cur))
	}
	if UsersTotal() != 0 {
		t.Fatalf("%d claimable left unaccounted by the address sweep", UsersTotal())
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestFinalAccountingIsClean(cur realm, t *testing.T) {
	if OpenTotal() != 0 {
		t.Fatalf("suite left %d in open escrow", OpenTotal())
	}
	if UsersTotal() != 0 {
		t.Fatalf("suite left %d claimable", UsersTotal())
	}
	if openSum() != 0 {
		t.Fatal("open bounties remain")
	}
	if Liabilities() != FeesAccrued() {
		t.Fatalf("Liabilities = %d, want fee pot %d", Liabilities(), FeesAccrued())
	}
	// Every bounty reached a terminal state or is accounted as open.
	var zero address
	for id := int64(1); id <= NumBounties(); id++ {
		_, _, _, _, _, _, status, winner, _, _, _ := BountyInfo(id)
		switch status {
		case StatusAwarded:
			if winner == zero {
				t.Fatalf("#%d awarded with no winner", id)
			}
		case StatusCancelled, StatusExpired:
			if winner != zero {
				t.Fatalf("#%d refunded but carries a winner", id)
			}
		case StatusOpen:
			t.Fatalf("#%d still open at end of suite", id)
		default:
			t.Fatalf("#%d has unknown status %q", id, status)
		}
	}
}

// TestRealmPathDerivesFromThePkgPath pins the audit 2026-11-04 Y4
// repair: Render links were built from a namespace string literal that
// nothing compile-checked or tested. RealmPath now derives from the
// realm's own PkgPath at init; this asserts the derivation, not a
// magnitude, so a substitution miss can no longer render dead links
// while the fidelity obligations read FAITHFUL.
func TestRealmPathDerivesFromThePkgPath(t *testing.T) {
	if RealmPath == "" || !strings.HasPrefix(RealmPath, "/r/") ||
		!strings.HasSuffix(RealmPath, "/bounty_panel") {
		t.Fatalf("RealmPath not derived from PkgPath: %q", RealmPath)
	}
}
