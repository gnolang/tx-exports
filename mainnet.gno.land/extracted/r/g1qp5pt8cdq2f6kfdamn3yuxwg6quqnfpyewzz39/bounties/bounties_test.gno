package bounties

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	testAdmin = testutils.TestAddress("bountyadmin")
	funder1   = testutils.TestAddress("funder1")
	funder2   = testutils.TestAddress("funder2")
	hunter1   = testutils.TestAddress("hunter1")
	hunter2   = testutils.TestAddress("hunter2")
	mallory   = testutils.TestAddress("mallory")
)

// Harness: init runs with empty origin context, so seed deploy captures
// directly. Banker state resets per test while realm globals persist,
// so the composed invariant is asserted in delta form after re-seeding
// carried liabilities (same approach validated on the vault, and
// against pearl-1 live behavior).
func init() {
	admin = testAdmin
	feeRecipient = testAdmin
	self = chain.PackageAddress("gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/bounties")
}

type baseline struct {
	held, open, users, fees int64
}

func begin() baseline {
	liab := Liabilities()
	if liab > 0 {
		testing.IssueCoins(Address(), ugnot(liab))
	}
	return baseline{held: Held(), open: OpenTotal(), users: UsersTotal(), fees: FeesAccrued()}
}

// snap is begin() without re-seeding carried liabilities. Used by the
// int64-saturation tests, which mint near-MaxInt64 into the fresh
// per-test bank: seeding the carried liabilities on top would overflow
// the native test bank itself. Claims in those tests are covered by
// the coins their own createAs calls mint.
func snap() baseline {
	return baseline{held: Held(), open: OpenTotal(), users: UsersTotal(), fees: FeesAccrued()}
}

// conserved asserts the COMPOSED invariant in delta form:
// ΔH == ΔB + ΔU + ΔF + extraSurplus.
func (b baseline) conserved(t *testing.T, extraSurplus int64) {
	t.Helper()
	dH := Held() - b.held
	dB := OpenTotal() - b.open
	dU := UsersTotal() - b.users
	dF := FeesAccrued() - b.fees
	if dH != dB+dU+dF+extraSurplus {
		t.Fatalf("composed conservation violated: ΔH=%d ΔB=%d ΔU=%d ΔF=%d ΔS=%d",
			dH, dB, dU, dF, extraSurplus)
	}
	if Liabilities() != OpenTotal()+UsersTotal()+FeesAccrued() {
		t.Fatalf("Liabilities() = %d, want B+U+F = %d",
			Liabilities(), OpenTotal()+UsersTotal()+FeesAccrued())
	}
}

// openSum recomputes Σ amount over Open bounties from records — the
// application invariant A: openTotal must equal this at all times.
func openSum() int64 {
	sum := int64(0)
	for id := int64(1); id <= NumBounties(); id++ {
		_, _, amount, _, status, _ := BountyInfo(id)
		if status == StatusOpen {
			sum += amount
		}
	}
	return sum
}

func appInvariant(t *testing.T) {
	t.Helper()
	if got := openSum(); got != OpenTotal() {
		t.Fatalf("app invariant violated: openTotal=%d, Σ open amounts=%d", OpenTotal(), got)
	}
}

func coinsOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

func ugnot(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(Denom, n))
}

// createAs performs a chain-faithful funded CreateBounty and returns
// the bounty id. Must be called from the test function's frame.
func createAs(cur realm, from address, n int64, title string) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(ugnot(n))
	testing.IssueCoins(Address(), ugnot(n))
	id := CreateBounty(cross(cur), title, MaxFeeBps)
	testing.SetOriginSend(nil)
	// A real chain never carries one message's envelope into the next
	// (the Y3 stray-send guard would otherwise abort the next call).
	testing.SetOriginSend(nil)
	return id
}

func TestInitialConfig(t *testing.T) {
	if Admin() != testAdmin || FeeRecipient() != testAdmin {
		t.Fatal("seeded admin/recipient mismatch")
	}
	if FeeBps() != 0 || NumBounties() != 0 || OpenTotal() != 0 {
		t.Fatal("initial state not zero")
	}
	var zero address
	if Address() == zero {
		t.Fatal("realm address is zero")
	}
}

func TestCreateBounty(cur realm, t *testing.T) {
	b := begin()
	id := createAs(cur, funder1, 100000, "fix the parser")
	if id != 1 {
		t.Fatalf("first id = %d, want 1", id)
	}
	funder, title, amount, snapBps, status, winner := BountyInfo(id)
	var zero address
	if funder != funder1 || title != "fix the parser" || amount != 100000 ||
		snapBps != 0 || status != StatusOpen || winner != zero {
		t.Fatalf("bounty fields wrong: %v %q %d %d %s %v", funder, title, amount, snapBps, status, winner)
	}
	if OpenTotal() != b.open+100000 {
		t.Fatalf("OpenTotal = %d", OpenTotal())
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestCreateRejectsNonEOAAndBadCoins(cur realm, t *testing.T) {
	b := begin()

	// Realm caller (code realm) rejected; MsgRun likewise excluded by
	// the IsUserCall guard (validated live on pearl-1 for the vault).
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "direct EOA call", func() {
		CreateBounty(cross(cur), "evil", MaxFeeBps)
	})

	// Bad envelopes.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "exactly one coin type", func() {
		CreateBounty(cross(cur), "no coins", MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("foo", 5), chain.NewCoin(Denom, 10)))
	uassert.AbortsContains(t, cur, "exactly one coin type", func() {
		CreateBounty(cross(cur), "mixed coins", MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(chain.Coins{chain.NewCoin(Denom, 0)})
	uassert.AbortsContains(t, cur, "must be positive", func() {
		CreateBounty(cross(cur), "zero", MaxFeeBps)
	})

	// Bad titles.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "title must be", func() {
		CreateBounty(cross(cur), "", MaxFeeBps)
	})
	long := ""
	for i := 0; i < 81; i++ {
		long += "x"
	}
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "title must be", func() {
		CreateBounty(cross(cur), long, MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "title may only contain", func() {
		CreateBounty(cross(cur), "[link](x)", MaxFeeBps)
	})

	if NumBounties() != 1 || OpenTotal() != b.open {
		t.Fatal("rejected creations mutated state")
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestAwardFlowWithFee(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 250) // 2.5%

	id := createAs(cur, funder2, 100000, "write docs")
	if _, _, _, snap, _, _ := BountyInfo(id); snap != 250 {
		t.Fatalf("fee snapshot = %d, want 250", snap)
	}
	b.conserved(t, 0)

	// Unauthorized award attempts: non-funder EOA, admin, code realm.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "only the bounty funder may award", func() {
		Award(cross(cur), id, mallory)
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsWithMessage(t, cur, "only the bounty funder may award", func() {
		Award(cross(cur), id, mallory)
	})
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	uassert.AbortsWithMessage(t, cur, "only the bounty funder may award", func() {
		Award(cross(cur), id, mallory)
	})

	// Zero winner rejected.
	var zero address
	testing.SetRealm(testing.NewUserRealm(funder2))
	uassert.AbortsWithMessage(t, cur, "empty winner address", func() {
		Award(cross(cur), id, zero)
	})

	// The realm's own address is rejected: it could never claim, so the
	// credit would be permanently dead liability (audit G9).
	testing.SetRealm(testing.NewUserRealm(funder2))
	uassert.AbortsWithMessage(t, cur, "winner cannot be the realm itself", func() {
		Award(cross(cur), id, Address())
	})

	// Unknown id rejected.
	testing.SetRealm(testing.NewUserRealm(funder2))
	uassert.AbortsWithMessage(t, cur, "unknown bounty id", func() {
		Award(cross(cur), 999, hunter1)
	})

	if BalanceOf(hunter1) != 0 || FeesAccrued() != b.fees {
		t.Fatal("failed awards mutated ledger")
	}

	// The real award: 100000 at 250 bps -> fee 2500, credited 97500.
	testing.SetRealm(testing.NewUserRealm(funder2))
	Award(cross(cur), id, hunter1)
	if got := BalanceOf(hunter1); got != 97500 {
		t.Fatalf("BalanceOf(hunter1) = %d, want 97500", got)
	}
	if got := FeesAccrued() - b.fees; got != 2500 {
		t.Fatalf("fee accrued = %d, want 2500", got)
	}
	_, _, _, _, status, winner := BountyInfo(id)
	if status != StatusAwarded || winner != hunter1 {
		t.Fatalf("bounty after award: %s/%v", status, winner)
	}
	appInvariant(t)
	b.conserved(t, 0)

	// Terminal: double award, award-after-award, cancel-after-award.
	testing.SetRealm(testing.NewUserRealm(funder2))
	uassert.AbortsWithMessage(t, cur, "bounty is not open", func() {
		Award(cross(cur), id, hunter2)
	})
	testing.SetRealm(testing.NewUserRealm(funder2))
	uassert.AbortsWithMessage(t, cur, "bounty is not open", func() {
		Cancel(cross(cur), id)
	})
	if BalanceOf(hunter1) != 97500 || BalanceOf(hunter2) != 0 {
		t.Fatal("terminal-state attacks changed balances")
	}
	appInvariant(t)
	b.conserved(t, 0)

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)
}

func TestCancelRefundsWithoutFee(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 1000) // max fee — must NOT apply to refunds

	id := createAs(cur, funder1, 50000, "cancelled work")

	// Only the funder cancels.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "only the bounty funder may cancel", func() {
		Cancel(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(funder1))
	Cancel(cross(cur), id)
	if got := BalanceOf(funder1); got != 50000 {
		t.Fatalf("refund = %d, want 50000 (fee-free)", got)
	}
	if FeesAccrued() != b.fees {
		t.Fatal("cancel charged a fee")
	}
	_, _, _, _, status, _ := BountyInfo(id)
	if status != StatusCancelled {
		t.Fatalf("status = %s", status)
	}
	appInvariant(t)
	b.conserved(t, 0)

	// Terminal: cannot re-cancel or award after cancel.
	testing.SetRealm(testing.NewUserRealm(funder1))
	uassert.AbortsWithMessage(t, cur, "bounty is not open", func() {
		Cancel(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(funder1))
	uassert.AbortsWithMessage(t, cur, "bounty is not open", func() {
		Award(cross(cur), id, hunter1)
	})

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)
	appInvariant(t)
	b.conserved(t, 0)
}

func TestClaims(cur realm, t *testing.T) {
	b := begin()
	// hunter1 has 97500 from the award; funder1 has 50000 refund.
	h1Before := coinsOf(hunter1)

	testing.SetRealm(testing.NewUserRealm(hunter1))
	testing.SetOriginCaller(hunter1)
	testing.SetOriginSend(nil)
	Claim(cross(cur), 40000)
	if got := coinsOf(hunter1) - h1Before; got != 40000 {
		t.Fatalf("hunter1 received %d, want 40000", got)
	}
	if BalanceOf(hunter1) != 57500 {
		t.Fatalf("BalanceOf(hunter1) = %d", BalanceOf(hunter1))
	}
	b.conserved(t, 0)

	testing.SetRealm(testing.NewUserRealm(hunter1))
	ClaimAll(cross(cur))
	if got := coinsOf(hunter1) - h1Before; got != 97500 {
		t.Fatalf("hunter1 total received %d, want 97500", got)
	}
	b.conserved(t, 0)

	// Repeated / invalid claims.
	testing.SetRealm(testing.NewUserRealm(hunter1))
	uassert.AbortsWithMessage(t, cur, "nothing to claim", func() {
		ClaimAll(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(hunter1))
	uassert.AbortsWithMessage(t, cur, "feeledger: insufficient balance", func() {
		Claim(cross(cur), 1)
	})
	testing.SetRealm(testing.NewUserRealm(hunter2))
	uassert.AbortsWithMessage(t, cur, "feeledger: insufficient balance", func() {
		Claim(cross(cur), 1)
	})
	testing.SetRealm(testing.NewUserRealm(funder1))
	uassert.AbortsWithMessage(t, cur, "feeledger: amount must be positive", func() {
		Claim(cross(cur), 0)
	})
	testing.SetRealm(testing.NewUserRealm(funder1))
	uassert.AbortsWithMessage(t, cur, "feeledger: amount must be positive", func() {
		Claim(cross(cur), -7)
	})

	// funder1 collects the refund.
	f1Before := coinsOf(funder1)
	testing.SetRealm(testing.NewUserRealm(funder1))
	testing.SetOriginCaller(funder1)
	ClaimAll(cross(cur))
	if got := coinsOf(funder1) - f1Before; got != 50000 {
		t.Fatalf("funder1 refund received %d, want 50000", got)
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestFeeWithdrawalAndAdminAuth(cur realm, t *testing.T) {
	b := begin()
	if FeesAccrued() == 0 {
		t.Fatal("ordering broken: no fees accrued")
	}

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "only the fee recipient may withdraw fees", func() {
		WithdrawFees(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "admin only", func() {
		SetFeeBps(cross(cur), 1)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "admin only", func() {
		SetFeeRecipient(cross(cur), mallory)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "admin only", func() {
		TransferAdmin(cross(cur), mallory)
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsContains(t, cur, "fee bps out of range", func() {
		SetFeeBps(cross(cur), MaxFeeBps+1)
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsContains(t, cur, "fee bps out of range", func() {
		SetFeeBps(cross(cur), -1)
	})

	pot := FeesAccrued()
	before := coinsOf(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	WithdrawFees(cross(cur))
	if got := coinsOf(testAdmin) - before; got != pot {
		t.Fatalf("recipient received %d, want %d", got, pot)
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsWithMessage(t, cur, "no fees accrued", func() {
		WithdrawFees(cross(cur))
	})
	b.conserved(t, 0)
}

func TestSweepDenomIsolatedFromEscrow(cur realm, t *testing.T) {
	b := begin()
	// A live open bounty plus forced surplus: sweep must take ONLY the
	// surplus, never escrow or ledger liabilities.
	id := createAs(cur, funder2, 30000, "still open while sweeping")
	testing.IssueCoins(Address(), ugnot(7777))
	b.conserved(t, 7777)
	if Surplus() != 7777 {
		t.Fatalf("Surplus = %d, want 7777", Surplus())
	}

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "only the fee recipient may sweep surplus", func() {
		SweepDenom(cross(cur), Denom)
	})

	openBefore, usersBefore := OpenTotal(), UsersTotal()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SweepDenom(cross(cur), Denom)
	if Surplus() != 0 {
		t.Fatalf("Surplus after sweep = %d", Surplus())
	}
	if OpenTotal() != openBefore || UsersTotal() != usersBefore {
		t.Fatal("sweep touched escrow or claimable balances")
	}
	b.conserved(t, 0)

	// Clean up: cancel the bounty, funder reclaims.
	testing.SetRealm(testing.NewUserRealm(funder2))
	Cancel(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(funder2))
	testing.SetOriginCaller(funder2)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestAdversarialInterleaving(cur realm, t *testing.T) {
	// Multiple users, fee changes mid-flight, awards/cancels/claims
	// interleaved; both invariants checked at every step.
	b := begin()

	idA := createAs(cur, funder1, 10000, "task A")
	appInvariant(t)
	b.conserved(t, 0)

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 1000)

	idB := createAs(cur, funder2, 20000, "task B")
	appInvariant(t)
	b.conserved(t, 0)

	// Task A was created while the fee was 0; the admin raised it to
	// 1000 afterwards. The SNAPSHOT protects the committed bounty
	// (audit Y1 regression): hunter2 receives the FULL amount.
	testing.SetRealm(testing.NewUserRealm(funder1))
	Award(cross(cur), idA, hunter2)
	if BalanceOf(hunter2) != 10000 {
		t.Fatalf("hunter2 = %d, want 10000 (fee snapshot front-run!)", BalanceOf(hunter2))
	}
	appInvariant(t)
	b.conserved(t, 0)

	// Task B was created while the fee was 1000; dropping the fee to 0
	// afterwards must NOT retroactively waive B's snapshotted fee.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(funder2))
	Award(cross(cur), idB, hunter2)
	if BalanceOf(hunter2) != 10000+18000 {
		t.Fatalf("hunter2 = %d, want 28000 (B pays its 10%% snapshot)", BalanceOf(hunter2))
	}
	appInvariant(t)
	b.conserved(t, 0)

	// hunter2 claims mid-stream; fees withdrawn; a third bounty opens
	// and is cancelled.
	testing.SetRealm(testing.NewUserRealm(hunter2))
	testing.SetOriginCaller(hunter2)
	Claim(cross(cur), 15000)
	b.conserved(t, 0)

	pot := FeesAccrued()
	if pot != 2000 {
		t.Fatalf("pot = %d, want exactly 2000 from task B's snapshot", pot)
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	WithdrawFees(cross(cur))
	b.conserved(t, 0)

	idC := createAs(cur, funder1, 5000, "task C")
	testing.SetRealm(testing.NewUserRealm(funder1))
	Cancel(cross(cur), idC)
	testing.SetRealm(testing.NewUserRealm(hunter2))
	testing.SetOriginCaller(hunter2)
	ClaimAll(cross(cur))
	testing.SetRealm(testing.NewUserRealm(funder1))
	testing.SetOriginCaller(funder1)
	ClaimAll(cross(cur))
	if BalanceOf(hunter2) != 0 || BalanceOf(funder1) != 0 {
		t.Fatal("balances not drained")
	}
	appInvariant(t)
	b.conserved(t, 0)
}

func TestRealmCallerCannotClaimOrForge(cur realm, t *testing.T) {
	b := begin()
	// A code realm has its own empty account; it cannot reach anyone
	// else's balance or bounty rights.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	uassert.AbortsWithMessage(t, cur, "nothing to claim", func() {
		ClaimAll(cross(cur))
	})
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	uassert.AbortsWithMessage(t, cur, "unknown bounty id", func() {
		Award(cross(cur), 999999, mallory)
	})
	b.conserved(t, 0)
}

func TestFeeSnapshotRegression(cur realm, t *testing.T) {
	// Audit Y1: the admin must not be able to front-run a committed
	// bounty with a fee raise.
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)
	id := createAs(cur, funder1, 10000, "snapshot test")
	if _, _, _, snap, _, _ := BountyInfo(id); snap != 0 {
		t.Fatalf("snapshot = %d, want 0", snap)
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), MaxFeeBps) // the front-run
	testing.SetRealm(testing.NewUserRealm(funder1))
	Award(cross(cur), id, hunter1)
	if got := BalanceOf(hunter1); got != 10000 {
		t.Fatalf("winner credited %d, want 10000 — front-run haircut applied", got)
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(hunter1))
	testing.SetOriginCaller(hunter1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestAwardOverflowLeavesBountyOpen(cur realm, t *testing.T) {
	// Audit gap 1: a ledger ErrOverflow aborts the Award, the bounty
	// stays Open, and the saturated state is recoverable. NOTE: this
	// state needs liabilities near MaxInt64, which no real coin supply
	// (or the test bank) can back — so the creates below stage only
	// the envelope, and coins are minted at claim time. The composed
	// conservation check resumes once the state drains back to zero.
	const maxInt64 = int64(1<<63 - 1)
	b := snap()
	fMax := testutils.TestAddress("funderMax")
	hMax := testutils.TestAddress("hunterMax")

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)

	// Saturate the ledger: after this award the joint-liabilities
	// headroom is exactly openCarried + 50.
	openCarried := OpenTotal()
	big := maxInt64 - Liabilities() - 50
	testing.SetRealm(testing.NewUserRealm(fMax))
	testing.SetOriginCaller(fMax)
	testing.SetOriginSend(ugnot(big))
	id1 := CreateBounty(cross(cur), "huge bounty", MaxFeeBps)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(fMax))
	Award(cross(cur), id1, hMax)
	appInvariant(t)

	// An award exceeding the remaining headroom overflows joint
	// liabilities: abort, still Open, escrow intact.
	testing.SetRealm(testing.NewUserRealm(fMax))
	testing.SetOriginCaller(fMax)
	testing.SetOriginSend(ugnot(openCarried + 100))
	id2 := CreateBounty(cross(cur), "small bounty", MaxFeeBps)
	testing.SetOriginSend(nil)
	openBefore := OpenTotal()
	testing.SetRealm(testing.NewUserRealm(fMax))
	uassert.AbortsWithMessage(t, cur, "feeledger: int64 overflow", func() {
		Award(cross(cur), id2, hMax)
	})
	if _, _, _, _, status, _ := BountyInfo(id2); status != StatusOpen {
		t.Fatalf("status = %s, want open after failed award", status)
	}
	if OpenTotal() != openBefore {
		t.Fatal("failed award mutated openTotal")
	}
	// In this saturated state Cancel hits the same joint check.
	testing.SetRealm(testing.NewUserRealm(fMax))
	uassert.AbortsWithMessage(t, cur, "feeledger: int64 overflow", func() {
		Cancel(cross(cur), id2)
	})
	appInvariant(t)

	// Recovery: the winner claims down (coins minted here to stand in
	// for the escrow the bank could not hold), then the award succeeds.
	// A fresh winner takes bounty 2: hMax's own BANK account now holds
	// nearly MaxInt64 and could not receive another payout.
	hRecover := testutils.TestAddress("hunterRecover")
	testing.IssueCoins(Address(), ugnot(big))
	testing.SetRealm(testing.NewUserRealm(hMax))
	testing.SetOriginCaller(hMax)
	ClaimAll(cross(cur))
	testing.SetRealm(testing.NewUserRealm(fMax))
	Award(cross(cur), id2, hRecover)
	testing.IssueCoins(Address(), ugnot(openCarried+100))
	testing.SetRealm(testing.NewUserRealm(hRecover))
	testing.SetOriginCaller(hRecover)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestCreateEscrowOverflow(cur realm, t *testing.T) {
	// Audit gap 2: the openTotal checkedAdd branch in CreateBounty.
	const maxInt64 = int64(1<<63 - 1)
	b := snap()
	fBig := testutils.TestAddress("funderBig")

	big := maxInt64 - OpenTotal() - 10
	id := createAs(cur, fBig, big, "fills the escrow")
	appInvariant(t)
	b.conserved(t, 0)

	// One more create must hit the escrow-overflow guard before any
	// state changes. (No IssueCoins here: on-chain the abort refunds
	// the envelope.)
	testing.SetRealm(testing.NewUserRealm(fBig))
	testing.SetOriginSend(ugnot(100))
	numBefore := NumBounties()
	uassert.AbortsWithMessage(t, cur, "open escrow overflow", func() {
		CreateBounty(cross(cur), "one too many", MaxFeeBps)
	})
	if NumBounties() != numBefore || OpenTotal() != b.open+big {
		t.Fatal("failed create mutated state")
	}
	testing.SetOriginSend(nil)

	// Cleanup: cancel and reclaim the huge escrow.
	testing.SetRealm(testing.NewUserRealm(fBig))
	Cancel(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(fBig))
	testing.SetOriginCaller(fBig)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestSweepDenomForeignAndEdges(cur realm, t *testing.T) {
	// Audit gap 3: foreign-denom sweep, empty denom, no-surplus cases.
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsContains(t, cur, "empty denom", func() {
		SweepDenom(cross(cur), "")
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsContains(t, cur, "no surplus to sweep for", func() {
		SweepDenom(cross(cur), "bar")
	})

	testing.IssueCoins(Address(), chain.NewCoins(chain.NewCoin("bar", 55)))
	b.conserved(t, 0) // bar is not ugnot: H is unaffected

	barBefore := banker.NewReadonlyBanker().GetCoin(testAdmin, "bar")
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	SweepDenom(cross(cur), "bar")
	if got := banker.NewReadonlyBanker().GetCoin(testAdmin, "bar") - barBefore; got != 55 {
		t.Fatalf("swept bar = %d, want 55", got)
	}
	b.conserved(t, 0)
}

func TestRoleTransfers(cur realm, t *testing.T) {
	// Audit gap 4: success paths for role handoffs; the pot follows
	// the recipient role.
	b := begin()
	var zero address
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsWithMessage(t, cur, "empty fee recipient", func() {
		SetFeeRecipient(cross(cur), zero)
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsWithMessage(t, cur, "empty admin address", func() {
		TransferAdmin(cross(cur), zero)
	})

	// Accrue a pot of exactly 1000 under testAdmin.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 1000)
	id := createAs(cur, funder1, 10000, "pot builder")
	testing.SetRealm(testing.NewUserRealm(funder1))
	Award(cross(cur), id, hunter1)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)

	// Repoint the recipient: the old one loses the pot, the new one
	// collects it.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeRecipient(cross(cur), hunter2)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsWithMessage(t, cur, "only the fee recipient may withdraw fees", func() {
		WithdrawFees(cross(cur))
	})
	pot := FeesAccrued()
	if pot != 1000 {
		t.Fatalf("pot = %d, want 1000", pot)
	}
	h2Before := coinsOf(hunter2)
	testing.SetRealm(testing.NewUserRealm(hunter2))
	testing.SetOriginCaller(hunter2)
	WithdrawFees(cross(cur))
	if got := coinsOf(hunter2) - h2Before; got != pot {
		t.Fatalf("new recipient received %d, want %d", got, pot)
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeRecipient(cross(cur), testAdmin)

	// Admin handoff: old admin locked out, new admin hands back.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	TransferAdmin(cross(cur), hunter2)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsWithMessage(t, cur, "admin only", func() {
		SetFeeBps(cross(cur), 1)
	})
	testing.SetRealm(testing.NewUserRealm(hunter2))
	TransferAdmin(cross(cur), testAdmin)
	if Admin() != testAdmin {
		t.Fatal("admin not restored")
	}

	testing.SetRealm(testing.NewUserRealm(hunter1))
	testing.SetOriginCaller(hunter1)
	ClaimAll(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestRealmWinnerAndSelfAward(cur realm, t *testing.T) {
	// Audit gap 5: a code realm as winner claims under its own account
	// key. Gap 6: self-award is legal and still pays the snapshot fee.
	b := begin()
	realmAddr := chain.PackageAddress("gno.land/r/demo/attacker")
	id := createAs(cur, funder1, 4000, "realm winner")
	testing.SetRealm(testing.NewUserRealm(funder1))
	Award(cross(cur), id, realmAddr)
	if BalanceOf(realmAddr) != 4000 {
		t.Fatalf("realm winner balance = %d", BalanceOf(realmAddr))
	}
	before := coinsOf(realmAddr)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	ClaimAll(cross(cur))
	if got := coinsOf(realmAddr) - before; got != 4000 {
		t.Fatalf("realm winner received %d, want 4000", got)
	}
	b.conserved(t, 0)

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 1000)
	id2 := createAs(cur, funder2, 1000, "self award")
	testing.SetRealm(testing.NewUserRealm(funder2))
	Award(cross(cur), id2, funder2)
	if got := BalanceOf(funder2); got != 900 {
		t.Fatalf("self-award credited %d, want 900 (fee still applies)", got)
	}
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(funder2))
	testing.SetOriginCaller(funder2)
	ClaimAll(cross(cur))
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	WithdrawFees(cross(cur))
	appInvariant(t)
	b.conserved(t, 0)
}

func TestRenderShowsComposedInvariant(t *testing.T) {
	begin()
	out := Render("")
	if !contains(out, "conservation: OK") {
		t.Fatalf("Render missing conservation OK:\n%s", out)
	}
	if !contains(out, "open escrow (B):") || !contains(out, "task A") {
		t.Fatalf("Render missing sections:\n%s", out)
	}
}

// TestRenderCapAt20 runs LAST: it leaves 25 dust bounties open, which
// would push older titles out of every earlier Render assertion.
// Audit gap 7: the pagination bound must actually terminate iteration.
func TestRenderCapAt20(cur realm, t *testing.T) {
	b := begin()
	for i := int64(0); i < 25; i++ {
		createAs(cur, funder1, 1, "dust "+itoa(i))
	}
	out := Render("")
	if n := countOccur(out, "- #"); n != 20 {
		t.Fatalf("Render shows %d bounty lines, want exactly 20", n)
	}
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

// TestCreateBountyHonorsTheFeeCeiling pins the audit 2026-11-04 Y2
// repair: the funder commits to the fee they SAW. A fee raise sequenced
// ahead of CreateBounty must refuse rather than silently snapshot.
func TestCreateBountyHonorsTheFeeCeiling(cur realm, t *testing.T) {
	funder := testutils.TestAddress("y2-funder")
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 250)

	testing.SetRealm(testing.NewUserRealm(funder))
	testing.SetOriginCaller(funder)
	testing.SetOriginSend(ugnot(10_000))
	testing.IssueCoins(Address(), ugnot(10_000))
	uassert.AbortsContains(t, cur, "exceeds the funder's maximum", func() {
		CreateBounty(cross(cur), "ceiling", 100)
	})
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetFeeBps(cross(cur), 0)
}

// TestNonPayableEntrypointsRejectStraySend pins the audit 2026-11-04 Y3
// repair: a mis-attached -send to a non-payable entrypoint used to
// strand the coins as fee-recipient surplus.
func TestNonPayableEntrypointsRejectStraySend(cur realm, t *testing.T) {
	funder := testutils.TestAddress("y3-funder")
	testing.SetRealm(testing.NewUserRealm(funder))
	testing.SetOriginCaller(funder)
	testing.SetOriginSend(ugnot(10_000))
	testing.IssueCoins(Address(), ugnot(10_000))
	id := CreateBounty(cross(cur), "y3 guard", MaxFeeBps)
	testing.SetOriginSend(nil)
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(funder))
	testing.SetOriginSend(ugnot(5))
	uassert.AbortsContains(t, cur, "does not accept coins", func() {
		Cancel(cross(cur), id)
	})
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(funder))
	Cancel(cross(cur), id)
}
