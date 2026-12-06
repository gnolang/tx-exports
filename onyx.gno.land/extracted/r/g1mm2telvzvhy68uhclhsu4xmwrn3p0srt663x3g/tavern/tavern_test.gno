package tavern

import (
	"strings"
	"testing"
)

// NOTE: these tests exercise the internal state machine (postBounty,
// submitWork, approveSubmission, rejectSubmission, cancelBounty) with
// explicit caller addresses. The money movement (banker sends) lives in
// the exported wrappers and is covered by a filetest once the toolchain
// can run on this machine; see README.md "Day 1 blockers".

var (
	poster  = address("g1mm2telvzvhy68uhclhsu4xmwrn3p0srt663x3g")
	hunter1 = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	hunter2 = address("g1v6jxf0a6svet2p3aglnsnu3tn8r0n7ctw03std")
)

func reset() {
	bounties = nil
	submissions = nil
	nextBountyID = 1
	totalEscrowed = 0
}

func mustPanic(t *testing.T, f func()) {
	t.Helper()
	defer func() {
		if r := recover(); r == nil {
			t.Fatalf("expected panic, got none")
		}
	}()
	f()
}

func TestPostBounty(t *testing.T) {
	reset()
	id := postBounty(poster, 2000000, "Fix the tavern sign", "Repaint the wooden sign by the door.", 1000, 100)
	if id != 1 {
		t.Fatalf("first bounty id = %d, want 1", id)
	}
	id2 := postBounty(poster, 1000000, "Sweep the floor", "", 1000, 100)
	if id2 != 2 {
		t.Fatalf("second bounty id = %d, want 2", id2)
	}
	if BountyCount() != 2 {
		t.Fatalf("BountyCount() = %d, want 2", BountyCount())
	}
	if EscrowTotal() != 3000000 {
		t.Fatalf("EscrowTotal() = %d, want 3000000", EscrowTotal())
	}
	if !strings.Contains(ListBounties(), "Fix the tavern sign") {
		t.Fatalf("ListBounties() missing first bounty: %q", ListBounties())
	}
	got := GetBounty(1)
	if !strings.HasPrefix(got, "1|") || !strings.Contains(got, "|open|2000000|0|") {
		t.Fatalf("GetBounty(1) = %q, want open bounty with 2000000 ugnot, 0 submissions", got)
	}
}

func TestPostBountyValidation(t *testing.T) {
	reset()
	mustPanic(t, func() { postBounty(poster, 999999, "Too cheap", "", 1000, 100) })
	mustPanic(t, func() { postBounty(poster, 1000000, "", "", 1000, 100) })
	mustPanic(t, func() { postBounty(poster, 1000000, strings.Repeat("x", 121), "", 1000, 100) })
	mustPanic(t, func() { postBounty(poster, 1000000, "Too short-lived", "", 99, 100) })
	mustPanic(t, func() { postBounty(poster, 1000000, "Too long-lived", "", 1000001, 100) })
	if BountyCount() != 0 {
		t.Fatalf("failed posts must not create bounties, count = %d", BountyCount())
	}
}

func TestSubmitAndApprove(t *testing.T) {
	reset()
	id := postBounty(poster, 2000000, "Fix the tavern sign", "", 1000, 100)
	submitWork(hunter1, id, "https://example.com/proof-photo.jpg", 100)
	submitWork(hunter2, id, "https://example.com/other-proof.jpg", 100)
	if submissionCount(id) != 2 {
		t.Fatalf("submissionCount = %d, want 2 (multiple hunters allowed)", submissionCount(id))
	}
	if !strings.Contains(GetSubmissions(id), "example.com/proof-photo.jpg") {
		t.Fatalf("GetSubmissions missing proof: %q", GetSubmissions(id))
	}
	to, amount := approveSubmission(poster, id, hunter1, 100)
	if to != hunter1 || amount != 2000000 {
		t.Fatalf("approve payout = (%v, %d), want (hunter1, 2000000)", to, amount)
	}
	if mustBounty(id).Status != statusPaid {
		t.Fatalf("status after approve = %q, want paid", mustBounty(id).Status)
	}
	if EscrowTotal() != 0 {
		t.Fatalf("EscrowTotal after approve = %d, want 0", EscrowTotal())
	}
	// Paid bounties take no more submissions and cannot be approved again.
	mustPanic(t, func() { submitWork(hunter2, id, "late proof", 100) })
	mustPanic(t, func() { approveSubmission(poster, id, hunter2, 100) })
}

func TestSubmitGuards(t *testing.T) {
	reset()
	id := postBounty(poster, 1000000, "Sweep the floor", "", 1000, 100)
	mustPanic(t, func() { submitWork(poster, id, "I did my own task", 100) })
	mustPanic(t, func() { submitWork(hunter1, id, "", 100) })
	mustPanic(t, func() { submitWork(hunter1, 999, "no such bounty", 100) })
	submitWork(hunter1, id, "proof one", 100)
	mustPanic(t, func() { submitWork(hunter1, id, "proof twice", 100) })
	// Only the poster approves; approving a hunter with no submission fails.
	mustPanic(t, func() { approveSubmission(hunter1, id, hunter1, 100) })
	mustPanic(t, func() { approveSubmission(poster, id, hunter2, 100) })
}

func TestRejectReopens(t *testing.T) {
	reset()
	id := postBounty(poster, 1000000, "Sweep the floor", "", 1000, 100)
	submitWork(hunter1, id, "proof one", 100)
	rejectSubmission(poster, id, hunter1, 100)
	if mustBounty(id).Status != statusOpen {
		t.Fatalf("status after rejecting the only submission = %q, want open", mustBounty(id).Status)
	}
	if submissionCount(id) != 0 {
		t.Fatalf("submissionCount after reject = %d, want 0", submissionCount(id))
	}
	// Hunter may submit again after a rejection.
	submitWork(hunter1, id, "better proof", 100)
	if mustBounty(id).Status != statusSubmitted {
		t.Fatalf("status after resubmit = %q, want submitted", mustBounty(id).Status)
	}
	mustPanic(t, func() { rejectSubmission(hunter2, id, hunter1, 100) })
}

func TestCancelRefunds(t *testing.T) {
	reset()
	id := postBounty(poster, 2000000, "Fix the tavern sign", "", 1000, 100)
	submitWork(hunter1, id, "proof one", 100)
	to, amount := cancelBounty(poster, id, 100)
	if to != poster || amount != 2000000 {
		t.Fatalf("cancel refund = (%v, %d), want (poster, 2000000)", to, amount)
	}
	if mustBounty(id).Status != statusCancelled {
		t.Fatalf("status after cancel = %q, want cancelled", mustBounty(id).Status)
	}
	if EscrowTotal() != 0 {
		t.Fatalf("EscrowTotal after cancel = %d, want 0", EscrowTotal())
	}
	mustPanic(t, func() { cancelBounty(poster, id, 100) })
	mustPanic(t, func() { submitWork(hunter1, id, "too late", 100) })
}

func TestCancelGuards(t *testing.T) {
	reset()
	id := postBounty(poster, 1000000, "Sweep the floor", "", 1000, 100)
	mustPanic(t, func() { cancelBounty(hunter1, id, 100) })
	mustPanic(t, func() { cancelBounty(poster, 999, 100) })
	// A paid bounty cannot be cancelled (refund would double-pay).
	submitWork(hunter1, id, "proof", 100)
	approveSubmission(poster, id, hunter1, 100)
	mustPanic(t, func() { cancelBounty(poster, id, 100) })
}

func TestRender(t *testing.T) {
	reset()
	if !strings.Contains(Render(""), "No open bounties") {
		t.Fatalf("empty Render() = %q, want the empty-board line", Render(""))
	}
	postBounty(poster, 1000000, "Sweep the floor", "", 1000, 100)
	if !strings.Contains(Render(""), "Sweep the floor") || !strings.Contains(Render(""), "1000000 ugnot") {
		t.Fatalf("Render() missing bounty: %q", Render(""))
	}
	if !strings.Contains(Render(""), "expires at block 1100") {
		t.Fatalf("Render() missing expiry: %q", Render(""))
	}
}

func TestExpiryRefund(t *testing.T) {
	reset()
	// Posted at block 100, lives 500 blocks, expires at 600.
	id := postBounty(poster, 2000000, "Fix the tavern sign", "", 500, 100)
	if mustBounty(id).ExpiresAt != 600 {
		t.Fatalf("ExpiresAt = %d, want 600", mustBounty(id).ExpiresAt)
	}
	submitWork(hunter1, id, "proof one", 200)
	// Before expiry nothing can expire it, and the bounty still works.
	mustPanic(t, func() { expireBounty(hunter2, id, 599) })
	to, amount := cancelBounty(poster, id, 599)
	if to != poster || amount != 2000000 {
		t.Fatalf("cancel before expiry = (%v, %d), want (poster, 2000000)", to, amount)
	}
	// Re-post and let it expire.
	reset()
	id = postBounty(poster, 2000000, "Fix the tavern sign", "", 500, 100)
	submitWork(hunter1, id, "proof one", 200)
	// At/after expiry: no more submissions, approvals, or cancels.
	mustPanic(t, func() { submitWork(hunter2, id, "too late", 600) })
	mustPanic(t, func() { approveSubmission(poster, id, hunter1, 600) })
	mustPanic(t, func() { cancelBounty(poster, id, 600) })
	// Anyone (not just the poster) can expire it and refund the poster.
	to, amount = expireBounty(hunter2, id, 600)
	if to != poster || amount != 2000000 {
		t.Fatalf("expire refund = (%v, %d), want (poster, 2000000)", to, amount)
	}
	if mustBounty(id).Status != statusExpired {
		t.Fatalf("status after expire = %q, want expired", mustBounty(id).Status)
	}
	if EscrowTotal() != 0 {
		t.Fatalf("EscrowTotal after expire = %d, want 0", EscrowTotal())
	}
	// An expired bounty is closed for good.
	mustPanic(t, func() { expireBounty(hunter2, id, 700) })
	mustPanic(t, func() { cancelBounty(poster, id, 700) })
	mustPanic(t, func() { submitWork(hunter1, id, "way too late", 700) })
}

func TestApproveBeforeExpiry(t *testing.T) {
	reset()
	id := postBounty(poster, 1000000, "Sweep the floor", "", 500, 100)
	submitWork(hunter1, id, "proof", 200)
	// Approving one block before expiry still works.
	to, amount := approveSubmission(poster, id, hunter1, 599)
	if to != hunter1 || amount != 1000000 {
		t.Fatalf("approve at 599 = (%v, %d), want (hunter1, 1000000)", to, amount)
	}
	// A second bounty approved exactly at its expiry height fails.
	reset()
	id = postBounty(poster, 1000000, "Sweep the floor", "", 500, 100)
	submitWork(hunter1, id, "proof", 200)
	mustPanic(t, func() { approveSubmission(poster, id, hunter1, 600) })
}

func TestRenderSanitizesTitles(t *testing.T) {
	reset()
	postBounty(poster, 1000000, "# Evil\n[click me](https://example.com/evil)", "", 1000, 100)
	out := Render("")
	if strings.Contains(out, "[click me](") || strings.Contains(out, "# Evil") {
		t.Fatalf("Render() leaked raw markdown from a title: %q", out)
	}
	if !strings.Contains(out, "Evil") || !strings.Contains(out, "click me") {
		t.Fatalf("Render() lost the title text while sanitizing: %q", out)
	}
}
