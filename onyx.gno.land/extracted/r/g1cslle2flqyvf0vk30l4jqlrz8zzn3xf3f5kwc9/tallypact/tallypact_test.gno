package tallypact

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

var (
	testClient     = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testContractor = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	testArbiter1   = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	testArbiter2   = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	testArbiter3   = address("g1cslle2flqyvf0vk30l4jqlrz8zzn3xf3f5kwc9")
	validSHA256A   = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
	validSHA256B   = "a665a45920422f9d417e4867efdc4fb8a04a1f3fff1fa07e998e86f7f7a27ae3"
)

func resetState() {
	nextPactID = 1
	pacts = nil
	totalLocked = 0
	totalReleased = 0
	totalRefunded = 0
	disputesOpened = 0
	disputesSettled = 0
}

func TestHappyPathLifecycleAndRender(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	arbs := testArbiter1.String() + "," + testArbiter2.String() + "," + testArbiter3.String()

	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(DenomUgnot, 3000000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, 3000000)))
	testing.SetOriginCaller(testClient)
	id := CreatePact(
		cross(cur),
		testContractor,
		"Q4 Smart Contract Security Audit",
		"Full static analysis, fuzzing harness, and remediation sign-off.",
		"Threat Model,Final Audit Report",
		"1000000,2000000",
		arbs, 2, 100, 1000000,
	)
	if id != 1 || GetPactCount() != 1 {
		t.Fatalf("expected pact id 1, got %d (count %d)", id, GetPactCount())
	}
	if totalLocked != 3000000 {
		t.Fatalf("expected totalLocked=3000000, got %d", totalLocked)
	}

	b := banker.NewReadonlyBanker()
	beforeContractor := b.GetCoin(testContractor, DenomUgnot)

	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginCaller(testContractor)
	SubmitDeliverable(cross(cur), id, 0, "ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi", validSHA256A, "Threat model PDF committed")

	testing.SetOriginCaller(testClient)
	ApproveMilestone(cross(cur), id, 0)

	afterContractor := b.GetCoin(testContractor, DenomUgnot)
	if afterContractor-beforeContractor != 1000000 {
		t.Fatalf("expected contractor +1000000 ugnot, got +%d", afterContractor-beforeContractor)
	}
	if totalLocked != 2000000 || totalReleased != 1000000 {
		t.Fatalf("unexpected totals: locked=%d released=%d", totalLocked, totalReleased)
	}

	homeMD := Render("")
	if !strings.Contains(homeMD, "Q4 Smart Contract Security Audit") {
		t.Fatalf("home render missing pact title")
	}
	detailMD := Render("pact/1")
	if !strings.Contains(detailMD, "APPROVED") || !strings.Contains(detailMD, validSHA256A) {
		t.Fatalf("detail render missing APPROVED status or sha256 digest")
	}
	jsonOut := Render("json/pacts")
	if !strings.Contains(jsonOut, `"totalLockedUgnot":2000000`) || !strings.Contains(jsonOut, `"status":"APPROVED"`) {
		t.Fatalf("json/pacts missing expected accounting: %s", jsonOut)
	}
}

func TestDisputeQuorumReleaseToContractor(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	arbs := testArbiter1.String() + "," + testArbiter2.String() + "," + testArbiter3.String()

	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(DenomUgnot, 2500000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, 2500000)))
	testing.SetOriginCaller(testClient)
	id := CreatePact(cross(cur), testContractor, "Protocol Integration", "Spec", "Protocol Integration", "2500000", arbs, 2, 200, 0)

	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginCaller(testContractor)
	SubmitDeliverable(cross(cur), id, 0, "https://github.com/webinstudio-plugins/tallypact", validSHA256B, "PR merged with tests")

	testing.SetOriginCaller(testClient)
	OpenDispute(cross(cur), id, 0, "Gas benchmark exceeds 500k budget")

	b := banker.NewReadonlyBanker()
	beforeContractor := b.GetCoin(testContractor, DenomUgnot)

	testing.SetOriginCaller(testArbiter1)
	res1 := CastArbiterVote(cross(cur), id, 0, true, "Benchmark verified at 410k gas under limit")
	if res1 != "PENDING_QUORUM" {
		t.Fatalf("expected PENDING_QUORUM, got %s", res1)
	}

	testing.SetOriginCaller(testArbiter2)
	res2 := CastArbiterVote(cross(cur), id, 0, true, "Deliverable hash matches passing CI commit")
	if res2 != "RESOLVED_RELEASE" {
		t.Fatalf("expected RESOLVED_RELEASE, got %s", res2)
	}

	afterContractor := b.GetCoin(testContractor, DenomUgnot)
	if afterContractor-beforeContractor != 2500000 {
		t.Fatalf("expected contractor +2500000 ugnot, got +%d", afterContractor-beforeContractor)
	}
	if totalLocked != 0 || disputesOpened != 1 || disputesSettled != 1 {
		t.Fatalf("unexpected dispute totals: locked=%d opened=%d settled=%d", totalLocked, disputesOpened, disputesSettled)
	}
}

func TestDisputeQuorumRefundToClient(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	arbs := testArbiter1.String() + "," + testArbiter2.String() + "," + testArbiter3.String()

	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(DenomUgnot, 1500000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, 1500000)))
	testing.SetOriginCaller(testClient)
	id := CreatePact(cross(cur), testContractor, "Indexer Schema", "Spec", "Indexer Schema", "1500000", arbs, 2, 200, 0)

	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginCaller(testContractor)
	SubmitDeliverable(cross(cur), id, 0, "https://example.com/broken", validSHA256A, "Incomplete stub")

	testing.SetOriginCaller(testClient)
	OpenDispute(cross(cur), id, 0, "Submitted link contains empty stub without GraphQL resolvers")

	b := banker.NewReadonlyBanker()
	beforeClient := b.GetCoin(testClient, DenomUgnot)

	testing.SetOriginCaller(testArbiter1)
	if r := CastArbiterVote(cross(cur), id, 0, true, "Partial work present"); r != "PENDING_QUORUM" {
		t.Fatalf("expected PENDING_QUORUM, got %s", r)
	}
	testing.SetOriginCaller(testArbiter2)
	if r := CastArbiterVote(cross(cur), id, 0, false, "Missing required resolvers"); r != "PENDING_QUORUM" {
		t.Fatalf("expected PENDING_QUORUM, got %s", r)
	}
	testing.SetOriginCaller(testArbiter3)
	if r := CastArbiterVote(cross(cur), id, 0, false, "Deliverable fails spec acceptance criteria"); r != "RESOLVED_REFUND" {
		t.Fatalf("expected RESOLVED_REFUND, got %s", r)
	}

	afterClient := b.GetCoin(testClient, DenomUgnot)
	if afterClient-beforeClient != 1500000 {
		t.Fatalf("expected client refund +1500000 ugnot, got +%d", afterClient-beforeClient)
	}
	if totalRefunded != 1500000 || totalLocked != 0 {
		t.Fatalf("unexpected refund state: refunded=%d locked=%d", totalRefunded, totalLocked)
	}
}

func TestExpiredRefundProtectsSubmittedMilestones(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(DenomUgnot, 4000000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, 4000000)))
	testing.SetOriginCaller(testClient)
	id := CreatePact(cross(cur), testContractor, "Multi Phase", "Spec", "Design Spec,Full Build", "1500000,2500000", "", 0, 20, 0)

	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginCaller(testContractor)
	SubmitDeliverable(cross(cur), id, 0, "https://example.com/spec.pdf", validSHA256A, "Spec delivered on time")

	testing.SkipHeights(25)

	b := banker.NewReadonlyBanker()
	beforeClient := b.GetCoin(testClient, DenomUgnot)

	testing.SetOriginCaller(testClient)
	refunded := ClaimExpiredRefund(cross(cur), id)
	if refunded != 2500000 {
		t.Fatalf("expected only PENDING milestone 1 refunded (2500000), got %d", refunded)
	}
	afterClient := b.GetCoin(testClient, DenomUgnot)
	if afterClient-beforeClient != 2500000 {
		t.Fatalf("client coin delta mismatch: %d", afterClient-beforeClient)
	}
	if pacts[0].Milestones[0].Status != StatusSubmitted || totalLocked != 1500000 {
		t.Fatalf("submitted milestone was not protected: status=%s locked=%d", pacts[0].Milestones[0].Status.String(), totalLocked)
	}
}

func TestRejectsInvalidDepositAndBadSHA256(cur realm, t *testing.T) {
	resetState()
	if isValidSHA256Hex("short") || isValidSHA256Hex(strings.Repeat("z", 64)) || !isValidSHA256Hex(validSHA256A) {
		t.Fatalf("SHA-256 validation check failed")
	}

	realmAddr := cur.Address()
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(DenomUgnot, 500)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, 500)))
	testing.SetOriginCaller(testClient)
	err := revive(func() {
		CreatePact(cross(cur), testContractor, "Bad Deposit", "Mismatch", "M1", "1000", "", 0, 50, 0)
	})
	if err == nil {
		t.Fatalf("expected panic on mismatched ugnot deposit")
	}
}

func TestRejectsUnauthorizedCallsAndDoubleVote(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	arbs := testArbiter1.String() + "," + testArbiter2.String()

	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(DenomUgnot, 1000000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, 1000000)))
	testing.SetOriginCaller(testClient)
	id := CreatePact(cross(cur), testContractor, "Auth Guard Test", "Spec", "M1", "1000000", arbs, 2, 100, 0)

	// Non-contractor cannot submit deliverable
	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginCaller(testClient)
	if err := revive(func() {
		SubmitDeliverable(cross(cur), id, 0, "https://example.com/a", validSHA256A, "spoof")
	}); err == nil {
		t.Fatalf("expected panic when non-contractor submits deliverable")
	}

	// Contractor submits valid deliverable
	testing.SetOriginCaller(testContractor)
	SubmitDeliverable(cross(cur), id, 0, "https://example.com/a", validSHA256A, "real")

	// Contractor cannot self-approve
	if err := revive(func() {
		ApproveMilestone(cross(cur), id, 0)
	}); err == nil {
		t.Fatalf("expected panic when contractor tries to approve own milestone")
	}

	// Open dispute and reject duplicate arbiter vote + non-arbiter vote
	testing.SetOriginCaller(testClient)
	OpenDispute(cross(cur), id, 0, "Audit check failed")

	testing.SetOriginCaller(testArbiter1)
	if r := CastArbiterVote(cross(cur), id, 0, true, "First vote"); r != "PENDING_QUORUM" {
		t.Fatalf("expected PENDING_QUORUM, got %s", r)
	}
	if err := revive(func() {
		CastArbiterVote(cross(cur), id, 0, true, "Double vote attempt")
	}); err == nil {
		t.Fatalf("expected panic on duplicate arbiter vote")
	}
	testing.SetOriginCaller(testClient)
	if err := revive(func() {
		CastArbiterVote(cross(cur), id, 0, false, "Client impersonating arbiter")
	}); err == nil {
		t.Fatalf("expected panic when non-arbiter tries to vote")
	}
}

func TestRejectsDoubleApprovalAndEarlyExpiry(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(DenomUgnot, 1000000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, 1000000)))
	testing.SetOriginCaller(testClient)
	id := CreatePact(cross(cur), testContractor, "Double Spend Guard", "Spec", "M1", "1000000", "", 0, 50, 0)

	// Cannot claim expired refund before deadline height
	testing.SetOriginSend(chain.Coins{})
	if err := revive(func() {
		ClaimExpiredRefund(cross(cur), id)
	}); err == nil {
		t.Fatalf("expected panic when claiming refund before deadline height")
	}

	// Submit and approve once
	testing.SetOriginCaller(testContractor)
	SubmitDeliverable(cross(cur), id, 0, "https://example.com/done", validSHA256B, "done")
	testing.SetOriginCaller(testClient)
	ApproveMilestone(cross(cur), id, 0)

	// Second approval must fail
	if err := revive(func() {
		ApproveMilestone(cross(cur), id, 0)
	}); err == nil {
		t.Fatalf("expected panic on double milestone approval")
	}
}

func TestRenderStatsAndUnknownRoute(t *testing.T) {
	stats := Render("stats")
	if !strings.Contains(stats, "TallyPact Protocol Accounting") {
		t.Fatalf("stats render missing heading: %s", stats)
	}
	notFound := Render("pact/9999")
	if !strings.Contains(notFound, "Pact Not Found") {
		t.Fatalf("expected Pact Not Found, got: %s", notFound)
	}
	jsonNF := Render("json/pact/9999")
	if jsonNF != `{"error":"pact_not_found"}` {
		t.Fatalf("unexpected json 404: %s", jsonNF)
	}
}
