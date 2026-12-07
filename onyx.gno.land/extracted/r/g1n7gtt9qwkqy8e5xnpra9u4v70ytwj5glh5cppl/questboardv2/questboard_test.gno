package questboardv2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strings"
	"testing"
)

// Valid bech32 test addresses (from the gno repo's own demo tests).
var (
	posterAddr = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	workerAddr = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	thirdAddr  = address("g1wdjkuer9wgc47h6lta047h6l56jtjc")
)

const testAmount = int64(5000000) // 5 GNOT in ugnot

// NOTE on test style: testing.SetRealm only takes effect for crossing calls
// made from the frame that called it, so every SetRealm / SetOriginSend
// below is written directly in the test body, immediately before the realm
// call it stages (the atomicswap demo tests follow the same rule). Calling
// a realm function through a same-package helper instead makes Previous()
// resolve to this package's code realm.

func resetState() {
	bounties = map[uint64]*Bounty{}
	bountyIDs = nil
	nextID = 1
}

func pkgAddr() address {
	return chain.PackageAddress("gno.land/r/g1n7gtt9qwkqy8e5xnpra9u4v70ytwj5glh5cppl/questboardv2")
}

// fundEscrow credits the realm account so payouts can settle (in the test
// VM the OriginSend envelope alone does not move the realm balance).
func fundEscrow(amount int64) {
	testing.IssueCoins(pkgAddr(), chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func ugnotBalance(cur realm, addr address) int64 {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	var total int64
	for _, c := range banker_.GetCoins(addr) {
		if c.Denom == "ugnot" {
			total += c.Amount
		}
	}
	return total
}

// expectPanic asserts that fn aborts (a crossing realm panic) with a
// message containing substr. Crossing aborts are NOT caught by Go's
// recover() — gno's revive() builtin is the catcher (same mechanism
// uassert.AbortsContains uses; uassert itself is not imported because
// outside the gno source tree the toolchain tries to download it from
// mainnet, which this VM cannot reach).
func expectPanic(t *testing.T, substr string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected abort containing %q, got none", substr)
	}
	msg := ""
	switch v := r.(type) {
	case string:
		msg = v
	case error:
		msg = v.Error()
	default:
		msg = "<non-string abort>"
	}
	if !strings.Contains(msg, substr) {
		t.Fatalf("abort %q does not contain %q", msg, substr)
	}
}

func TestHappyPath(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 10000
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	id := PostBounty(cross(cur), "Test bounty", "Do the test thing", deadline)
	fundEscrow(testAmount)
	if id != 1 {
		t.Fatalf("first bounty id = %d, want 1", id)
	}
	b := bounties[id]
	if b.Status != StatusOpen || b.Poster != posterAddr || b.Amount != testAmount {
		t.Fatalf("bad bounty after post: %+v", b)
	}
	if got := ugnotBalance(cur, workerAddr); got != 0 {
		t.Fatalf("worker balance before work = %d, want 0", got)
	}

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	Claim(cross(cur), id)
	if b.Status != StatusClaimed || b.Worker != workerAddr {
		t.Fatalf("bad bounty after claim: %+v", b)
	}

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	SubmitWork(cross(cur), id, "https://example.com/proof/1")
	if b.Status != StatusSubmitted || b.Proof != "https://example.com/proof/1" {
		t.Fatalf("bad bounty after submit: %+v", b)
	}

	testing.SetRealm(testing.NewUserRealm(posterAddr))
	Approve(cross(cur), id)
	if b.Status != StatusCompleted {
		t.Fatalf("status after approve = %v, want completed", b.Status)
	}
	if got := ugnotBalance(cur, workerAddr); got != testAmount {
		t.Fatalf("worker balance after approve = %d, want %d (escrow payout)", got, testAmount)
	}
	if GetCount() != 1 {
		t.Fatalf("GetCount() = %d, want 1", GetCount())
	}
}

func TestDoubleClaimRejected(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 10000
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	id := PostBounty(cross(cur), "Test bounty", "Do the test thing", deadline)
	fundEscrow(testAmount)

	// The poster cannot claim their own bounty.
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	expectPanic(t, "poster cannot claim", func() { Claim(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	Claim(cross(cur), id)

	// A second claim by anyone else must fail: the bounty is no longer open.
	testing.SetRealm(testing.NewUserRealm(thirdAddr))
	expectPanic(t, "not open", func() { Claim(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	expectPanic(t, "not open", func() { Claim(cross(cur), id) })

	if bounties[id].Worker != workerAddr {
		t.Fatalf("worker changed after double-claim attempts: %v", bounties[id].Worker)
	}
}

func TestCancelBeforeClaimRefunds(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 10000
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	id := PostBounty(cross(cur), "Test bounty", "Do the test thing", deadline)
	fundEscrow(testAmount)

	// Only the poster can cancel.
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	expectPanic(t, "only the poster can cancel", func() { Cancel(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(posterAddr))
	Cancel(cross(cur), id)
	if bounties[id].Status != StatusCancelled {
		t.Fatalf("status after cancel = %v, want cancelled", bounties[id].Status)
	}
	if got := ugnotBalance(cur, posterAddr); got != testAmount {
		t.Fatalf("poster balance after cancel = %d, want %d (refund)", got, testAmount)
	}

	// A cancelled bounty cannot be claimed.
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	expectPanic(t, "not open", func() { Claim(cross(cur), id) })
}

func TestExpiryRefund(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 5
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	id := PostBounty(cross(cur), "Test bounty", "Do the test thing", deadline)
	fundEscrow(testAmount)

	// Refund before the deadline must fail.
	testing.SetRealm(testing.NewUserRealm(thirdAddr))
	expectPanic(t, "has not passed yet", func() { RefundExpired(cross(cur), id) })

	// Advance the chain past the deadline. SkipHeights replaces the test
	// context, so the caller frame is re-staged afterwards.
	testing.SkipHeights(10)

	// Claiming is now closed too.
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	expectPanic(t, "deadline has passed", func() { Claim(cross(cur), id) })

	// Anyone may trigger the refund; the poster gets the escrow back.
	testing.SetRealm(testing.NewUserRealm(thirdAddr))
	RefundExpired(cross(cur), id)
	if bounties[id].Status != StatusRefunded {
		t.Fatalf("status after expiry refund = %v, want refunded", bounties[id].Status)
	}
	if got := ugnotBalance(cur, posterAddr); got != testAmount {
		t.Fatalf("poster balance after refund = %d, want %d", got, testAmount)
	}
}

func TestThirdPartyCannotApprove(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 10000
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	id := PostBounty(cross(cur), "Test bounty", "Do the test thing", deadline)
	fundEscrow(testAmount)

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	Claim(cross(cur), id)

	// Only the assigned worker can submit work.
	testing.SetRealm(testing.NewUserRealm(thirdAddr))
	expectPanic(t, "only the worker can submit", func() {
		SubmitWork(cross(cur), id, "https://example.com/fake")
	})
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	SubmitWork(cross(cur), id, "https://example.com/proof/1")

	// Neither a third party nor the worker can approve or reject.
	testing.SetRealm(testing.NewUserRealm(thirdAddr))
	expectPanic(t, "only the poster can approve", func() { Approve(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	expectPanic(t, "only the poster can approve", func() { Approve(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(thirdAddr))
	expectPanic(t, "only the poster can reject", func() { Reject(cross(cur), id) })

	if bounties[id].Status != StatusSubmitted {
		t.Fatalf("status changed by unauthorized calls: %v", bounties[id].Status)
	}
}

func TestRejectReturnsToClaimed(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 10000
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	id := PostBounty(cross(cur), "Test bounty", "Do the test thing", deadline)
	fundEscrow(testAmount)

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	Claim(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	SubmitWork(cross(cur), id, "https://example.com/proof/v1")

	testing.SetRealm(testing.NewUserRealm(posterAddr))
	Reject(cross(cur), id)
	b := bounties[id]
	if b.Status != StatusClaimed {
		t.Fatalf("status after reject = %v, want claimed", b.Status)
	}
	if b.Proof != "" {
		t.Fatalf("proof not cleared after reject: %q", b.Proof)
	}

	// The worker can redo the work and get paid on the second approval.
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	SubmitWork(cross(cur), id, "https://example.com/proof/v2")
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	Approve(cross(cur), id)
	if got := ugnotBalance(cur, workerAddr); got != testAmount {
		t.Fatalf("worker balance after redo+approve = %d, want %d", got, testAmount)
	}
}

func TestRejectAfterDeadlineRefunds(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 5
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	id := PostBounty(cross(cur), "Test bounty", "Do the test thing", deadline)
	fundEscrow(testAmount)

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	Claim(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	SubmitWork(cross(cur), id, "https://example.com/proof/late")

	// Submitted bounties are not refundable via RefundExpired...
	testing.SkipHeights(10)
	testing.SetRealm(testing.NewUserRealm(thirdAddr))
	expectPanic(t, "not refundable", func() { RefundExpired(cross(cur), id) })

	// ...but a poster reject after the deadline performs the refund.
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	Reject(cross(cur), id)
	if bounties[id].Status != StatusRefunded {
		t.Fatalf("status after late reject = %v, want refunded", bounties[id].Status)
	}
	if got := ugnotBalance(cur, posterAddr); got != testAmount {
		t.Fatalf("poster balance after late reject = %d, want %d", got, testAmount)
	}
}

func TestRenderEscapesUserStrings(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 10000
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	PostBounty(cross(cur),
		"# Pwned [click](https://evil.example) <script>",
		"line one\n## injected heading",
		deadline)

	board := Render("")
	if strings.Contains(board, "[click](https://evil.example)") {
		t.Fatalf("board contains unescaped markdown link:\n%s", board)
	}
	if strings.Contains(board, "<script>") {
		t.Fatalf("board contains unescaped HTML:\n%s", board)
	}
	if !strings.Contains(board, "## Open (1)") {
		t.Fatalf("board missing open section:\n%s", board)
	}

	detail := Render("1")
	if strings.Contains(detail, "## injected heading") {
		t.Fatalf("detail page contains injected heading:\n%s", detail)
	}
}

// --- v2 tests: ResolveSubmitted + SubmitWork deadline -----------------

func TestResolveSubmittedPaysWorkerAfterGrace(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 5
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	id := PostBounty(cross(cur), "Test bounty", "Do the test thing", deadline)
	fundEscrow(testAmount)

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	Claim(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	SubmitWork(cross(cur), id, "https://example.com/proof/on-time")

	// The poster goes silent. Advance past deadline + GraceBlocks.
	testing.SkipHeights(GraceBlocks + 10)

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	ResolveSubmitted(cross(cur), id)
	if bounties[id].Status != StatusCompleted {
		t.Fatalf("status after resolve = %v, want completed", bounties[id].Status)
	}
	if got := ugnotBalance(cur, workerAddr); got != testAmount {
		t.Fatalf("worker balance after resolve = %d, want %d (escrow payout)", got, testAmount)
	}
	if got := ugnotBalance(cur, posterAddr); got != 0 {
		t.Fatalf("poster balance after resolve = %d, want 0 (no refund)", got)
	}
}

func TestResolveSubmittedRevertsBeforeGrace(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 5
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	id := PostBounty(cross(cur), "Test bounty", "Do the test thing", deadline)
	fundEscrow(testAmount)

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	Claim(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	SubmitWork(cross(cur), id, "https://example.com/proof/on-time")

	// Before the deadline: far too early.
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	expectPanic(t, "has not passed yet", func() { ResolveSubmitted(cross(cur), id) })

	// Past the deadline but still inside the grace window: still too early.
	testing.SkipHeights(10)
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	expectPanic(t, "has not passed yet", func() { ResolveSubmitted(cross(cur), id) })

	if bounties[id].Status != StatusSubmitted {
		t.Fatalf("status changed by early resolve attempts: %v", bounties[id].Status)
	}
	if got := ugnotBalance(cur, workerAddr); got != 0 {
		t.Fatalf("worker paid by early resolve attempts: %d", got)
	}
}

func TestResolveSubmittedRevertsForNonWorker(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 5
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	id := PostBounty(cross(cur), "Test bounty", "Do the test thing", deadline)
	fundEscrow(testAmount)

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	Claim(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	SubmitWork(cross(cur), id, "https://example.com/proof/on-time")

	// Past the grace window: only the worker may resolve — not the poster,
	// not a third party.
	testing.SkipHeights(GraceBlocks + 10)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	expectPanic(t, "only the worker can resolve", func() { ResolveSubmitted(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(thirdAddr))
	expectPanic(t, "only the worker can resolve", func() { ResolveSubmitted(cross(cur), id) })

	if bounties[id].Status != StatusSubmitted {
		t.Fatalf("status changed by unauthorized resolve attempts: %v", bounties[id].Status)
	}
}

func TestResolveSubmittedRevertsWhenNotSubmitted(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 5
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	id := PostBounty(cross(cur), "Test bounty", "Do the test thing", deadline)
	fundEscrow(testAmount)

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	Claim(cross(cur), id)

	// Claimed but never submitted: nothing to resolve, even after grace.
	testing.SkipHeights(GraceBlocks + 10)
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	expectPanic(t, "no submitted work to resolve", func() { ResolveSubmitted(cross(cur), id) })

	if bounties[id].Status != StatusClaimed {
		t.Fatalf("status changed by resolve on claimed bounty: %v", bounties[id].Status)
	}
}

func TestSubmitWorkAfterDeadlineReverts(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 5
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	id := PostBounty(cross(cur), "Test bounty", "Do the test thing", deadline)
	fundEscrow(testAmount)

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	Claim(cross(cur), id)

	// The deadline passes with no submission: late work is refused, and a
	// late re-submit is refused too (no proof was ever recorded).
	testing.SkipHeights(10)
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	expectPanic(t, "submitted by the deadline", func() {
		SubmitWork(cross(cur), id, "https://example.com/proof/late")
	})

	b := bounties[id]
	if b.Status != StatusClaimed || b.Proof != "" {
		t.Fatalf("late submit changed the bounty: %+v", b)
	}
}

func TestRejectInsideWindowThenResolveBlocked(cur realm, t *testing.T) {
	resetState()
	deadline := runtime.ChainHeight() + 10000
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testAmount}})
	id := PostBounty(cross(cur), "Test bounty", "Do the test thing", deadline)
	fundEscrow(testAmount)

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	Claim(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	SubmitWork(cross(cur), id, "https://example.com/proof/v1")

	// Poster reject inside the window still works: back to Claimed, proof
	// cleared.
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	Reject(cross(cur), id)
	b := bounties[id]
	if b.Status != StatusClaimed || b.Proof != "" {
		t.Fatalf("bad bounty after in-window reject: %+v", b)
	}

	// With nothing submitted, the worker has nothing to resolve.
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	expectPanic(t, "no submitted work to resolve", func() { ResolveSubmitted(cross(cur), id) })

	// And the normal redo path still pays.
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	SubmitWork(cross(cur), id, "https://example.com/proof/v2")
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	Approve(cross(cur), id)
	if got := ugnotBalance(cur, workerAddr); got != testAmount {
		t.Fatalf("worker balance after redo+approve = %d, want %d", got, testAmount)
	}
}
