package bountyboard

import (
	"testing"
)

// NOTE: first draft — written with the realm code, not yet compiled
// (toolchain install pending). Tests target the pure transition
// functions, so they need no coins and no realm-frame setup; if the
// v1.8 test runner wants a different signature, only the signatures
// change, not the cases.

// Test fixtures: valid-format g1 addresses (borrowed from live realms).
var (
	patronAddr   = address("g1qglhdzln0adn63e95gga9rntefhd6s6uw9e2zz")
	hunterAAddr  = address("g15w6pklrj3c9g4nfu6xav0gdk2fr903g95t60ga")
	hunterBAddr  = address("g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j")
	strangerAddr = address("g1w5lxq7snhstdd98dt5wef4e627raayeh8htpa0")
)

const (
	t0       = int64(1700000000)
	day      = int64(24 * 3600)
	reward   = int64(5000000) // 5 GNOT
	deadline = t0 + 7*day
)

func resetState() {
	bounties = make(map[int]*Bounty)
	nextBounty = 1
	hunters = make(map[address]*HunterStats)
	hunterOrder = nil
	totalPaid = 0
}

func expectPanic(t *testing.T, name string, f func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Errorf("%s: expected panic, got none", name)
		}
	}()
	f()
}

func postOne(t *testing.T) int {
	t.Helper()
	return postBounty(patronAddr, reward, "Fix the tavern roof", "Shingles leak over the bar.", deadline, t0)
}

func TestPostBountyValidation(cur realm, t *testing.T) {
	resetState()
	expectPanic(t, "dust bounty", func() {
		postBounty(patronAddr, minBounty-1, "x", "y", deadline, t0)
	})
	expectPanic(t, "empty title", func() {
		postBounty(patronAddr, reward, "", "y", deadline, t0)
	})
	expectPanic(t, "past deadline", func() {
		postBounty(patronAddr, reward, "x", "y", t0-1, t0)
	})
	id := postOne(t)
	if id != 1 {
		t.Fatalf("first bounty id = %d, want 1", id)
	}
	if got := escrowTotal(); got != reward {
		t.Fatalf("escrow after post = %d, want %d", got, reward)
	}
}

func TestHappyPathApprove(cur realm, t *testing.T) {
	resetState()
	id := postOne(t)
	claimBounty(hunterAAddr, id, t0+100)
	submitWork(hunterAAddr, id, "Roof patched, photos in the guild album.", t0+200)
	to, amount := approveBounty(patronAddr, id)
	if to != hunterAAddr || amount != reward {
		t.Fatalf("payout = (%s, %d), want hunter A and %d", to, amount, reward)
	}
	if b := bounties[id]; b.Status != StatusPaid || b.PaidByTimeout {
		t.Fatalf("status after approve = %d (timeout=%v)", b.Status, b.PaidByTimeout)
	}
	done, earned := HunterReputation(hunterAAddr)
	if done != 1 || earned != reward {
		t.Fatalf("reputation = (%d, %d), want (1, %d)", done, earned, reward)
	}
	if got := escrowTotal(); got != 0 {
		t.Fatalf("escrow after payout = %d, want 0", got)
	}
}

func TestClaimRules(cur realm, t *testing.T) {
	resetState()
	id := postOne(t)
	expectPanic(t, "patron self-claim", func() { claimBounty(patronAddr, id, t0) })
	expectPanic(t, "claim after deadline", func() { claimBounty(hunterAAddr, id, deadline) })
	claimBounty(hunterAAddr, id, t0+10)
	expectPanic(t, "double claim", func() { claimBounty(hunterBAddr, id, t0+20) })
	expectPanic(t, "stranger submits", func() { submitWork(strangerAddr, id, "done", t0+30) })
	expectPanic(t, "stranger approves", func() { approveBounty(strangerAddr, id) })
}

func TestTimeoutClaim(cur realm, t *testing.T) {
	resetState()
	id := postOne(t)
	claimBounty(hunterAAddr, id, t0)
	submitWork(hunterAAddr, id, "Done.", t0+100)
	expectPanic(t, "timeout too early", func() {
		claimTimeout(hunterAAddr, id, t0+100+reviewWindow)
	})
	to, amount := claimTimeout(hunterAAddr, id, t0+100+reviewWindow+1)
	if to != hunterAAddr || amount != reward {
		t.Fatalf("timeout payout = (%s, %d)", to, amount)
	}
	if !bounties[id].PaidByTimeout {
		t.Fatal("PaidByTimeout not set")
	}
}

func TestRejectAndResubmit(cur realm, t *testing.T) {
	resetState()
	id := postOne(t)
	claimBounty(hunterAAddr, id, t0)
	submitWork(hunterAAddr, id, "First attempt.", t0+100)
	expectPanic(t, "empty rejection reason", func() {
		rejectSubmission(patronAddr, id, "", t0+200)
	})
	rejectSubmission(patronAddr, id, "The patch still leaks on the left side.", t0+200)
	b := bounties[id]
	if b.Status != StatusClaimed || b.Hunter != hunterAAddr {
		t.Fatalf("after rejection: status=%d hunter=%s", b.Status, b.Hunter)
	}
	if b.LastRejection == "" {
		t.Fatal("rejection reason not recorded")
	}
	// The hunter revises within the fresh claim window and is paid.
	submitWork(hunterAAddr, id, "Re-shingled the left side too.", t0+300)
	if _, amount := approveBounty(patronAddr, id); amount != reward {
		t.Fatalf("payout after resubmission = %d", amount)
	}
}

func TestRejectTooManyReopensAndLocksCancel(cur realm, t *testing.T) {
	resetState()
	id := postOne(t)
	claimBounty(hunterAAddr, id, t0)
	now := t0
	for i := 0; i < maxRejections+1; i++ {
		now += 100
		submitWork(hunterAAddr, id, "Attempt.", now)
		now += 100
		rejectSubmission(patronAddr, id, "Not good enough.", now)
	}
	b := bounties[id]
	if b.Status != StatusOpen || b.Hunter != address("") {
		t.Fatalf("after too many rejections: status=%d hunter=%s", b.Status, b.Hunter)
	}
	if got := escrowTotal(); got != reward {
		t.Fatalf("escrow must stay locked, got %d", got)
	}
	expectPanic(t, "cancel after lock", func() { cancelBounty(patronAddr, id) })
	// ...but after the deadline the patron can still reclaim.
	if _, amount := reclaimExpired(patronAddr, id, deadline+1); amount != reward {
		t.Fatalf("reclaim after lock = %d, want %d", amount, reward)
	}
}

func TestClaimGoesStale(cur realm, t *testing.T) {
	resetState()
	id := postOne(t)
	claimBounty(hunterAAddr, id, t0)
	stale := t0 + claimWindow + 1
	expectPanic(t, "submit after stale", func() {
		submitWork(hunterAAddr, id, "Late work.", stale)
	})
	expectPanic(t, "expire too early", func() { expireClaim(id, t0+100) })
	expireClaim(id, stale)
	if b := bounties[id]; b.Status != StatusOpen {
		t.Fatalf("after expiry: status=%d, want open", b.Status)
	}
	claimBounty(hunterBAddr, id, stale+10) // a fresh hunter can take it
}

func TestCancelAndReclaim(cur realm, t *testing.T) {
	resetState()
	id := postOne(t)
	expectPanic(t, "stranger cancels", func() { cancelBounty(strangerAddr, id) })
	if _, amount := cancelBounty(patronAddr, id); amount != reward {
		t.Fatalf("cancel refund = %d", amount)
	}
	if got := escrowTotal(); got != 0 {
		t.Fatalf("escrow after cancel = %d", got)
	}

	resetState()
	id = postOne(t)
	claimBounty(hunterAAddr, id, t0)
	expectPanic(t, "reclaim before deadline", func() {
		reclaimExpired(patronAddr, id, deadline)
	})
	if _, amount := reclaimExpired(patronAddr, id, deadline+1); amount != reward {
		t.Fatalf("expired reclaim = %d", amount)
	}

	// A submitted bounty can never be reclaimed from under the hunter.
	resetState()
	id = postOne(t)
	claimBounty(hunterAAddr, id, t0)
	submitWork(hunterAAddr, id, "Done.", t0+50)
	expectPanic(t, "reclaim submitted", func() {
		reclaimExpired(patronAddr, id, deadline+1)
	})
}

func TestReleaseClaim(cur realm, t *testing.T) {
	resetState()
	id := postOne(t)
	claimBounty(hunterAAddr, id, t0)
	expectPanic(t, "stranger releases", func() { releaseClaim(strangerAddr, id) })
	releaseClaim(hunterAAddr, id)
	claimBounty(hunterBAddr, id, t0+10)
	if bounties[id].Hunter != hunterBAddr {
		t.Fatal("bounty not re-claimed by hunter B")
	}
}

func TestEscrowInvariantAcrossStates(cur realm, t *testing.T) {
	resetState()
	id1 := postOne(t)
	id2 := postBounty(patronAddr, 2*reward, "Second job", "Desc.", deadline, t0)
	id3 := postBounty(patronAddr, 3*reward, "Third job", "Desc.", deadline, t0)
	claimBounty(hunterAAddr, id2, t0)
	claimBounty(hunterBAddr, id3, t0)
	submitWork(hunterBAddr, id3, "Done.", t0+10)
	approveBounty(patronAddr, id3)
	// id1 open (1x) + id2 claimed (2x) remain in escrow; id3 paid out.
	if got, want := escrowTotal(), 3*reward; got != want {
		t.Fatalf("escrow = %d, want %d", got, want)
	}
	if totalPaid != 3*reward {
		t.Fatalf("totalPaid = %d, want %d", totalPaid, 3*reward)
	}
	_, _ = id1, id2
}
