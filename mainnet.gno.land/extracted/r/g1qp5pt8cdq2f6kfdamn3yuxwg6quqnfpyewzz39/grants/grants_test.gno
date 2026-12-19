package grants

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	testAdmin = testutils.TestAddress("grantsadmin")
	creator1  = testutils.TestAddress("creator1")
	creator2  = testutils.TestAddress("creator2")
	app1      = testutils.TestAddress("applicant1")
	app2      = testutils.TestAddress("applicant2")
	mallory   = testutils.TestAddress("gmallory")
)

// Harness notes (validated across three prior realms): init runs with
// empty origin context (seed deploy captures directly); banker state
// resets per test while realm globals persist, so the monetary
// invariant is asserted in delta form after re-seeding carried
// liabilities; SetRealm only affects the calling frame.
func init() {
	admin = testAdmin
	feeRecipient = testAdmin
	self = chain.PackageAddress("gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/grants")
}

type baseline struct{ held, open, users, fees int64 }

func begin() baseline {
	if l := Liabilities(); l > 0 {
		testing.IssueCoins(Address(), ugnot(l))
	}
	return baseline{held: Held(), open: OpenTotal(), users: UsersTotal(), fees: FeesAccrued()}
}

// snap is begin() without seeding — for int64-saturation tests only.
func snap() baseline {
	return baseline{held: Held(), open: OpenTotal(), users: UsersTotal(), fees: FeesAccrued()}
}

// conserved asserts ΔH == ΔG + ΔU + ΔF + extraSurplus.
func (b baseline) conserved(t *testing.T, extraSurplus int64) {
	t.Helper()
	dH := Held() - b.held
	dG := OpenTotal() - b.open
	dU := UsersTotal() - b.users
	dF := FeesAccrued() - b.fees
	if dH != dG+dU+dF+extraSurplus {
		t.Fatalf("conservation violated: ΔH=%d ΔG=%d ΔU=%d ΔF=%d ΔS=%d", dH, dG, dU, dF, extraSurplus)
	}
	if Liabilities() != OpenTotal()+UsersTotal()+FeesAccrued() {
		t.Fatalf("Liabilities() = %d, want G+U+F", Liabilities())
	}
}

// openSum recomputes Σ amount over Open grants — the application
// invariant G == openTotal.
func openSum() int64 {
	sum := int64(0)
	for id := int64(1); id <= NumGrants(); id++ {
		_, _, amount, _, _, status, _, _ := GrantInfo(id)
		if status == StatusOpen {
			sum += amount
		}
	}
	return sum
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

// createAs performs a chain-faithful funded CreateGrant. Must be
// called from the test function's frame.
func createAs(cur realm, from address, n int64, title, desc string, dur int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(ugnot(n))
	testing.IssueCoins(Address(), ugnot(n))
	id := CreateGrant(cross(cur), title, desc, dur, MaxFeeBps)
	testing.SetOriginSend(nil)
	// A real chain never carries one message's envelope into the next;
	// clearing it here keeps the fixture faithful (and the Y3 stray-send
	// guard, audit 2026-11-04, would otherwise abort the next call).
	testing.SetOriginSend(nil)
	return id
}

func TestInitialConfig(t *testing.T) {
	if Admin() != testAdmin || FeeRecipient() != testAdmin {
		t.Fatal("seeded roles mismatch")
	}
	if FeeBps() != 0 || NumGrants() != 0 || OpenTotal() != 0 || Held() != 0 {
		t.Fatal("initial state not zero")
	}
	var zero address
	if Address() == zero {
		t.Fatal("realm address is zero")
	}
}

func TestCreateGrant(cur realm, t *testing.T) {
	b := begin()
	h := runtime.ChainHeight()
	id := createAs(cur, creator1, 500000, "port the compiler", "a fine description", 1000)
	if id != 1 {
		t.Fatalf("first id = %d", id)
	}
	creator, title, amount, snapBps, deadline, status, winner, napps := GrantInfo(id)
	var zero address
	if creator != creator1 || title != "port the compiler" || amount != 500000 ||
		snapBps != 0 || status != StatusOpen || winner != zero || napps != 0 {
		t.Fatalf("grant fields wrong: %v %q %d %d %s %v %d", creator, title, amount, snapBps, status, winner, napps)
	}
	if deadline != h+1000 {
		t.Fatalf("deadline = %d, want %d", deadline, h+1000)
	}
	if Description(id) != "a fine description" {
		t.Fatal("description mismatch")
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestCreateRejects(cur realm, t *testing.T) {
	b := begin()

	// Non-EOA and bad envelopes (coinio.Receive guards).
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "direct EOA call", func() {
		CreateGrant(cross(cur), "evil", "d", 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "exactly one coin type", func() {
		CreateGrant(cross(cur), "no coins", "d", 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("foo", 5), chain.NewCoin(Denom, 5)))
	uassert.AbortsContains(t, cur, "exactly one coin type", func() {
		CreateGrant(cross(cur), "mixed", "d", 100, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(chain.Coins{chain.NewCoin(Denom, 0)})
	uassert.AbortsContains(t, cur, "amount must be positive", func() {
		CreateGrant(cross(cur), "zero", "d", 100, MaxFeeBps)
	})

	// Bad titles / descriptions / durations.
	stage := func() {
		testing.SetRealm(testing.NewUserRealm(mallory))
		testing.SetOriginSend(ugnot(100))
	}
	stage()
	uassert.AbortsContains(t, cur, "title must be", func() {
		CreateGrant(cross(cur), "", "d", 100, MaxFeeBps)
	})
	stage()
	uassert.AbortsContains(t, cur, "title may only contain", func() {
		CreateGrant(cross(cur), "[x](y)", "d", 100, MaxFeeBps)
	})
	stage()
	uassert.AbortsContains(t, cur, "description must be", func() {
		CreateGrant(cross(cur), "ok title", "", 100, MaxFeeBps)
	})
	long := ""
	for i := 0; i <= MaxDescLen; i++ {
		long += "x"
	}
	stage()
	uassert.AbortsContains(t, cur, "description must be", func() {
		CreateGrant(cross(cur), "ok title", long, 100, MaxFeeBps)
	})
	stage()
	uassert.AbortsContains(t, cur, "durationBlocks out of range", func() {
		CreateGrant(cross(cur), "ok title", "d", 0, MaxFeeBps)
	})
	stage()
	uassert.AbortsContains(t, cur, "durationBlocks out of range", func() {
		CreateGrant(cross(cur), "ok title", "d", MaxDurationBlocks+1, MaxFeeBps)
	})

	if NumGrants() != 1 || OpenTotal() != b.open {
		t.Fatal("rejected creations mutated state")
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestApplyFlow(cur realm, t *testing.T) {
	b := begin()
	id := int64(1) // creator1's open grant

	testing.SetRealm(testing.NewUserRealm(app1))
	Apply(cross(cur), id, "I will do it well")
	testing.SetRealm(testing.NewUserRealm(app2))
	Apply(cross(cur), id, "I will do it better")

	_, _, _, _, _, _, _, napps := GrantInfo(id)
	if napps != 2 {
		t.Fatalf("numApplicants = %d, want 2", napps)
	}
	pitch, _, ok := ApplicationOf(id, app1)
	if !ok || pitch != "I will do it well" {
		t.Fatalf("ApplicationOf(app1) = %q/%v", pitch, ok)
	}

	// Re-applying replaces the caller's OWN pitch only; count stable.
	testing.SetRealm(testing.NewUserRealm(app1))
	Apply(cross(cur), id, "revised pitch")
	_, _, _, _, _, _, _, napps = GrantInfo(id)
	if napps != 2 {
		t.Fatalf("numApplicants after re-apply = %d, want 2", napps)
	}
	pitch, _, _ = ApplicationOf(id, app1)
	if pitch != "revised pitch" {
		t.Fatal("re-apply did not replace pitch")
	}
	p2, _, _ := ApplicationOf(id, app2)
	if p2 != "I will do it better" {
		t.Fatal("re-apply altered another user's application")
	}

	// Creator cannot apply to their own grant.
	testing.SetRealm(testing.NewUserRealm(creator1))
	uassert.AbortsWithMessage(t, cur, "the creator cannot apply to their own grant", func() {
		Apply(cross(cur), id, "self deal")
	})

	// Pitch bounds and unknown grant.
	testing.SetRealm(testing.NewUserRealm(app1))
	uassert.AbortsContains(t, cur, "pitch must be", func() {
		Apply(cross(cur), id, "")
	})
	longPitch := ""
	for i := 0; i <= MaxPitchLen; i++ {
		longPitch += "p"
	}
	testing.SetRealm(testing.NewUserRealm(app1))
	uassert.AbortsContains(t, cur, "pitch must be", func() {
		Apply(cross(cur), id, longPitch)
	})
	testing.SetRealm(testing.NewUserRealm(app1))
	uassert.AbortsWithMessage(t, cur, "unknown grant id", func() {
		Apply(cross(cur), 999, "ghost")
	})

	appInvariant(t)
	b.conserved(t, 0)
}

func TestApplicationDeadline(cur realm, t *testing.T) {
	b := begin()
	// Short-window grant: applications close after 5 blocks.
	id := createAs(cur, creator2, 40000, "short window", "desc", 5)

	testing.SetRealm(testing.NewUserRealm(app1))
	Apply(cross(cur), id, "in time")

	testing.SkipHeights(5)

	testing.SetRealm(testing.NewUserRealm(app2))
	uassert.AbortsWithMessage(t, cur, "application deadline has passed", func() {
		Apply(cross(cur), id, "too late")
	})
	// Re-application is equally closed after the deadline.
	testing.SetRealm(testing.NewUserRealm(app1))
	uassert.AbortsWithMessage(t, cur, "application deadline has passed", func() {
		Apply(cross(cur), id, "late edit")
	})

	// Selection still works after the deadline (deadline gates
	// applications, not selection).
	testing.SetRealm(testing.NewUserRealm(creator2))
	SelectWinner(cross(cur), id, app1)
	if BalanceOf(app1) != 40000 {
		t.Fatalf("winner credited %d, want 40000 (fee snapshot 0)", BalanceOf(app1))
	}
	testing.SetRealm(testing.NewUserRealm(app1))
	testing.SetOriginCaller(app1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestSelectWinnerAuthAndSnapshot(cur realm, t *testing.T) {
	b := begin()
	// Fee 250 at creation; snapshot must survive an admin drop to 0.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 250)
	id := createAs(cur, creator2, 100000, "snapshot grant", "desc", 1000)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)

	testing.SetRealm(testing.NewUserRealm(app1))
	Apply(cross(cur), id, "pick me")

	// Only the creator selects: applicant, admin, stranger, code realm
	// all rejected — including an applicant trying to select themselves.
	for _, bad := range []address{app1, testAdmin, mallory} {
		testing.SetRealm(testing.NewUserRealm(bad))
		uassert.AbortsWithMessage(t, cur, "only the grant creator may select a winner", func() {
			SelectWinner(cross(cur), id, app1)
		})
	}
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	uassert.AbortsWithMessage(t, cur, "only the grant creator may select a winner", func() {
		SelectWinner(cross(cur), id, app1)
	})

	// The winner must be an applicant: non-applicants (incl. the
	// creator and the realm itself) are rejected.
	for _, notApp := range []address{mallory, creator2, Address()} {
		testing.SetRealm(testing.NewUserRealm(creator2))
		uassert.AbortsWithMessage(t, cur, "winner must be an applicant of this grant", func() {
			SelectWinner(cross(cur), id, notApp)
		})
	}
	if BalanceOf(app1) != 0 || FeesAccrued() != b.fees {
		t.Fatal("failed selections mutated ledger")
	}

	// The real selection: snapshot 250 bps despite current fee 0.
	testing.SetRealm(testing.NewUserRealm(creator2))
	SelectWinner(cross(cur), id, app1)
	if got := BalanceOf(app1); got != 97500 {
		t.Fatalf("winner credited %d, want 97500 (snapshot!)", got)
	}
	if got := FeesAccrued() - b.fees; got != 2500 {
		t.Fatalf("fee accrued %d, want 2500", got)
	}
	_, _, _, _, _, status, winner, _ := GrantInfo(id)
	if status != StatusAwarded || winner != app1 {
		t.Fatalf("grant after award: %s/%v", status, winner)
	}
	appInvariant(t)
	b.conserved(t, 0)

	// Terminal: re-select, cancel, expire, and late applications all fail.
	testing.SetRealm(testing.NewUserRealm(creator2))
	uassert.AbortsWithMessage(t, cur, "grant is not open", func() {
		SelectWinner(cross(cur), id, app1)
	})
	testing.SetRealm(testing.NewUserRealm(creator2))
	uassert.AbortsWithMessage(t, cur, "grant is not open", func() {
		CancelGrant(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "grant is not open", func() {
		ExpireGrant(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(app2))
	uassert.AbortsWithMessage(t, cur, "grant is not open", func() {
		Apply(cross(cur), id, "necro")
	})

	// Winner claims; nobody else can touch that balance.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "nothing to claim", func() {
		ClaimAll(cross(cur))
	})
	before := coinsOf(app1)
	testing.SetRealm(testing.NewUserRealm(app1))
	testing.SetOriginCaller(app1)
	ClaimAll(cross(cur))
	if got := coinsOf(app1) - before; got != 97500 {
		t.Fatalf("winner received %d, want 97500", got)
	}
	// Repeated claim fails.
	testing.SetRealm(testing.NewUserRealm(app1))
	uassert.AbortsWithMessage(t, cur, "nothing to claim", func() {
		ClaimAll(cross(cur))
	})
	appInvariant(t)
	b.conserved(t, 0)
}

func TestCancelRefund(cur realm, t *testing.T) {
	b := begin()
	// Snapshot at max fee: cancellation must still refund FEE-FREE.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), MaxFeeBps)
	id := createAs(cur, creator1, 60000, "doomed grant", "desc", 1000)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "only the grant creator may cancel", func() {
		CancelGrant(cross(cur), id)
	})

	feesBefore := FeesAccrued()
	testing.SetRealm(testing.NewUserRealm(creator1))
	CancelGrant(cross(cur), id)
	if BalanceOf(creator1) != 60000 {
		t.Fatalf("refund = %d, want 60000 fee-free", BalanceOf(creator1))
	}
	if FeesAccrued() != feesBefore {
		t.Fatal("cancellation charged a fee")
	}
	_, _, _, _, _, status, _, _ := GrantInfo(id)
	if status != StatusCancelled {
		t.Fatalf("status = %s", status)
	}
	testing.SetRealm(testing.NewUserRealm(creator1))
	uassert.AbortsWithMessage(t, cur, "grant is not open", func() {
		CancelGrant(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(creator1))
	testing.SetOriginCaller(creator1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestExpirePermissionless(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, creator2, 30000, "abandoned grant", "desc", 3)

	// Not expirable before deadline + grace.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "grant is not expirable yet", func() {
		ExpireGrant(cross(cur), id)
	})
	testing.SkipHeights(3 + ExpiryGraceBlocks - 1)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "grant is not expirable yet", func() {
		ExpireGrant(cross(cur), id)
	})
	testing.SkipHeights(1)

	// ANYONE can expire; the refund goes to the creator, not the caller.
	testing.SetRealm(testing.NewUserRealm(mallory))
	ExpireGrant(cross(cur), id)
	if BalanceOf(mallory) != 0 {
		t.Fatal("expirer stole the refund")
	}
	if BalanceOf(creator2) != 30000 {
		t.Fatalf("creator refund = %d, want 30000", BalanceOf(creator2))
	}
	_, _, _, _, _, status, _, _ := GrantInfo(id)
	if status != StatusExpired {
		t.Fatalf("status = %s", status)
	}
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "grant is not open", func() {
		ExpireGrant(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(creator2))
	testing.SetOriginCaller(creator2)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestClaimInvalidInputs(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "feeledger: amount must be positive", func() {
		Claim(cross(cur), 0)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "feeledger: amount must be positive", func() {
		Claim(cross(cur), -4)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "feeledger: insufficient balance", func() {
		Claim(cross(cur), 1)
	})
	b.conserved(t, 0)
}

func TestFeeAdministrationAuth(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "admin only", func() { SetFeeBps(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "admin only", func() { SetFeeRecipient(cross(cur), mallory) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "admin only", func() { TransferAdmin(cross(cur), mallory) })
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "only the fee recipient may withdraw fees", func() {
		WithdrawFees(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "only the fee recipient may sweep surplus", func() {
		SweepDenom(cross(cur), Denom)
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsContains(t, cur, "fee bps out of range", func() { SetFeeBps(cross(cur), -1) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsContains(t, cur, "fee bps out of range", func() { SetFeeBps(cross(cur), MaxFeeBps+1) })
	var zero address
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsWithMessage(t, cur, "empty fee recipient", func() { SetFeeRecipient(cross(cur), zero) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsWithMessage(t, cur, "empty admin address", func() { TransferAdmin(cross(cur), zero) })
	b.conserved(t, 0)
}

func TestRolesAndFeeWithdrawal(cur realm, t *testing.T) {
	b := begin()
	potCarried := FeesAccrued() // earlier tests accrue fees too
	// Accrue exactly 1000 more: 10000 at 1000 bps.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 1000)
	id := createAs(cur, creator1, 10000, "pot builder", "desc", 1000)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(app1))
	Apply(cross(cur), id, "pitch")
	testing.SetRealm(testing.NewUserRealm(creator1))
	SelectWinner(cross(cur), id, app1)

	// Repoint the recipient: pot follows the role.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeRecipient(cross(cur), app2)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsWithMessage(t, cur, "only the fee recipient may withdraw fees", func() {
		WithdrawFees(cross(cur))
	})
	pot := FeesAccrued()
	if pot != potCarried+1000 {
		t.Fatalf("pot = %d, want %d", pot, potCarried+1000)
	}
	before := coinsOf(app2)
	testing.SetRealm(testing.NewUserRealm(app2))
	testing.SetOriginCaller(app2)
	WithdrawFees(cross(cur))
	if got := coinsOf(app2) - before; got != pot {
		t.Fatalf("recipient received %d, want %d", got, pot)
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeRecipient(cross(cur), testAdmin)

	// Admin handoff round trip.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	TransferAdmin(cross(cur), app2)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsWithMessage(t, cur, "admin only", func() { SetFeeBps(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(app2))
	TransferAdmin(cross(cur), testAdmin)

	// Winner drains.
	testing.SetRealm(testing.NewUserRealm(app1))
	testing.SetOriginCaller(app1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestSweepIsolatedFromEscrowAndForeignDenoms(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, creator2, 25000, "open during sweep", "desc", 1000)
	testing.IssueCoins(Address(), ugnot(4444))
	testing.IssueCoins(Address(), chain.NewCoins(chain.NewCoin("gjunk", 12)))
	b.conserved(t, 4444)
	if Surplus() != 4444 {
		t.Fatalf("Surplus = %d, want 4444", Surplus())
	}

	openBefore, usersBefore := OpenTotal(), UsersTotal()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SweepDenom(cross(cur), Denom)
	if Surplus() != 0 || OpenTotal() != openBefore || UsersTotal() != usersBefore {
		t.Fatal("sweep touched escrow or balances")
	}
	jBefore := banker.NewReadonlyBanker().GetCoin(testAdmin, "gjunk")
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SweepDenom(cross(cur), "gjunk")
	if banker.NewReadonlyBanker().GetCoin(testAdmin, "gjunk")-jBefore != 12 {
		t.Fatal("foreign denom not swept")
	}
	b.conserved(t, 0)

	// Cleanup.
	testing.SetRealm(testing.NewUserRealm(creator2))
	CancelGrant(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(creator2))
	testing.SetOriginCaller(creator2)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestSelectOverflowLeavesGrantOpen(cur realm, t *testing.T) {
	// Ledger saturation: a failed award leaves the grant Open and the
	// state recoverable via claim-down (envelope-staged, no bank mint —
	// same technique validated on the bounties suite).
	const maxInt64 = int64(1<<63 - 1)
	b := snap()
	fMax := testutils.TestAddress("gfunderMax")
	hMax := testutils.TestAddress("ghunterMax")
	hRec := testutils.TestAddress("ghunterRec")

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)

	openCarried := OpenTotal()
	big := maxInt64 - Liabilities() - 50
	testing.SetRealm(testing.NewUserRealm(fMax))
	testing.SetOriginCaller(fMax)
	testing.SetOriginSend(ugnot(big))
	id1 := CreateGrant(cross(cur), "huge grant", "d", 1000, MaxFeeBps)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hMax))
	Apply(cross(cur), id1, "p")
	testing.SetRealm(testing.NewUserRealm(fMax))
	SelectWinner(cross(cur), id1, hMax)
	appInvariant(t)

	testing.SetRealm(testing.NewUserRealm(fMax))
	testing.SetOriginCaller(fMax)
	testing.SetOriginSend(ugnot(openCarried + 100))
	id2 := CreateGrant(cross(cur), "small grant", "d", 1000, MaxFeeBps)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hMax))
	Apply(cross(cur), id2, "p")
	testing.SetRealm(testing.NewUserRealm(hRec))
	Apply(cross(cur), id2, "p2")

	openBefore := OpenTotal()
	testing.SetRealm(testing.NewUserRealm(fMax))
	uassert.AbortsWithMessage(t, cur, "feeledger: int64 overflow", func() {
		SelectWinner(cross(cur), id2, hMax)
	})
	if _, _, _, _, _, status, _, _ := GrantInfo(id2); status != StatusOpen {
		t.Fatalf("status = %s, want open after failed select", status)
	}
	if OpenTotal() != openBefore {
		t.Fatal("failed select mutated openTotal")
	}
	// Cancel hits the same joint check in this saturated state.
	testing.SetRealm(testing.NewUserRealm(fMax))
	uassert.AbortsWithMessage(t, cur, "feeledger: int64 overflow", func() {
		CancelGrant(cross(cur), id2)
	})
	appInvariant(t)

	// Recovery: winner claims down, then a fresh applicant wins.
	testing.IssueCoins(Address(), ugnot(big))
	testing.SetRealm(testing.NewUserRealm(hMax))
	testing.SetOriginCaller(hMax)
	ClaimAll(cross(cur))
	testing.SetRealm(testing.NewUserRealm(fMax))
	SelectWinner(cross(cur), id2, hRec)
	testing.IssueCoins(Address(), ugnot(openCarried+100))
	testing.SetRealm(testing.NewUserRealm(hRec))
	testing.SetOriginCaller(hRec)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestCreateEscrowOverflow(cur realm, t *testing.T) {
	const maxInt64 = int64(1<<63 - 1)
	b := snap()
	fBig := testutils.TestAddress("gfunderBig")

	big := maxInt64 - OpenTotal() - 10
	testing.SetRealm(testing.NewUserRealm(fBig))
	testing.SetOriginCaller(fBig)
	testing.SetOriginSend(ugnot(big))
	id := CreateGrant(cross(cur), "fills escrow", "d", 1000, MaxFeeBps)
	testing.SetOriginSend(nil)
	appInvariant(t)

	testing.SetRealm(testing.NewUserRealm(fBig))
	testing.SetOriginSend(ugnot(100))
	numBefore := NumGrants()
	uassert.AbortsWithMessage(t, cur, "open escrow overflow", func() {
		CreateGrant(cross(cur), "one too many", "d", 1000, MaxFeeBps)
	})
	if NumGrants() != numBefore {
		t.Fatal("failed create mutated state")
	}
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(fBig))
	CancelGrant(cross(cur), id)
	testing.IssueCoins(Address(), ugnot(big))
	testing.SetRealm(testing.NewUserRealm(fBig))
	testing.SetOriginCaller(fBig)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestRealmCallersCanApplyAndWin(cur realm, t *testing.T) {
	b := begin()
	// A code realm applies under its own address, wins, and claims
	// under its own key — cross-realm identity is consistent end to end.
	realmAddr := chain.PackageAddress("gno.land/r/demo/attacker")
	id := createAs(cur, creator1, 8000, "realm friendly", "desc", 1000)

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	Apply(cross(cur), id, "realm pitch")

	testing.SetRealm(testing.NewUserRealm(creator1))
	SelectWinner(cross(cur), id, realmAddr)
	if BalanceOf(realmAddr) != 8000 {
		t.Fatalf("realm winner balance = %d", BalanceOf(realmAddr))
	}
	before := coinsOf(realmAddr)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	ClaimAll(cross(cur))
	if coinsOf(realmAddr)-before != 8000 {
		t.Fatal("realm winner claim failed")
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestAdversarialInterleaving(cur realm, t *testing.T) {
	b := begin()
	// Two grants, fee flips, competing applicants, cancel + award +
	// expiry interleaved; both invariants at every step.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 500)
	idA := createAs(cur, creator1, 20000, "grant A", "d", 4) // snapshot 500
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)
	idB := createAs(cur, creator2, 10000, "grant B", "d", 1000) // snapshot 0
	appInvariant(t)
	b.conserved(t, 0)

	testing.SetRealm(testing.NewUserRealm(app1))
	Apply(cross(cur), idA, "a1 on A")
	testing.SetRealm(testing.NewUserRealm(app2))
	Apply(cross(cur), idA, "a2 on A")
	testing.SetRealm(testing.NewUserRealm(app1))
	Apply(cross(cur), idB, "a1 on B")

	// A's snapshot (500 bps) survives the drop: fee 1000 on 20000.
	testing.SetRealm(testing.NewUserRealm(creator1))
	SelectWinner(cross(cur), idA, app2)
	if BalanceOf(app2) != 19000 {
		t.Fatalf("app2 = %d, want 19000", BalanceOf(app2))
	}
	b.conserved(t, 0)

	// B cancelled fee-free while A's winner claims.
	testing.SetRealm(testing.NewUserRealm(app2))
	testing.SetOriginCaller(app2)
	Claim(cross(cur), 9000)
	testing.SetRealm(testing.NewUserRealm(creator2))
	CancelGrant(cross(cur), idB)
	b.conserved(t, 0)

	pot := FeesAccrued()
	if pot != 1000 {
		t.Fatalf("pot = %d, want 1000", pot)
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	WithdrawFees(cross(cur))
	testing.SetRealm(testing.NewUserRealm(app2))
	testing.SetOriginCaller(app2)
	ClaimAll(cross(cur))
	testing.SetRealm(testing.NewUserRealm(creator2))
	testing.SetOriginCaller(creator2)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestRenderSanitizesDescriptions(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, creator1, 1000, "render probe", "evil [link](http://x) and _emph_ and `code`", 1000)
	out := Render(itoa(id))
	if contains(out, "[link](http://x)") {
		t.Fatalf("raw markdown link leaked into Render:\n%s", out)
	}
	if !contains(out, "link") {
		t.Fatal("description content missing entirely")
	}
	home := Render("")
	if !contains(home, "conservation: OK") || !contains(home, "render probe") {
		t.Fatalf("home render missing sections:\n%s", home)
	}
	if !contains(Render("notanumber"), "invalid grant id") {
		t.Fatal("bad path not handled")
	}
	if !contains(Render("424242"), "unknown grant id") {
		t.Fatal("unknown id not handled")
	}
	// Cleanup.
	testing.SetRealm(testing.NewUserRealm(creator1))
	CancelGrant(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(creator1))
	testing.SetOriginCaller(creator1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestCreationFeeCeilingRegression(cur realm, t *testing.T) {
	// Audit Y1: a fee raise sequenced ahead of CreateGrant must be
	// rejected when it exceeds the ceiling the creator signed for.
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 1000) // the front-run

	testing.SetRealm(testing.NewUserRealm(creator1))
	testing.SetOriginSend(ugnot(5000))
	uassert.AbortsContains(t, cur, "exceeds the caller's maximum", func() {
		CreateGrant(cross(cur), "ceiling test", "d", 100, 250)
	})

	// At or below the ceiling it proceeds, snapshotting the live fee.
	testing.SetRealm(testing.NewUserRealm(creator1))
	testing.SetOriginCaller(creator1)
	testing.SetOriginSend(ugnot(5000))
	testing.IssueCoins(Address(), ugnot(5000))
	id := CreateGrant(cross(cur), "ceiling ok", "d", 100, 1000)
	testing.SetOriginSend(nil)
	if _, _, _, snap, _, _, _, _ := GrantInfo(id); snap != 1000 {
		t.Fatalf("snapshot = %d, want 1000", snap)
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(creator1))
	CancelGrant(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(creator1))
	testing.SetOriginCaller(creator1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestTerminalStateMatrix(cur realm, t *testing.T) {
	// Audit gaps 1+3+7: every transition rejected on every terminal
	// state; zero-address winner fails closed; ApplicationOf ok=false.
	b := begin()

	// Cancelled grant: select / expire / apply all rejected.
	idC := createAs(cur, creator1, 3000, "to cancel", "d", 1000)
	testing.SetRealm(testing.NewUserRealm(app1))
	Apply(cross(cur), idC, "p")
	testing.SetRealm(testing.NewUserRealm(creator1))
	CancelGrant(cross(cur), idC)
	testing.SetRealm(testing.NewUserRealm(creator1))
	uassert.AbortsWithMessage(t, cur, "grant is not open", func() {
		SelectWinner(cross(cur), idC, app1)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "grant is not open", func() {
		ExpireGrant(cross(cur), idC)
	})
	testing.SetRealm(testing.NewUserRealm(app2))
	uassert.AbortsWithMessage(t, cur, "grant is not open", func() {
		Apply(cross(cur), idC, "necro")
	})

	// Expired grant: select rejected afterwards.
	idE := createAs(cur, creator2, 2000, "to expire", "d", 1)
	testing.SetRealm(testing.NewUserRealm(app1))
	// deadline is height+1: apply window is only the current block.
	Apply(cross(cur), idE, "quick")
	testing.SkipHeights(1 + ExpiryGraceBlocks)
	testing.SetRealm(testing.NewUserRealm(mallory))
	ExpireGrant(cross(cur), idE)
	testing.SetRealm(testing.NewUserRealm(creator2))
	uassert.AbortsWithMessage(t, cur, "grant is not open", func() {
		SelectWinner(cross(cur), idE, app1)
	})

	// Zero-address winner on a live grant fails closed.
	idZ := createAs(cur, creator1, 1500, "zero winner", "d", 1000)
	var zero address
	testing.SetRealm(testing.NewUserRealm(creator1))
	uassert.AbortsWithMessage(t, cur, "winner must be an applicant of this grant", func() {
		SelectWinner(cross(cur), idZ, zero)
	})

	// ApplicationOf ok=false for a never-applicant.
	if _, _, ok := ApplicationOf(idZ, mallory); ok {
		t.Fatal("ApplicationOf reported a phantom application")
	}

	// Cleanup.
	testing.SetRealm(testing.NewUserRealm(creator1))
	CancelGrant(cross(cur), idZ)
	for _, who := range []address{creator1, creator2} {
		testing.SetRealm(testing.NewUserRealm(who))
		testing.SetOriginCaller(who)
		ClaimAll(cross(cur))
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestSelectStillWorksPostGrace(cur realm, t *testing.T) {
	// Audit gap 2: after deadline+grace a grant is BOTH award-able and
	// expire-able; whichever lands first wins. Pin the select side.
	b := begin()
	id := createAs(cur, creator1, 4000, "late selection", "d", 2)
	testing.SetRealm(testing.NewUserRealm(app1))
	Apply(cross(cur), id, "p")
	testing.SkipHeights(2 + ExpiryGraceBlocks + 5)

	testing.SetRealm(testing.NewUserRealm(creator1))
	SelectWinner(cross(cur), id, app1)
	if BalanceOf(app1) == 0 {
		t.Fatal("late selection did not credit the winner")
	}
	// The expirer now loses cleanly.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "grant is not open", func() {
		ExpireGrant(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(app1))
	testing.SetOriginCaller(app1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestAcceptSideBoundaries(cur realm, t *testing.T) {
	// Audit gap 4: exact-boundary inputs are ACCEPTED.
	b := begin()
	title80 := ""
	for i := 0; i < MaxTitleLen; i++ {
		title80 += "t"
	}
	desc2000 := ""
	for i := 0; i < MaxDescLen; i++ {
		desc2000 += "d"
	}
	id := createAs(cur, creator2, 700, title80, desc2000, MaxDurationBlocks)
	_, title, _, _, _, _, _, _ := GrantInfo(id)
	if len(title) != MaxTitleLen || len(Description(id)) != MaxDescLen {
		t.Fatal("boundary title/description not stored intact")
	}

	// Apply at exactly deadline-1 (the last legal block).
	id2 := createAs(cur, creator1, 800, "last block apply", "d", 3)
	testing.SkipHeights(2) // height == deadline-1
	pitch1000 := ""
	for i := 0; i < MaxPitchLen; i++ {
		pitch1000 += "p"
	}
	testing.SetRealm(testing.NewUserRealm(app2))
	Apply(cross(cur), id2, pitch1000)
	p, _, ok := ApplicationOf(id2, app2)
	if !ok || len(p) != MaxPitchLen {
		t.Fatal("boundary pitch not stored")
	}

	// Cleanup both.
	for _, c := range []struct {
		who address
		id  int64
	}{{creator2, id}, {creator1, id2}} {
		testing.SetRealm(testing.NewUserRealm(c.who))
		CancelGrant(cross(cur), c.id)
		testing.SetRealm(testing.NewUserRealm(c.who))
		testing.SetOriginCaller(c.who)
		ClaimAll(cross(cur))
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestZeroPotAndZeroSurplus(cur realm, t *testing.T) {
	b := begin()
	if FeesAccrued() != 0 {
		t.Fatal("ordering: pot not empty entering this test")
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsWithMessage(t, cur, "no fees accrued", func() {
		WithdrawFees(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsContains(t, cur, "no surplus to sweep", func() {
		SweepDenom(cross(cur), Denom)
	})
	b.conserved(t, 0)
}

func TestRenderPaginationAndAwardDetail(cur realm, t *testing.T) {
	// Audit gap 5: >20 grants caps the home list; awarded detail shows
	// the winner; hostile description shapes stay inert.
	b := begin()
	id := createAs(cur, creator1, 900,
		"awarded detail", "# heading\n> quote\n<gno-form exec=\"Claim\">", 1000)
	testing.SetRealm(testing.NewUserRealm(app1))
	Apply(cross(cur), id, "p")
	testing.SetRealm(testing.NewUserRealm(creator1))
	SelectWinner(cross(cur), id, app1)
	detail := Render(itoa(id))
	if !contains(detail, "winner: "+app1.String()) {
		t.Fatalf("awarded detail missing winner:\n%s", detail)
	}
	if contains(detail, "\n# heading") || contains(detail, "\n> quote") || contains(detail, "<gno-form") {
		t.Fatalf("hostile description escaped sanitization:\n%s", detail)
	}
	testing.SetRealm(testing.NewUserRealm(app1))
	testing.SetOriginCaller(app1)
	ClaimAll(cross(cur))

	for i := int64(0); i < 21; i++ {
		createAs(cur, creator2, 1, "dust grant "+itoa(i), "d", 1000)
	}
	if n := countOccur(Render(""), "- [#"); n != 20 {
		t.Fatalf("home list shows %d rows, want 20", n)
	}
	// The 21 dust grants stay open: ΔG == ΔH == 21, everything else 0.
	appInvariant(t)
	b.conserved(t, 0)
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

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

// TestNonPayableEntrypointsRejectStraySend pins the audit 2026-11-04 Y3
// repair: an EOA attaching -send to a non-payable entrypoint used to
// lose those coins into sweepable surplus belonging to the fee
// recipient -- silently converting a user's coins into protocol
// revenue. The sibling realm (bounty_panel) names exactly that harm as
// its reason for guarding; grants lacked the guard.
func TestNonPayableEntrypointsRejectStraySend(cur realm, t *testing.T) {
	funder := testutils.TestAddress("y3-funder")
	applicant := testutils.TestAddress("y3-applicant")
	id := createAs(cur, funder, 2_000_000, "y3 guard", "d", 1_000)

	testing.SetRealm(testing.NewUserRealm(applicant))
	testing.SetOriginCaller(applicant)
	testing.SetOriginSend(ugnot(777))
	uassert.AbortsContains(t, cur, "does not accept coins", func() {
		Apply(cross(cur), id, "pitch")
	})
	testing.SetOriginSend(nil)

	// And the admin surface, with the funder's own key on its entrypoint.
	testing.SetRealm(testing.NewUserRealm(funder))
	testing.SetOriginCaller(funder)
	testing.SetOriginSend(ugnot(5))
	uassert.AbortsContains(t, cur, "does not accept coins", func() {
		CancelGrant(cross(cur), id)
	})
	testing.SetOriginSend(nil)
}

// TestIndexLinksDeriveFromTheRealmPath pins the audit 2026-11-04 Y1
// repair: the home-page grant links were built from a bare namespace
// string literal that nothing compile-checked or tested -- a blind
// substitution miss would render links to a realm that does not exist
// while every fidelity obligation still reported FAITHFUL. The links
// now derive from the realm's own PkgPath, captured at init, and this
// test asserts the DERIVATION (anchor present, built from realmLink,
// realmLink built from the live PkgPath) rather than a magnitude.
func TestIndexLinksDeriveFromTheRealmPath(cur realm, t *testing.T) {
	funder := testutils.TestAddress("link-funder")
	id := createAs(cur, funder, 2_000_000, "linkpin", "d", 1_000)

	if realmLink == "" || !strings.HasPrefix(realmLink, "/r/") ||
		!strings.HasSuffix(realmLink, "/grants") {
		t.Fatalf("realmLink not derived from PkgPath: %q", realmLink)
	}
	page := Render("")
	want := "(" + realmLink + ":" + itoa(id) + ")"
	if !strings.Contains(page, want) {
		t.Fatalf("index page lacks the PkgPath-derived link %q", want)
	}
}

// The grace is an operator decision for this mainnet deployment (audit
// 2026-10-25 Y4 / 2026-11 Y2): about 7 days, and never the testnet-sized
// 100 blocks it replaced. Pinned by value because the value IS the decision.
func TestExpiryGraceIsTheMainnetReviewWindow(t *testing.T) {
	if ExpiryGraceBlocks != 155_000 {
		t.Fatalf("ExpiryGraceBlocks = %d, want the operator's 155,000", ExpiryGraceBlocks)
	}
}
