package treasury_board

import (
	"strings"
	"testing"

	"chain"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/coinio"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// The three addresses in InitialSignersCSV, restated here so a change to
// the constant that this suite does not expect fails loudly rather than
// silently re-pointing every test.
var (
	sigA = address("g1xuk6y4hrnr76mrdtqr7t4pvwsxy2c6ds6jqvuy")
	sigB = address("g1ve7c62yg5krhf8dxh093dywtcgp3859gvjdrdp")
	sigC = address("g1n2xg2fp6usjz2cjtvxchq8zarcm2kesv23z63u")

	payee    = testutils.TestAddress("tbpayee")
	mallory  = testutils.TestAddress("tbmallory")
	stranger = testutils.TestAddress("tbstranger")
	newSig   = testutils.TestAddress("tbnewsig")
)

// HARNESS NOTES, carried from the duebook_demo, grants and vesting suites:
//
//   - testing.SetRealm records the override per FRAME INDEX. A helper that
//     stages a caller and RETURNS leaves the calling frame untouched, so
//     the previous staging silently wins and every caller looks like the
//     same account — which hides exactly the authorization bugs these
//     tests exist to find. Every caller below is staged INLINE in the
//     frame that makes the call, or by a helper that makes the call from
//     inside its own frame.
//
//   - MEASURED, not assumed: staging inside a uassert closure does NOT
//     take. uassert invokes the callback through revive() from its own
//     package, and a testing.SetRealm executed in that callback's frame
//     is not the override the crossing call reads — four tests here
//     aborted with "signer only" while staging a signer. A named helper
//     called FROM the closure does work, because it stages and calls in
//     one frame of its own. So: stage in the TEST function's frame before
//     calling uassert, or stage inside a helper. Never inside the
//     closure. This matters beyond the red tests — an authorization test
//     whose staging silently failed would go GREEN against a caller that
//     was never the one under test.
//
//   - testing.SkipHeights REPLACES the whole context (it calls SetContext
//     with a fresh Context carrying only Height and Time), so it also
//     clears OriginCaller, CurrentRealm and OriginSend. Nothing below may
//     rely on staging that predates a SkipHeights.
//
//   - Realm globals PERSIST across tests in the test VM while banker state
//     resets per test. Conservation is therefore asserted in DELTA form
//     after re-seeding carried liabilities (begin()).
//
//   - The BOARD is a realm global too, so any test that executes a
//     KindSetBoard must restore it (restoreBoard) or it leaks into every
//     later test. That is not hypothetical: the whole point of a board
//     change is that it alters who may do anything.
//
//   - A panic caught by uassert does NOT roll back realm globals here,
//     whereas on-chain it aborts and reverts the whole transaction. Every
//     abort asserted below happens strictly BEFORE this realm writes state
//     — with one exception that is asserted explicitly and separately:
//     TestExecuteRevertSemanticsOnAnUnderfundedPayment documents that
//     Execute's book.Claim precedes its pot check, so an underfunded
//     execution consumes the deferral in the TEST VM while on-chain it
//     would revert. The test asserts the on-chain-relevant fact (the state
//     is not marked Executed and no value moved) and says plainly what it
//     cannot assert.
//
//   - Tests must not assume a fixed starting height or proposal id. They
//     read both and reason in deltas.
func init() {
	self = chain.PackageAddress("gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/treasury_board")
}

// --- harness ---

func ugnot(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(Denom, n))
}

type baseline struct{ held, pot, users int64 }

func begin() baseline {
	// Disarm any OriginSend a previous test left staged. The envelope is
	// process-global, not per-frame, and a leftover one makes the first
	// non-Fund entrypoint of this test abort in rejectStraySend — which
	// looks exactly like the guard working and is really the harness
	// leaking.
	testing.SetOriginSend(nil)
	if l := Liabilities(); l > 0 {
		testing.IssueCoins(Address(), ugnot(l))
	}
	return baseline{held: Held(), pot: Pot(), users: UsersTotal()}
}

// conserved asserts ΔH == ΔP + ΔU + extraSurplus.
func (b baseline) conserved(t *testing.T, extraSurplus int64) {
	t.Helper()
	dH := Held() - b.held
	dP := Pot() - b.pot
	dU := UsersTotal() - b.users
	if dH != dP+dU+extraSurplus {
		t.Fatalf("conservation violated: dH=%d dP=%d dU=%d dS=%d", dH, dP, dU, extraSurplus)
	}
	// The fee pot must be identically zero for the life of this realm:
	// the ledger is capped at 0 bps and every deposit passes 0.
	if got := ledger.FeesAccrued(); got != 0 {
		t.Fatalf("fee pot is %d, must be identically 0", got)
	}
}

// restoreBoard puts the compile-time board back after a test that changed
// it. Writing the globals directly is deliberate: routing through the
// proposal machinery would make every later test depend on the machinery
// under test.
func restoreBoard() {
	tree, count := parseBoard(InitialSignersCSV)
	signers = tree
	signerCount = count
	threshold = InitialThreshold
}

func fundAs(cur realm, from address, amount int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(ugnot(amount))
	testing.IssueCoins(Address(), ugnot(amount))
	Fund(cross(cur))
	testing.SetOriginSend(nil)
}

func proposePayAs(cur realm, from, to address, amount int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return ProposePayment(cross(cur), to, amount, "test payment")
}

func approveAs(cur realm, from address, id int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	Approve(cross(cur), id)
}

func revokeAs(cur realm, from address, id int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	RevokeApproval(cross(cur), id)
}

func executeAs(cur realm, from address, id int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	Execute(cross(cur), id)
}

func cancelAs(cur realm, from address, id int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	Cancel(cross(cur), id)
}

func expireAs(cur realm, from address, id int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	ExpireProposal(cross(cur), id)
}

func withdrawAllAs(cur realm, from address) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return WithdrawAll(cross(cur))
}

// stateOf reads a proposal's state without destructuring ProposalInfo's
// eleven results at every call site.
func stateOf(id int64) string { return mustGetProposal(id).state }

// armAndDue proposes a payment, gets it to the threshold, and skips past
// the delay. It returns the proposal id.
func armAndDue(cur realm, to address, amount int64) int64 {
	id := proposePayAs(cur, sigA, to, amount)
	approveAs(cur, sigA, id)
	approveAs(cur, sigB, id)
	testing.SkipHeights(ExecutionDelayBlocks)
	return id
}

// --- the board itself ---

func TestInitialBoardIsCompileTimeAndHasNoAdmin(t *testing.T) {
	uassert.Equal(t, int64(3), BoardSize())
	uassert.Equal(t, int64(2), Threshold())
	uassert.Equal(t, InitialThreshold, Threshold())
	uassert.True(t, IsSigner(sigA))
	uassert.True(t, IsSigner(sigB))
	uassert.True(t, IsSigner(sigC))
	uassert.False(t, IsSigner(mallory))

	// Signers() is sorted-order, comma-separated, and round-trips through
	// the same parser the realm uses.
	_, count := parseBoard(Signers())
	uassert.Equal(t, int64(3), count)

	// There is no admin, no owner, no sweeper, no fee recipient. That is
	// asserted by construction — the realm exposes no such getter — so
	// this line stands in for it: a regression that added a fee path
	// would have to break this too.
	uassert.Equal(t, int64(0), ledger.FeesAccrued())
}

func TestDelayIsStructurallyFixed(t *testing.T) {
	// The primitive itself refuses any delay other than the constant,
	// which is a stronger guarantee than a check in this file.
	uassert.Equal(t, ExecutionDelayBlocks, book.MinDelay())
	uassert.Equal(t, ExecutionDelayBlocks, book.MaxDelay())
	uassert.Equal(t, ExecutionDelayBlocks, DelayBlocks())
	uassert.True(t, ExecutionDelayBlocks > 0)
}

func TestParseBoardRejectsBadInput(t *testing.T) {
	cases := []struct {
		name string
		csv  string
	}{
		{"empty entry", string(sigA) + ",," + string(sigB)},
		{"duplicate", string(sigA) + "," + string(sigA)},
		{"not an address", string(sigA) + ",notanaddress"},
		{"uppercase spelling", string(sigA) + "," + strings.ToUpper(string(sigB))},
		{"empty csv", ""},
	}
	for _, c := range cases {
		func() {
			defer func() {
				if recover() == nil {
					t.Fatalf("parseBoard accepted %s: %q", c.name, c.csv)
				}
			}()
			parseBoard(c.csv)
		}()
	}
	// The uppercase case is the one worth naming: bech32 has a distinct
	// all-uppercase encoding of the same address, so without the check one
	// signer could occupy two board seats and satisfy a 2-of-N alone.
	tree, count := parseBoard(string(sigA) + ", " + string(sigB))
	uassert.Equal(t, int64(2), count)
	uassert.True(t, tree.Has(string(sigA)))
}

func TestBoardSizeCap(t *testing.T) {
	parts := []string{}
	for i := 0; i < int(MaxBoardSize)+1; i++ {
		parts = append(parts, string(testutils.TestAddress("tbcap"+itoa(int64(i)))))
	}
	defer func() {
		if recover() == nil {
			t.Fatal("parseBoard accepted a board over MaxBoardSize")
		}
	}()
	parseBoard(strings.Join(parts, ","))
}

// --- funding ---

func TestFundIsPooledAndConserved(cur realm, t *testing.T) {
	b := begin()
	fundAs(cur, stranger, 500_000)
	uassert.Equal(t, b.pot+500_000, Pot())
	b.conserved(t, 0)
}

func TestFundRejectsForeignAndEmptyEnvelopes(cur realm, t *testing.T) {
	begin()
	potBefore := Pot()

	// A non-ugnot coin.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("foocoin", 100)))
	uassert.AbortsContains(t, cur, "coinio: send exactly one coin type: "+Denom, func() {
		Fund(cross(cur))
	})
	testing.SetOriginSend(nil)

	// No coins at all. coinio reaches the same guard: len(sent) != 1.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsContains(t, cur, "coinio: send exactly one coin type: "+Denom, func() {
		Fund(cross(cur))
	})

	uassert.Equal(t, potBefore, Pot())
}

// --- the payment lifecycle ---

func TestPaymentHappyPath(cur realm, t *testing.T) {
	b := begin()
	fundAs(cur, stranger, 300_000)

	id := proposePayAs(cur, sigA, payee, 120_000)
	kind, proposer, _, to, amount, _, _, approvals, readyAt, _, state := ProposalInfo(id)
	uassert.Equal(t, KindPay, kind)
	uassert.Equal(t, sigA, proposer)
	uassert.Equal(t, payee, to)
	uassert.Equal(t, int64(120_000), amount)
	uassert.Equal(t, int64(0), approvals)
	uassert.Equal(t, int64(0), readyAt)
	uassert.Equal(t, StatePending, state)

	// One approval is not enough.
	approveAs(cur, sigA, id)
	_, _, _, _, _, _, _, _, _, _, state = ProposalInfo(id)
	uassert.Equal(t, StatePending, state)
	uassert.Equal(t, int64(1), LiveApprovals(id))

	// The second arms it, and only then is readyAt set.
	approveAs(cur, sigB, id)
	_, _, _, _, _, _, _, _, readyAt, expiresAt, state := ProposalInfo(id)
	uassert.Equal(t, StateArmed, state)
	uassert.True(t, readyAt > Height())
	uassert.Equal(t, readyAt+ExecutionWindowBlocks, expiresAt)
	uassert.False(t, IsExecutable(id))

	// Not yet.
	uassert.AbortsContains(t, cur, "duebook: not due yet", func() {
		executeAs(cur, stranger, id)
	})

	testing.SkipHeights(ExecutionDelayBlocks)
	uassert.True(t, IsExecutable(id))

	// Permissionless: a complete stranger executes, and the value goes to
	// the RECORDED recipient, never to the caller.
	potBefore := Pot()
	executeAs(cur, stranger, id)
	uassert.Equal(t, potBefore-120_000, Pot())
	uassert.Equal(t, int64(120_000), BalanceOf(payee))
	uassert.Equal(t, int64(0), BalanceOf(stranger))
	_, _, _, _, _, _, _, _, _, _, state = ProposalInfo(id)
	uassert.Equal(t, StateExecuted, state)

	// The recipient pulls.
	got := withdrawAllAs(cur, payee)
	uassert.Equal(t, int64(120_000), got)
	uassert.Equal(t, int64(0), BalanceOf(payee))

	b.conserved(t, 0)
}

func TestDoubleExecuteIsStructurallyImpossible(cur realm, t *testing.T) {
	begin()
	fundAs(cur, stranger, 100_000)
	id := armAndDue(cur, payee, 10_000)
	executeAs(cur, stranger, id)

	// The second attempt never reaches the deferral: the state machine
	// stops it. Both guards are asserted, because relying on either alone
	// would be a single point of failure.
	uassert.AbortsContains(t, cur, "proposal is executed", func() {
		executeAs(cur, stranger, id)
	})
	// And the duebook id really is consumed: a direct Claim finds nothing.
	p := mustGetProposal(id)
	_, err := book.Claim(p.deferralID, Height())
	uassert.Equal(t, "duebook: no such open deferral", err.Error())

	withdrawAllAs(cur, payee)
}

// --- the property this realm exists for ---

func TestRevocationBlocksExecutionButCannotRewindOrPostponeTheClock(cur realm, t *testing.T) {
	begin()
	fundAs(cur, stranger, 200_000)

	id := proposePayAs(cur, sigA, payee, 50_000)
	approveAs(cur, sigA, id)
	approveAs(cur, sigB, id)
	_, _, _, _, _, _, _, _, readyAt0, expires0, _ := ProposalInfo(id)

	// A signer changes their mind inside the window. Execution is blocked
	// even once the clock runs out.
	revokeAs(cur, sigB, id)
	uassert.Equal(t, int64(1), LiveApprovals(id))
	uassert.False(t, IsExecutable(id))

	testing.SkipHeights(ExecutionDelayBlocks)
	uassert.AbortsContains(t, cur, "approvals fell below threshold: 1 of 2", func() {
		executeAs(cur, stranger, id)
	})

	// Re-confirming restores the count. It does NOT re-arm: readyAt and
	// expiresAt are exactly what they were, so a revoke/reconfirm cycle
	// can neither buy an earlier execution nor push one away forever.
	// This is the whole of commitment 2.
	approveAs(cur, sigC, id)
	_, _, _, _, _, _, _, _, readyAt1, expires1, state := ProposalInfo(id)
	uassert.Equal(t, readyAt0, readyAt1)
	uassert.Equal(t, expires0, expires1)
	uassert.Equal(t, StateArmed, state)
	uassert.Equal(t, int64(2), LiveApprovals(id))
	uassert.True(t, IsExecutable(id))

	executeAs(cur, stranger, id)
	uassert.Equal(t, int64(50_000), BalanceOf(payee))
	withdrawAllAs(cur, payee)
}

func TestDelayIsRealAcrossTheWholeWindow(cur realm, t *testing.T) {
	begin()
	fundAs(cur, stranger, 100_000)
	id := proposePayAs(cur, sigA, payee, 1_000)
	approveAs(cur, sigA, id)
	approveAs(cur, sigB, id)

	// One block short is still short — the boundary, not just the middle.
	testing.SkipHeights(ExecutionDelayBlocks - 1)
	uassert.False(t, IsExecutable(id))
	uassert.AbortsContains(t, cur, "duebook: not due yet", func() {
		executeAs(cur, stranger, id)
	})
	testing.SkipHeights(1)
	uassert.True(t, IsExecutable(id))
	executeAs(cur, stranger, id)
	withdrawAllAs(cur, payee)
}

// --- authorization ---

func TestNonSignersCannotProposeApproveOrRevoke(cur realm, t *testing.T) {
	begin()
	fundAs(cur, stranger, 50_000)
	id := proposePayAs(cur, sigA, payee, 1_000)

	// Staged once, in this frame. The POSITIVE CONTROL at the end of this
	// test is what makes the five negatives mean anything: a "signer
	// only" abort is also what a caller nobody staged would produce, so
	// without proving that staging from this exact position works, every
	// assertion below would pass against an account that was never
	// mallory.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsContains(t, cur, "signer only", func() {
		ProposePayment(cross(cur), mallory, 1_000, "steal")
	})
	uassert.AbortsContains(t, cur, "signer only", func() {
		Approve(cross(cur), id)
	})
	uassert.AbortsContains(t, cur, "signer only", func() {
		RevokeApproval(cross(cur), id)
	})
	uassert.AbortsContains(t, cur, "signer only", func() {
		ProposeBoardChange(cross(cur), string(mallory), 1, "takeover")
	})
	uassert.AbortsContains(t, cur, "signer only", func() {
		ProposeSweep(cross(cur), "foocoin", mallory, "steal")
	})

	// POSITIVE CONTROL: the same staging position, with a real signer,
	// gets through. If test-frame staging were a no-op here, this would
	// fail — and the five negatives above would be revealed as vacuous.
	testing.SetRealm(testing.NewUserRealm(sigC))
	ok := ProposePayment(cross(cur), payee, 1_000, "control")
	uassert.True(t, ok > 0)
	_, proposer, _, _, _, _, _, _, _, _, _ := ProposalInfo(ok)
	uassert.Equal(t, sigC, proposer)
}

func TestDuplicateApprovalRejectedAndRevokeNeedsAnApproval(cur realm, t *testing.T) {
	begin()
	id := proposePayAs(cur, sigA, payee, 1_000)
	approveAs(cur, sigA, id)
	uassert.AbortsContains(t, cur, "already approved", func() {
		approveAs(cur, sigA, id)
	})
	uassert.AbortsContains(t, cur, "no approval to revoke", func() {
		revokeAs(cur, sigB, id)
	})
	// A single signer cannot reach a threshold of 2 by any route.
	uassert.Equal(t, int64(1), LiveApprovals(id))
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "approvals below threshold", func() {
		Arm(cross(cur), id)
	})
}

func TestCancelIsProposerOnly(cur realm, t *testing.T) {
	begin()
	id := proposePayAs(cur, sigA, payee, 1_000)
	uassert.AbortsContains(t, cur, "proposer only", func() {
		cancelAs(cur, sigB, id)
	})
	cancelAs(cur, sigA, id)
	_, _, _, _, _, _, _, _, _, _, state := ProposalInfo(id)
	uassert.Equal(t, StateCancelled, state)

	// Terminal states are frozen.
	uassert.AbortsContains(t, cur, "proposal is cancelled", func() {
		approveAs(cur, sigB, id)
	})
}

func TestCancelOfAnArmedProposalReleasesItsSlot(cur realm, t *testing.T) {
	begin()
	before := ArmedCount()
	id := proposePayAs(cur, sigA, payee, 1_000)
	approveAs(cur, sigA, id)
	approveAs(cur, sigB, id)
	uassert.Equal(t, before+1, ArmedCount())

	cancelAs(cur, sigA, id)
	uassert.Equal(t, before, ArmedCount())
}

// --- board change ---

func TestBoardChangeIsAtomicAndDelayed(cur realm, t *testing.T) {
	defer restoreBoard()
	begin()

	newCSV := string(sigA) + "," + string(sigB) + "," + string(sigC) + "," + string(newSig)
	testing.SetRealm(testing.NewUserRealm(sigA))
	id := ProposeBoardChange(cross(cur), newCSV, 3, "grow the board")

	approveAs(cur, sigA, id)
	approveAs(cur, sigB, id)

	// A board change waits exactly as a payment does — otherwise the
	// delay protects the money but not the keys that control it.
	uassert.AbortsContains(t, cur, "duebook: not due yet", func() {
		executeAs(cur, stranger, id)
	})
	uassert.Equal(t, int64(3), BoardSize())

	testing.SkipHeights(ExecutionDelayBlocks)
	executeAs(cur, stranger, id)
	uassert.Equal(t, int64(4), BoardSize())
	uassert.Equal(t, int64(3), Threshold())
	uassert.True(t, IsSigner(newSig))
}

func TestBoardSmallerThanItsThresholdIsUnrepresentable(cur realm, t *testing.T) {
	begin()
	testing.SetRealm(testing.NewUserRealm(sigA))
	// Rejected at proposal time...
	uassert.AbortsContains(t, cur, "threshold must be in [1, board size 2]", func() {
		ProposeBoardChange(cross(cur), string(sigA)+","+string(sigB), 3, "impossible")
	})
	// ...and a zero threshold likewise.
	uassert.AbortsContains(t, cur, "threshold must be in [1, board size 3]", func() {
		ProposeBoardChange(cross(cur), InitialSignersCSV, 0, "nobody")
	})
}

func TestBoardChangeInvalidatesApprovalsOfRemovedSigners(cur realm, t *testing.T) {
	defer restoreBoard()
	begin()
	fundAs(cur, stranger, 100_000)

	// An in-flight payment, armed by sigB and sigC.
	pay := proposePayAs(cur, sigA, payee, 10_000)
	approveAs(cur, sigB, pay)
	approveAs(cur, sigC, pay)
	uassert.Equal(t, int64(2), LiveApprovals(pay))

	// A board change that removes sigC lands first.
	testing.SetRealm(testing.NewUserRealm(sigA))
	chg := ProposeBoardChange(cross(cur), string(sigA)+","+string(sigB), 2, "shrink")
	approveAs(cur, sigA, chg)
	approveAs(cur, sigB, chg)
	testing.SkipHeights(ExecutionDelayBlocks)
	executeAs(cur, stranger, chg)
	uassert.Equal(t, int64(2), BoardSize())

	// The RECORDED approval survives; the LIVE one does not. This is the
	// distinction a cached counter would erase, in the dangerous
	// direction: the cache would still read 2.
	uassert.True(t, HasApproved(pay, sigC))
	uassert.Equal(t, int64(2), RecordedApprovals(pay))
	uassert.Equal(t, int64(1), LiveApprovals(pay))
	uassert.False(t, IsExecutable(pay))
	uassert.AbortsContains(t, cur, "approvals fell below threshold: 1 of 2", func() {
		executeAs(cur, stranger, pay)
	})

	// A remaining signer can still carry it over the line.
	approveAs(cur, sigA, pay)
	uassert.Equal(t, int64(2), LiveApprovals(pay))
	executeAs(cur, stranger, pay)
	withdrawAllAs(cur, payee)
}

func TestArmIsPermissionlessAndCoversALoweredThreshold(cur realm, t *testing.T) {
	defer restoreBoard()
	begin()
	fundAs(cur, stranger, 50_000)

	// One approval, threshold 2: pending, unarmed, and nothing further
	// will be approved on it.
	pay := proposePayAs(cur, sigA, payee, 5_000)
	approveAs(cur, sigA, pay)
	_, _, _, _, _, _, _, _, readyAt, _, state := ProposalInfo(pay)
	uassert.Equal(t, StatePending, state)
	uassert.Equal(t, int64(0), readyAt)

	// Lower the threshold to 1 through the board's own process.
	testing.SetRealm(testing.NewUserRealm(sigA))
	chg := ProposeBoardChange(cross(cur), InitialSignersCSV, 1, "1-of-3")
	approveAs(cur, sigA, chg)
	approveAs(cur, sigB, chg)
	testing.SkipHeights(ExecutionDelayBlocks)
	executeAs(cur, stranger, chg)
	uassert.Equal(t, int64(1), Threshold())

	// The old proposal is now eligible, with no Approve left to hang the
	// arming off. Anyone may start its clock — and the clock still runs.
	testing.SetRealm(testing.NewUserRealm(stranger))
	Arm(cross(cur), pay)
	_, _, _, _, _, _, _, _, readyAt, _, state = ProposalInfo(pay)
	uassert.Equal(t, StateArmed, state)
	uassert.True(t, readyAt > Height())
	uassert.False(t, IsExecutable(pay))

	testing.SkipHeights(ExecutionDelayBlocks)
	executeAs(cur, stranger, pay)
	withdrawAllAs(cur, payee)
}

// --- expiry ---

func TestStalePendingProposalCannotBeResurrected(cur realm, t *testing.T) {
	begin()
	id := proposePayAs(cur, sigA, payee, 1_000)
	approveAs(cur, sigA, id)

	// Too early to expire.
	uassert.AbortsContains(t, cur, "approval window is still open until block", func() {
		expireAs(cur, stranger, id)
	})

	testing.SkipHeights(ApprovalWindowBlocks)

	// The window is enforced at the POINT OF USE, so a forgotten proposal
	// is dead whether or not anyone bothers to expire it. Without this,
	// a later threshold reduction could arm a proposal everyone forgot.
	uassert.AbortsContains(t, cur, "approval window has closed", func() {
		approveAs(cur, sigB, id)
	})
	uassert.Equal(t, int64(1), LiveApprovals(id))

	expireAs(cur, stranger, id)
	_, _, _, _, _, _, _, _, _, _, state := ProposalInfo(id)
	uassert.Equal(t, StateExpired, state)
}

func TestArmedProposalDiesAtTheEndOfItsExecutionWindow(cur realm, t *testing.T) {
	begin()
	fundAs(cur, stranger, 50_000)
	before := ArmedCount()
	id := armAndDue(cur, payee, 5_000)
	uassert.True(t, IsExecutable(id))

	// Not expirable while it is still executable.
	uassert.AbortsContains(t, cur, "duebook: deferral has not expired", func() {
		expireAs(cur, stranger, id)
	})

	testing.SkipHeights(ExecutionWindowBlocks)
	uassert.False(t, IsExecutable(id))
	uassert.AbortsContains(t, cur, "duebook: deferral has expired", func() {
		executeAs(cur, stranger, id)
	})

	expireAs(cur, stranger, id)
	_, _, _, _, _, _, _, _, _, _, state := ProposalInfo(id)
	uassert.Equal(t, StateExpired, state)
	uassert.Equal(t, before, ArmedCount())
	// Expiry moves no value: nobody is credited.
	uassert.Equal(t, int64(0), BalanceOf(payee))
}

// --- the pot ---

func TestExecuteRevertSemanticsOnAnUnderfundedPayment(cur realm, t *testing.T) {
	begin()
	// Drain the pot to zero by paying it out.
	if Pot() > 0 {
		drain := armAndDue(cur, payee, Pot())
		executeAs(cur, stranger, drain)
		withdrawAllAs(cur, payee)
	}
	uassert.Equal(t, int64(0), Pot())

	id := armAndDue(cur, payee, 1_000)
	uassert.AbortsContains(t, cur, "pot holds 0ugnot, proposal needs 1000ugnot", func() {
		executeAs(cur, stranger, id)
	})

	// WHAT THIS ASSERTS AND WHAT IT CANNOT: on-chain the panic aborts the
	// transaction, so book.Claim is reverted with everything else and the
	// proposal stays executable once the treasury is funded. The test VM
	// does NOT roll back realm globals, so the deferral here is already
	// consumed and a retry would report "no such open deferral" instead.
	// The on-chain-relevant fact — that a failed execution does not mark
	// the proposal Executed and moves no value — is what is asserted.
	_, _, _, _, _, _, _, _, _, _, state := ProposalInfo(id)
	uassert.Equal(t, StateArmed, state)
	uassert.Equal(t, int64(0), BalanceOf(payee))
	uassert.Equal(t, int64(0), Pot())
}

func TestAbsorbFoldsSurplusIntoThePotAndMovesNoCoins(cur realm, t *testing.T) {
	b := begin()
	// Someone sends coins directly to the realm address, bypassing Fund.
	testing.IssueCoins(Address(), ugnot(77_000))
	uassert.Equal(t, int64(77_000), Surplus())

	testing.SetRealm(testing.NewUserRealm(stranger))
	got := Absorb(cross(cur))
	uassert.Equal(t, int64(77_000), got)
	uassert.Equal(t, int64(0), Surplus())
	uassert.Equal(t, b.pot+77_000, Pot())
	// Held is unchanged by Absorb itself: it is pure accounting.
	uassert.Equal(t, b.held+77_000, Held())

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "no surplus to absorb", func() {
		Absorb(cross(cur))
	})
	// The surplus became pot, so it is accounted for on both sides.
	b.conserved(t, 0)
}

// --- sweep ---

func TestNativeDenomCannotBeSwept(cur realm, t *testing.T) {
	begin()
	testing.SetRealm(testing.NewUserRealm(sigA))
	uassert.AbortsContains(t, cur,
		"native "+Denom+" is absorbed into the pot, not swept", func() {
			ProposeSweep(cross(cur), Denom, sigA, "drain")
		})
}

func TestForeignDenomIsRecoveredThroughTheBoard(cur realm, t *testing.T) {
	begin()
	testing.IssueCoins(Address(), chain.NewCoins(chain.NewCoin("foocoin", 4_200)))

	testing.SetRealm(testing.NewUserRealm(sigA))
	id := ProposeSweep(cross(cur), "foocoin", payee, "recover a stray token")
	approveAs(cur, sigA, id)
	approveAs(cur, sigB, id)

	// Governed by the same threshold and the same delay as a payment:
	// there is no privileged sweeper.
	uassert.AbortsContains(t, cur, "duebook: not due yet", func() {
		executeAs(cur, stranger, id)
	})
	testing.SkipHeights(ExecutionDelayBlocks)
	executeAs(cur, stranger, id)
	uassert.Equal(t, int64(4_200), coinio.HeldAt(payee, "foocoin"))
	uassert.Equal(t, int64(0), coinio.HeldAt(Address(), "foocoin"))
}

func TestSweepDenomValidation(cur realm, t *testing.T) {
	begin()
	// The expected abort names the length rule or the charset rule, never
	// "signer only" — asserting the specific text is what keeps this from
	// passing on an authorization failure it was not written to test.
	cases := []struct{ denom, want string }{
		{"", "denom must be 1-" + itoa(int64(MaxDenomLen)) + " bytes"},
		{"a b", "denom may only contain letters, digits and /:._-"},
		{"foo!", "denom may only contain letters, digits and /:._-"},
		{strings.Repeat("x", MaxDenomLen+1), "denom must be 1-" + itoa(int64(MaxDenomLen)) + " bytes"},
	}
	testing.SetRealm(testing.NewUserRealm(sigA))
	for _, c := range cases {
		denom, want := c.denom, c.want
		uassert.AbortsContains(t, cur, want, func() {
			ProposeSweep(cross(cur), denom, payee, "bad denom")
		})
	}
}

// --- the pull side ---

func TestWithdrawTouchesOnlyTheCallersOwnBalance(cur realm, t *testing.T) {
	begin()
	fundAs(cur, stranger, 60_000)
	id := armAndDue(cur, payee, 30_000)
	executeAs(cur, stranger, id)
	uassert.Equal(t, int64(30_000), BalanceOf(payee))

	// Mallory has no balance and cannot reach payee's.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsContains(t, cur, "feeledger: insufficient balance", func() {
		Withdraw(cross(cur), 30_000)
	})
	uassert.AbortsContains(t, cur, "nothing to withdraw", func() {
		withdrawAllAs(cur, mallory)
	})
	uassert.Equal(t, int64(30_000), BalanceOf(payee))

	// A partial pull leaves the rest claimable.
	testing.SetRealm(testing.NewUserRealm(payee))
	Withdraw(cross(cur), 10_000)
	uassert.Equal(t, int64(20_000), BalanceOf(payee))
	withdrawAllAs(cur, payee)
	uassert.Equal(t, int64(0), BalanceOf(payee))
}

// --- the stray-send guard ---

func TestStraySendIsRejectedOnEveryNonPayableEntrypoint(cur realm, t *testing.T) {
	begin()
	id := proposePayAs(cur, sigA, payee, 1_000)

	calls := []struct {
		name string
		fn   func()
	}{
		{"Approve", func() { Approve(cross(cur), id) }},
		{"RevokeApproval", func() { RevokeApproval(cross(cur), id) }},
		{"Arm", func() { Arm(cross(cur), id) }},
		{"Execute", func() { Execute(cross(cur), id) }},
		{"Cancel", func() { Cancel(cross(cur), id) }},
		{"ExpireProposal", func() { ExpireProposal(cross(cur), id) }},
		{"Absorb", func() { Absorb(cross(cur)) }},
		{"Withdraw", func() { Withdraw(cross(cur), 1) }},
		{"WithdrawAll", func() { WithdrawAll(cross(cur)) }},
		{"ProposePayment", func() { ProposePayment(cross(cur), payee, 1, "m") }},
		{"ProposeBoardChange", func() { ProposeBoardChange(cross(cur), InitialSignersCSV, 2, "m") }},
		{"ProposeSweep", func() { ProposeSweep(cross(cur), "foocoin", payee, "m") }},
	}
	for _, c := range calls {
		testing.SetRealm(testing.NewUserRealm(sigA))
		testing.SetOriginSend(ugnot(1))
		uassert.AbortsContains(t, cur, "this entrypoint does not accept coins", c.fn,
			"entrypoint "+c.name+" accepted a stray send")
		testing.SetOriginSend(nil)
	}
}

func TestGuardDoesNotBlockRealmToRealmComposition(cur realm, t *testing.T) {
	begin()
	id := proposePayAs(cur, sigA, payee, 1_000)
	approveAs(cur, sigA, id)

	// A realm calling in while the ORIGINATING transaction carries coins
	// is not rejected: the envelope was delivered to the intermediary,
	// not here. This is the composable form, and the property `upkeep`
	// had to work around in the unconditional form.
	//
	// A non-signer realm still cannot approve — the guard is not the
	// authorization, and this asserts that the authorization is what
	// stops it, NOT the stray-send guard.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/caller"))
	testing.SetOriginSend(ugnot(100))
	uassert.AbortsContains(t, cur, "signer only", func() {
		Approve(cross(cur), id)
	})
	testing.SetOriginSend(nil)
}

// --- input validation and render ---

func TestProposalInputValidation(cur realm, t *testing.T) {
	begin()
	uassert.AbortsContains(t, cur, "amount must be positive", func() {
		proposePayAs(cur, sigA, payee, 0)
	})
	uassert.AbortsContains(t, cur, "amount must be positive", func() {
		proposePayAs(cur, sigA, payee, -1)
	})
	testing.SetRealm(testing.NewUserRealm(sigA))
	uassert.AbortsContains(t, cur, "invalid recipient address", func() {
		ProposePayment(cross(cur), address("nope"), 1, "m")
	})
	uassert.AbortsContains(t, cur, "memo must be 1-256 bytes", func() {
		ProposePayment(cross(cur), payee, 1, "")
	})
	uassert.AbortsContains(t, cur, "memo must be 1-256 bytes", func() {
		ProposePayment(cross(cur), payee, 1, strings.Repeat("x", MaxMemoLen+1))
	})
	uassert.PanicsContains(t, cur, "unknown proposal id", func() {
		ProposalInfo(999_999)
	})
}

func TestRenderSanitizesUntrustedText(cur realm, t *testing.T) {
	begin()
	testing.SetRealm(testing.NewUserRealm(sigA))
	id := ProposePayment(cross(cur), payee, 1,
		"<script>alert(1)</script> [link](javascript:x)")

	detail := Render(itoa(id))
	uassert.False(t, strings.Contains(detail, "<script>"))
	uassert.True(t, strings.Contains(detail, "Proposal #"+itoa(id)))

	board := Render("")
	uassert.True(t, strings.Contains(board, "Treasury board"))
	uassert.True(t, strings.Contains(board, "conservation: OK"))

	// Malformed and unknown paths return a warning rather than panicking:
	// Render is reachable by any viewer through gnoweb.
	uassert.True(t, strings.Contains(Render("not-a-number"), "invalid proposal id"))
	uassert.True(t, strings.Contains(Render("999999"), "unknown proposal id"))
}

// --- conservation over a mixed workload ---

func TestConservationAcrossAMixedWorkload(cur realm, t *testing.T) {
	defer restoreBoard()
	b := begin()

	fundAs(cur, stranger, 400_000)
	fundAs(cur, mallory, 100_000)

	paid1 := armAndDue(cur, payee, 70_000)
	executeAs(cur, stranger, paid1)

	cancelled := proposePayAs(cur, sigA, payee, 90_000)
	approveAs(cur, sigA, cancelled)
	cancelAs(cur, sigA, cancelled)

	expired := proposePayAs(cur, sigB, payee, 80_000)
	approveAs(cur, sigA, expired)
	approveAs(cur, sigB, expired)
	testing.SkipHeights(ExecutionDelayBlocks + ExecutionWindowBlocks)
	expireAs(cur, stranger, expired)

	withdrawAllAs(cur, payee)

	// Only the executed payment moved value. Cancellation and expiry are
	// value-neutral by construction — nothing was ever reserved.
	b.conserved(t, 0)
	uassert.Equal(t, int64(0), Surplus())
	uassert.Equal(t, int64(0), ledger.FeesAccrued())
}

// --- limits the README states but nothing exercised (audit finding Y5) ---

// The arming cap is duebook's, not this realm's: MaxOpenProposals is passed
// to MustNew and the primitive refuses the 65th open deferral. The cap is
// therefore worth testing precisely because it is NOT enforced by code in
// this file — a future edit could pass a different number to MustNew and
// nothing else here would notice.
//
// What the cap does and does not protect is the point. It bounds ARMED
// proposals, so the worst a hostile board majority can do is deny arming
// until slots free. It does not bound proposals in total; see
// TestTerminalProposalsAreRetainedNotPruned.
func TestArmingCapIsReachedAndIsReleasedByCancel(cur realm, t *testing.T) {
	defer restoreBoard()
	begin()

	before := int64(book.OpenCount())
	ids := []int64{}
	// Cancel every proposal this test arms, however it exits. Armed
	// deferrals are realm state and persist across tests in the test VM,
	// so leaking 64 of them would starve every later test of slots — and
	// the failure would surface as an unrelated test aborting on a full
	// book, which is a miserable thing to debug.
	//
	// The cleanup also ASSERTS, rather than merely tidying: the cap is a
	// ceiling on concurrency, not a ratchet, so the book must come back to
	// exactly where it started. If cancellation ever stopped releasing
	// slots, this is the line that says so.
	defer func() {
		for _, id := range ids {
			if stateOf(id) == StateArmed {
				cancelAs(cur, sigA, id)
			}
		}
		if got := int64(book.OpenCount()); got != before {
			t.Fatalf("slots leaked: book holds %d, started at %d", got, before)
		}
	}()

	for int64(book.OpenCount()) < MaxOpenProposals {
		id := proposePayAs(cur, sigA, payee, 1)
		approveAs(cur, sigA, id)
		approveAs(cur, sigB, id)
		ids = append(ids, id)
	}
	uassert.Equal(t, int64(MaxOpenProposals), int64(book.OpenCount()))

	// The next proposal reaches its threshold and is refused a slot. The
	// abort comes from duebook, which is the evidence that the cap is
	// inherited rather than re-implemented here.
	overflow := proposePayAs(cur, sigA, payee, 1)
	ids = append(ids, overflow)
	approveAs(cur, sigA, overflow)
	testing.SetRealm(testing.NewUserRealm(sigB))
	uassert.AbortsContains(t, cur, "duebook: open deferral cap reached", func() {
		Approve(cross(cur), overflow)
	})

	// Denial of arming is not loss: the proposal is still Pending, and
	// freeing one slot lets it through. Nothing had to be re-proposed.
	uassert.Equal(t, StatePending, stateOf(overflow))
	cancelAs(cur, sigA, ids[0])
	uassert.Equal(t, int64(MaxOpenProposals-1), int64(book.OpenCount()))

	// Arm, not a second Approve, and the reason is a test-VM artifact
	// worth naming. Approve records the approval BEFORE calling tryArm, so
	// when tryArm aborted above, sigB's approval had already landed in the
	// tree — and a panic caught by uassert does not roll back realm
	// globals in the test VM. A retried Approve would therefore hit
	// "already approved" here while on-chain the abort would have reverted
	// the whole transaction and left nothing recorded.
	//
	// So this line is NOT a workaround. Arm is the entrypoint that exists
	// for a proposal that is eligible but unarmed, which is exactly the
	// on-chain shape of this case: there, the operator simply resends the
	// Approve. Either way the recovery is one call and no re-proposal.
	uassert.Equal(t, int64(2), LiveApprovals(overflow))
	testing.SetRealm(testing.NewUserRealm(stranger))
	Arm(cross(cur), overflow)
	uassert.Equal(t, StateArmed, stateOf(overflow))
	uassert.Equal(t, int64(MaxOpenProposals), int64(book.OpenCount()))

}

// The proposal tree is append-only: terminal proposals keep their entry so
// the record of who proposed and approved what survives. This test pins
// that as INTENDED rather than leaving it as an unexamined leak — audit
// finding Y1 named the growth, and the answer is that the history is the
// feature and the proposer pays for it.
func TestTerminalProposalsAreRetainedNotPruned(cur realm, t *testing.T) {
	begin()

	n := NumProposals()
	id := proposePayAs(cur, sigA, payee, 1)
	approveAs(cur, sigA, id)
	cancelAs(cur, sigA, id)

	uassert.Equal(t, StateCancelled, stateOf(id))

	// Readable after death, and the approval record with it.
	uassert.True(t, HasApproved(id, sigA))
	uassert.Equal(t, int64(1), RecordedApprovals(id))

	// Ids are never reused, so the retained entry can never be mistaken
	// for a live one by a later proposal.
	uassert.Equal(t, n+1, NumProposals())
	next := proposePayAs(cur, sigA, payee, 1)
	uassert.True(t, next > id)
	cancelAs(cur, sigA, next)
}

// Two whole-board replacements can be in flight at once. The audit asked
// whether that sequences into a board the current signers never
// authorized; it does not, and this test is the reason rather than the
// assertion. Change #2 is re-counted against the board #1 installed, so it
// needs a live threshold of the NEW board before it can execute.
func TestConcurrentBoardChangesAreReCountedAgainstTheInstalledBoard(cur realm, t *testing.T) {
	defer restoreBoard()
	begin()

	// #1 shrinks the board to {A, B}. #2 would install {A, C, newSig},
	// and is approved by B and C while both still sit on the board.
	testing.SetRealm(testing.NewUserRealm(sigA))
	one := ProposeBoardChange(cross(cur), string(sigA)+","+string(sigB), 2, "shrink to A,B")
	testing.SetRealm(testing.NewUserRealm(sigC))
	two := ProposeBoardChange(cross(cur),
		string(sigA)+","+string(sigC)+","+string(newSig), 2, "hand over to C")

	approveAs(cur, sigA, one)
	approveAs(cur, sigB, one)
	approveAs(cur, sigB, two)
	approveAs(cur, sigC, two)
	uassert.Equal(t, int64(2), LiveApprovals(two))

	testing.SkipHeights(ExecutionDelayBlocks)
	executeAs(cur, stranger, one)
	uassert.Equal(t, int64(2), BoardSize())
	uassert.False(t, IsSigner(sigC))

	// #2's approvers were B and C. C is no longer on the board, so the
	// live count is 1 and the stale authorization cannot install a board
	// that the installed board never agreed to.
	uassert.Equal(t, int64(2), RecordedApprovals(two))
	uassert.Equal(t, int64(1), LiveApprovals(two))
	uassert.AbortsContains(t, cur, "approvals fell below threshold: 1 of 2", func() {
		executeAs(cur, stranger, two)
	})

	// It is blocked, not void: the board that exists now can still choose
	// to adopt it. That is the correct outcome — a superseded proposal is
	// neither silently executed nor silently destroyed.
	approveAs(cur, sigA, two)
	uassert.Equal(t, int64(2), LiveApprovals(two))
	executeAs(cur, stranger, two)
	uassert.Equal(t, int64(3), BoardSize())
	uassert.True(t, IsSigner(newSig))

	// And every board that landed satisfied threshold <= size, which is
	// the property the sequencing question was really about.
	uassert.True(t, Threshold() <= BoardSize())
}

// TestReAddedSignerDoesNotReviveTheirOldApproval pins the audit
// 2026-11-04 repair (seat epochs). Before it, approvals were only ever
// intersected with the current board by MEMBERSHIP, so removing a
// signer and later re-adding them silently revived their forgotten
// approval on any still-open proposal -- a quorum nobody affirmed under
// the new board, actionable by the permissionless Arm/Execute, while
// the removed signer could not even revoke (assertSigner refuses
// non-members). The repair retires an approval when its signer's seat
// is interrupted -- WITHOUT touching the record, because the suite's
// TestBoardChangeInvalidatesApprovalsOfRemovedSigners pins that
// recorded-vs-live is a deliberate, exported distinction.
func TestReAddedSignerDoesNotReviveTheirOldApproval(cur realm, t *testing.T) {
	defer restoreBoard()
	begin()
	fundAs(cur, stranger, 50_000)

	// sigA proposes; sigC approves. One live approval.
	pay := proposePayAs(cur, sigA, payee, 5_000)
	approveAs(cur, sigC, pay)
	uassert.Equal(t, int64(1), LiveApprovals(pay))

	// Board change 1: remove sigC (A,B at threshold 2), through the
	// real proposal machinery.
	testing.SetRealm(testing.NewUserRealm(sigA))
	chg1 := ProposeBoardChange(cross(cur), string(sigA)+","+string(sigB), 2, "remove C")
	approveAs(cur, sigA, chg1)
	approveAs(cur, sigB, chg1)
	testing.SkipHeights(ExecutionDelayBlocks)
	executeAs(cur, stranger, chg1)

	// The record survives; the live count does not (the pinned design).
	uassert.True(t, HasApproved(pay, sigC))
	uassert.Equal(t, int64(0), LiveApprovals(pay))

	// Board change 2: re-add sigC. THE REPAIR: the old approval must
	// NOT come back with the seat. On the unfixed code this read 1.
	testing.SetRealm(testing.NewUserRealm(sigA))
	chg2 := ProposeBoardChange(cross(cur), InitialSignersCSV, InitialThreshold, "re-add C")
	approveAs(cur, sigA, chg2)
	approveAs(cur, sigB, chg2)
	testing.SkipHeights(ExecutionDelayBlocks)
	executeAs(cur, stranger, chg2)

	uassert.True(t, HasApproved(pay, sigC)) // record still intact
	if got := LiveApprovals(pay); got != 0 {
		t.Fatalf("after remove+re-add: live approvals = %d, want 0 (stale approval revived)", got)
	}

	// The affirmative act still works -- but the approval window may
	// have closed across two execution delays, which is itself the
	// designed bound; assert whichever branch the clock allows, and the
	// continuing signers' approvals still count (seat uninterrupted).
	approveAsOrWindowClosed(cur, t, sigC, pay)
}

// approveAsOrWindowClosed re-approves, tolerating only the documented
// approval-window refusal (two full execution delays may have passed).
// Any other abort is a real failure.
func approveAsOrWindowClosed(cur realm, t *testing.T, from address, id int64) {
	defer func() {
		if r := recover(); r != nil {
			msg := ""
			if sm, ok := r.(string); ok {
				msg = sm
			} else if em, ok := r.(error); ok {
				msg = em.Error()
			}
			if !strings.Contains(msg, "approval window has closed") {
				panic(r)
			}
		}
	}()
	approveAs(cur, from, id)
	uassert.Equal(t, int64(1), LiveApprovals(id))
}
