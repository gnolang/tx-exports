package milestone_vault

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"
)

func resetVaultState() {
	nextDealID = 1
	deals = make([]*Deal, 0)
	dealsByID = make(map[uint64]*Deal)
	totalLockedUgnot = 0
	totalReleasedUgnot = 0
	totalRefundedUgnot = 0
}

func testAddr(seed string) address {
	// Deterministic valid Gno test addresses built via runtime package addresses.
	return chain.PackageAddress("gno.land/r/test/" + seed)
}

func TestHappyPathAndBalances(cur realm, t *testing.T) {
	resetVaultState()

	pkgAddr := chain.PackageAddress(RealmPath)
	client := testAddr("client1")
	contributor := testAddr("contrib1")

	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: DenomUgnot, Amount: 10_000_000}})
	b := banker.NewReadonlyBanker()
	contribBefore := b.GetCoins(contributor).AmountOf(DenomUgnot)

	testing.SetRealm(testing.NewUserRealm(client))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 3_000_000}})
	dealID := CreateDeal(
		cross(cur),
		contributor,
		"Smart Contract Security Review",
		"Threat Model,Final Audit",
		"1000000,2000000",
		72,
	)

	if dealID != 1 {
		t.Fatalf("expected dealID 1, got %d", dealID)
	}
	if totalLockedUgnot != 3_000_000 {
		t.Fatalf("expected 3000000 locked, got %d", totalLockedUgnot)
	}

	// Contributor submits milestone 0.
	testing.SetRealm(testing.NewUserRealm(contributor))
	testing.SetOriginSend(nil)
	SubmitMilestone(cross(cur), dealID, 0, "https://github.com/org/repo/pull/1", "Completed threat model")

	// Client approves milestone 0.
	testing.SetRealm(testing.NewUserRealm(client))
	ApproveMilestone(cross(cur), dealID, 0)

	contribMid := b.GetCoins(contributor).AmountOf(DenomUgnot)
	if contribMid-contribBefore != 1_000_000 {
		t.Fatalf("expected 1000000 released on milestone 0, got %d", contribMid-contribBefore)
	}
	if totalLockedUgnot != 2_000_000 || totalReleasedUgnot != 1_000_000 {
		t.Fatalf("unexpected accounting locked=%d released=%d", totalLockedUgnot, totalReleasedUgnot)
	}

	// Contributor submits milestone 1, client approves, deal completes.
	testing.SetRealm(testing.NewUserRealm(contributor))
	SubmitMilestone(cross(cur), dealID, 1, "https://github.com/org/repo/releases/v1", "Published final audit")

	testing.SetRealm(testing.NewUserRealm(client))
	ApproveMilestone(cross(cur), dealID, 1)

	d := mustGetDeal(dealID)
	if d.Status != DealCompleted {
		t.Fatalf("expected COMPLETED status, got %s", d.Status)
	}
	if d.RemainingUgnot() != 0 {
		t.Fatalf("expected 0 remaining, got %d", d.RemainingUgnot())
	}
	contribAfter := b.GetCoins(contributor).AmountOf(DenomUgnot)
	if contribAfter-contribBefore != 3_000_000 {
		t.Fatalf("expected full 3000000 paid out, got %d", contribAfter-contribBefore)
	}

	home := Render("")
	if !strings.Contains(home, "Smart Contract Security Review") || !strings.Contains(home, "COMPLETED") {
		t.Fatalf("home render missing completed deal: %s", home)
	}
	detail := Render("1")
	if !strings.Contains(detail, "[##########]") || !strings.Contains(detail, "Published final audit") {
		t.Fatalf("detail render missing progress bar or summary: %s", detail)
	}
	stats := Render("stats")
	if !strings.Contains(stats, "completed_deals=1") || !strings.Contains(stats, "released_ugnot=3000000") {
		t.Fatalf("stats render mismatch: %s", stats)
	}
}

func TestRevisionLoopAndReSubmit(cur realm, t *testing.T) {
	resetVaultState()

	pkgAddr := chain.PackageAddress(RealmPath)
	client := testAddr("client2")
	contributor := testAddr("contrib2")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: DenomUgnot, Amount: 5_000_000}})

	testing.SetRealm(testing.NewUserRealm(client))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 500_000}})
	dealID := CreateDeal(cross(cur), contributor, "Docs Sprint", "API Docs", "500000", 24)

	testing.SetRealm(testing.NewUserRealm(contributor))
	testing.SetOriginSend(nil)
	SubmitMilestone(cross(cur), dealID, 0, "ipfs://draft1", "Initial draft")

	testing.SetRealm(testing.NewUserRealm(client))
	RequestChanges(cross(cur), dealID, 0, "Add CLI error code table")

	m := mustGetMilestone(mustGetDeal(dealID), 0)
	if m.Status != MilestoneChangesRequested || m.Feedback != "Add CLI error code table" {
		t.Fatalf("expected CHANGES_REQUESTED state with feedback, got %s / %s", m.Status, m.Feedback)
	}

	// Re-submit clears feedback and leads to approval.
	testing.SetRealm(testing.NewUserRealm(contributor))
	SubmitMilestone(cross(cur), dealID, 0, "ipfs://draft2", "Added error code table")

	testing.SetRealm(testing.NewUserRealm(client))
	ApproveMilestone(cross(cur), dealID, 0)

	if mustGetDeal(dealID).Status != DealCompleted {
		t.Fatalf("expected COMPLETED after revision approval")
	}
}

func TestExpiredRefundPaysOnlyRemainder(cur realm, t *testing.T) {
	resetVaultState()

	pkgAddr := chain.PackageAddress(RealmPath)
	client := testAddr("client3")
	contributor := testAddr("contrib3")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: DenomUgnot, Amount: 10_000_000}})

	b := banker.NewReadonlyBanker()
	clientBefore := b.GetCoins(client).AmountOf(DenomUgnot)

	testing.SetRealm(testing.NewUserRealm(client))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 4_000_000}})
	dealID := CreateDeal(cross(cur), contributor, "SDK Integration", "M1,M2", "1500000,2500000", 10)

	// Approve M1, leave M2 incomplete until after deadline.
	testing.SetRealm(testing.NewUserRealm(contributor))
	testing.SetOriginSend(nil)
	SubmitMilestone(cross(cur), dealID, 0, "https://example.com/m1", "M1 delivered")

	testing.SetRealm(testing.NewUserRealm(client))
	ApproveMilestone(cross(cur), dealID, 0)

	// Refund before deadline must panic.
	mustPanic(t, func() {
		RefundExpired(cross(cur), dealID)
	}, "expected pre-expiry refund to panic")

	// Advance chain clock past the 10-hour deadline.
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(11 * time.Hour)
	testing.SetContext(ctx)

	RefundExpired(cross(cur), dealID)

	d := mustGetDeal(dealID)
	if d.Status != DealRefunded || d.RefundedUgnot != 2_500_000 || totalLockedUgnot != 0 {
		t.Fatalf("expected REFUNDED 2500000 with 0 locked, got status=%s refunded=%d locked=%d", d.Status, d.RefundedUgnot, totalLockedUgnot)
	}
	clientAfter := b.GetCoins(client).AmountOf(DenomUgnot)
	if clientAfter-clientBefore != 2_500_000 {
		t.Fatalf("expected 2500000 refunded to client, got %d", clientAfter-clientBefore)
	}
}

func TestMutualCancelAndAuthorizationGuards(cur realm, t *testing.T) {
	resetVaultState()

	pkgAddr := chain.PackageAddress(RealmPath)
	client := testAddr("client4")
	contributor := testAddr("contrib4")
	outsider := testAddr("outsider")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: DenomUgnot, Amount: 5_000_000}})

	// Underfunded deposit rejected.
	testing.SetRealm(testing.NewUserRealm(client))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 900}})
	mustPanic(t, func() {
		CreateDeal(cross(cur), contributor, "Bad Deposit", "Task", "1000", 12)
	}, "expected underfunded CreateDeal to panic")

	// Valid deal created.
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 1_200_000}})
	dealID := CreateDeal(cross(cur), contributor, "Indexer Module", "Phase 1", "1200000", 48)

	// Outsider cannot submit or cancel.
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(nil)
	mustPanic(t, func() {
		SubmitMilestone(cross(cur), dealID, 0, "https://bad", "spoof")
	}, "expected outsider SubmitMilestone to panic")
	mustPanic(t, func() {
		CancelMutual(cross(cur), dealID)
	}, "expected outsider CancelMutual to panic")

	// First vote from contributor keeps deal ACTIVE.
	testing.SetRealm(testing.NewUserRealm(contributor))
	CancelMutual(cross(cur), dealID)
	if mustGetDeal(dealID).Status != DealActive {
		t.Fatalf("deal should stay active after single cancel signal")
	}

	// Client second vote cancels and refunds full 1,200,000 ugnot.
	b := banker.NewReadonlyBanker()
	clientBefore := b.GetCoins(client).AmountOf(DenomUgnot)
	testing.SetRealm(testing.NewUserRealm(client))
	CancelMutual(cross(cur), dealID)

	d := mustGetDeal(dealID)
	if d.Status != DealCancelled || d.RefundedUgnot != 1_200_000 {
		t.Fatalf("expected CANCELLED with 1200000 refund, got %s / %d", d.Status, d.RefundedUgnot)
	}
	clientAfter := b.GetCoins(client).AmountOf(DenomUgnot)
	if clientAfter-clientBefore != 1_200_000 {
		t.Fatalf("expected client refund 1200000, got %d", clientAfter-clientBefore)
	}
}

func mustPanic(t *testing.T, fn func(), msg string) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("%s", msg)
	}
}
