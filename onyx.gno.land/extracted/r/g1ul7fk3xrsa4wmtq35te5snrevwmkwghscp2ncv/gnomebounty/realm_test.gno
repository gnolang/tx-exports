package gnomebounty

import (
	"strings"
	"testing"

	"chain"
	"chain/banker"
)

// Test actors: deterministic fixture addresses (from the gno
// atomicswap test fixtures; they hold no real funds anywhere).
var (
	creatorAddr = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	workerAddr  = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	pkgAddr     = chain.PackageAddress("gno.land/r/demo/gnomebounty")
)

// NOTE on test style: the testing.Set* context setters are scoped to
// the frame that calls them — a change made inside a helper function
// reverts when the helper returns. Every Set* call therefore happens
// inline in the test body, never in a helper. (Verified empirically
// against gno v1.8.0; the official example suites follow the same
// pattern.)

func resetState() {
	bounties = map[uint64]*Bounty{}
	bountyIDs = nil
	bountyCount = 0
	totalLocked = 0
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, denom)
}

// expectAbort asserts fn aborts (a panic crossing a realm boundary)
// with a message containing substr. Uses the VM's revive builtin,
// the same mechanism as gno.land/p/nt/uassert.
func expectAbort(t *testing.T, name, substr string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Errorf("%s: expected abort containing %q, got none", name, substr)
		return
	}
	msg, ok := r.(string)
	if !ok {
		t.Errorf("%s: abort value is not a string: %v", name, r)
		return
	}
	if !strings.Contains(msg, substr) {
		t.Errorf("%s: abort %q does not contain %q", name, msg, substr)
	}
}

// TestFullLifecycle walks the whole tavern flow end to end:
// Create -> Claim (stake) -> Fulfill -> Disburse, checking state and
// coin movement at every step.
func TestFullLifecycle(cur realm, t *testing.T) {
	resetState()
	const reward = uint64(5_000_000)
	workerBal0 := balanceOf(workerAddr)

	// Create: the creator posts a bounty with the reward attached.
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: denom, Amount: int64(reward)}})
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: int64(reward)}})
	testing.SetOriginCaller(creatorAddr)
	id := CreateBounty(cross(cur), "Design the tavern sign", reward)
	if id != 1 {
		t.Fatalf("expected bounty id 1, got %d", id)
	}
	b := GetBounty(id)
	if b == nil {
		t.Fatal("bounty not stored")
	}
	if b.Status != StatusOpen || b.Creator != creatorAddr || b.Reward != reward {
		t.Fatalf("bad state after create: %+v", b)
	}
	if TotalLocked() != reward {
		t.Fatalf("locked = %d, want %d", TotalLocked(), reward)
	}

	// Stake: the worker claims it.
	testing.SetOriginCaller(workerAddr)
	ClaimBounty(cross(cur), id)
	b = GetBounty(id)
	if b.Status != StatusClaimed || b.Worker != workerAddr {
		t.Fatalf("bad state after claim: %+v", b)
	}

	// Fulfill: the worker submits proof.
	FulfillBounty(cross(cur), id, "ipfs://tavern-sign-v1")
	b = GetBounty(id)
	if b.Status != StatusFulfilled || b.Proof != "ipfs://tavern-sign-v1" {
		t.Fatalf("bad state after fulfill: %+v", b)
	}

	// Disburse: the creator releases the reward.
	testing.SetOriginCaller(creatorAddr)
	DisburseBounty(cross(cur), id)
	b = GetBounty(id)
	if b.Status != StatusCompleted {
		t.Fatalf("bad state after disburse: %+v", b)
	}
	if TotalLocked() != 0 {
		t.Fatalf("locked = %d, want 0", TotalLocked())
	}
	if got := balanceOf(workerAddr); got != workerBal0+int64(reward) {
		t.Fatalf("worker balance = %d, want %d", got, workerBal0+int64(reward))
	}
}

// TestCancelRefunds: an open bounty cancelled by its creator refunds
// the full locked reward.
func TestCancelRefunds(cur realm, t *testing.T) {
	resetState()
	const reward = uint64(2_500_000)

	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: denom, Amount: int64(reward)}})
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: int64(reward)}})
	testing.SetOriginCaller(creatorAddr)
	id := CreateBounty(cross(cur), "Brew 100 potions", reward)
	creatorBal0 := balanceOf(creatorAddr)

	CancelBounty(cross(cur), id)

	b := GetBounty(id)
	if b.Status != StatusCancelled {
		t.Fatalf("status = %d, want cancelled", b.Status)
	}
	if TotalLocked() != 0 {
		t.Fatalf("locked = %d, want 0", TotalLocked())
	}
	if got := balanceOf(creatorAddr); got != creatorBal0+int64(reward) {
		t.Fatalf("creator balance = %d, want refund to %d", got, creatorBal0+int64(reward))
	}
}

// TestGuards exercises the authorization and state-machine guards.
func TestGuards(cur realm, t *testing.T) {
	resetState()
	const reward = uint64(1_000_000)

	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: denom, Amount: int64(reward)}})
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: int64(reward)}})
	testing.SetOriginCaller(creatorAddr)
	id := CreateBounty(cross(cur), "Guard duty at the door", reward)

	// Creator cannot claim their own bounty.
	expectAbort(t, "self-claim", "creator cannot claim their own bounty",
		func() { ClaimBounty(cross(cur), id) })

	// Nobody can disburse before fulfillment.
	expectAbort(t, "early disburse", "not fulfilled yet",
		func() { DisburseBounty(cross(cur), id) })

	// Worker claims; a second claim must fail.
	testing.SetOriginCaller(workerAddr)
	ClaimBounty(cross(cur), id)
	expectAbort(t, "double claim", "not open for claims",
		func() { ClaimBounty(cross(cur), id) })

	// Creator cannot cancel once claimed.
	testing.SetOriginCaller(creatorAddr)
	expectAbort(t, "cancel after claim", "only an open bounty can be cancelled",
		func() { CancelBounty(cross(cur), id) })

	// Only the worker can fulfill.
	expectAbort(t, "fulfill by creator", "only the worker can fulfill",
		func() { FulfillBounty(cross(cur), id, "fake proof") })

	// Only the creator can disburse.
	testing.SetOriginCaller(workerAddr)
	FulfillBounty(cross(cur), id, "door guarded for 7 nights")
	expectAbort(t, "disburse by worker", "only the creator can disburse",
		func() { DisburseBounty(cross(cur), id) })

	// Happy ending still works after all the rejected attempts.
	testing.SetOriginCaller(creatorAddr)
	DisburseBounty(cross(cur), id)
	if GetBounty(id).Status != StatusCompleted {
		t.Fatal("bounty should be completed")
	}
}

// TestCreateValidation: empty titles, zero rewards and underfunded
// calls are rejected.
func TestCreateValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetOriginCaller(creatorAddr)
	expectAbort(t, "empty title", "title must not be empty",
		func() { CreateBounty(cross(cur), "  ", 1000) })
	expectAbort(t, "zero reward", "reward must be greater than zero",
		func() { CreateBounty(cross(cur), "Free work", 0) })

	// Declaring a reward larger than the ugnot actually sent.
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: 10}})
	expectAbort(t, "underfunded", "does not cover the declared reward",
		func() { CreateBounty(cross(cur), "Cheap lie", 1_000_000) })
}

// TestRenderSmoke: the board renders and lists posted bounties.
func TestRenderSmoke(cur realm, t *testing.T) {
	resetState()
	const reward = uint64(750_000)
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: denom, Amount: int64(reward)}})
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: int64(reward)}})
	testing.SetOriginCaller(creatorAddr)
	CreateBounty(cross(cur), "Paint the guild banner", reward)

	out := Render("")
	if out == "" {
		t.Fatal("empty board render")
	}
	found := false
	for _, id := range bountyIDs {
		if GetBounty(id).Title == "Paint the guild banner" {
			found = true
		}
	}
	if !found {
		t.Fatal("posted bounty missing from state")
	}
	if one := Render("bounty/1"); one == "" {
		t.Fatal("empty detail render")
	}
}
