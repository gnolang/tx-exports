package clauseledger

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetState() {
	nextID = 0
	agreements = avl.NewTree()
	byHumanID = avl.NewTree()
	totalLocked = 0
	totalSettled = 0
}

func TestFullAgreementEscrowLifecycle(cur realm, t *testing.T) {
	resetState()

	client := testutils.TestAddress("client")
	contractor := testutils.TestAddress("contractor")
	arbiter := testutils.TestAddress("arbiter")

	// Seed realm balance to simulate landed OriginSend coins for outbound escrow payouts.
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 5_000_000)))

	// 1. Client creates agreement with initial 1,000,000 ugnot escrow & clean clause.
	testing.SetRealm(testing.NewUserRealm(client))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))

	id := CreateAgreement(
		cross(cur),
		"Smart Contract Security Audit",
		contractor.String(),
		arbiter.String(),
		"Deliver full Gno security audit report and regression tests",
		"Contractor delivers audit report within 14 days. Liability is capped at total fees paid and IP transfers upon full escrow release.",
	)
	if id != "CL-0001" {
		t.Fatalf("expected CL-0001, got %s", id)
	}

	// 2. Client tops up escrow by +500,000 ugnot.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 500_000)))
	newEscrow := FundEscrow(cross(cur), id)
	if newEscrow != 1_500_000 {
		t.Fatalf("expected 1500000 ugnot escrow, got %d", newEscrow)
	}

	// 3. Digest mismatch rejected when signing.
	testing.SetRealm(testing.NewUserRealm(contractor))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "clauseledger: clause SHA-256 digest mismatch", func() {
		SignAgreement(cross(cur), id, "0000000000000000000000000000000000000000000000000000000000000000")
	})

	// 4. Counterparty signs using exact SHA-256 digest.
	agr := findAgreement(id)
	SignAgreement(cross(cur), id, agr.Report.DigestSHA256)
	if agr.Status != StatusActive {
		t.Fatalf("expected ACTIVE, got %s", agr.Status)
	}

	// 5. Counterparty submits deliverable.
	SubmitDeliverable(cross(cur), id, "https://github.com/example/audit-report", "Published 12-page security audit with 100% passing test suite.")
	if agr.Status != StatusDelivered {
		t.Fatalf("expected DELIVERED, got %s", agr.Status)
	}

	// 6. Client releases escrow and counterparty receives 1,500,000 ugnot.
	ro := banker.NewReadonlyBanker()
	beforeBal := ro.GetCoin(contractor, "ugnot")

	testing.SetRealm(testing.NewUserRealm(client))
	ReleaseEscrow(cross(cur), id)

	afterBal := ro.GetCoin(contractor, "ugnot")
	if afterBal-beforeBal != 1_500_000 {
		t.Fatalf("expected contractor balance delta 1500000, got %d", afterBal-beforeBal)
	}
	if agr.Status != StatusCompleted || agr.EscrowUgnot != 0 || agr.ReleasedUgnot != 1_500_000 {
		t.Fatalf("unexpected settled state: status=%s escrow=%d released=%d", agr.Status, agr.EscrowUgnot, agr.ReleasedUgnot)
	}
	stats := ComputeStats()
	if stats.LockedEscrow != 0 || stats.TotalSettled != 1_500_000 || stats.CompletedCount != 1 {
		t.Fatalf("unexpected stats: %+v", stats)
	}
}

func TestDisputeAndArbiterResolution(cur realm, t *testing.T) {
	resetState()

	client := testutils.TestAddress("client2")
	contractor := testutils.TestAddress("contractor2")
	arbiter := testutils.TestAddress("arbiter2")
	outsider := testutils.TestAddress("outsider")

	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 2_000_000)))

	testing.SetRealm(testing.NewUserRealm(client))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 800_000)))

	id := CreateAgreement(
		cross(cur),
		"High-Risk SaaS Retainer",
		contractor.String(),
		arbiter.String(),
		"Deliver API integration",
		"Vendor assumes unlimited liability, agrees to terminate at any time without notice, and accepts net 90 payment.",
	)

	agr := findAgreement(id)
	if agr.Report.Score < 35 {
		t.Fatalf("expected HIGH/CRITICAL risk score >= 35, got %d", agr.Report.Score)
	}

	testing.SetRealm(testing.NewUserRealm(contractor))
	testing.SetOriginSend(chain.Coins{})
	SignAgreement(cross(cur), id, agr.Report.DigestSHA256)

	// Client raises dispute.
	testing.SetRealm(testing.NewUserRealm(client))
	RaiseDispute(cross(cur), id, "Milestone missed deadline by 20 days with no deliverable.")
	if agr.Status != StatusDisputed {
		t.Fatalf("expected DISPUTED, got %s", agr.Status)
	}

	// Outsider cannot resolve dispute.
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "clauseledger: only the designated arbiter may resolve a dispute", func() {
		ResolveDispute(cross(cur), id, "Unauthorized ruling", false)
	})

	// Arbiter resolves with refund to client.
	ro := banker.NewReadonlyBanker()
	beforeClient := ro.GetCoin(client, "ugnot")

	testing.SetRealm(testing.NewUserRealm(arbiter))
	ResolveDispute(cross(cur), id, "No verifiable delivery evidence provided; full refund ordered.", false)

	afterClient := ro.GetCoin(client, "ugnot")
	if afterClient-beforeClient != 800_000 {
		t.Fatalf("expected client refund 800000, got %d", afterClient-beforeClient)
	}
	if agr.Status != StatusResolvedRefunded || agr.RefundedUgnot != 800_000 {
		t.Fatalf("expected RESOLVED_REFUNDED with 800000 refunded, got %s (%d)", agr.Status, agr.RefundedUgnot)
	}
}

func TestCancelDraftRefundsClient(cur realm, t *testing.T) {
	resetState()

	client := testutils.TestAddress("cancel_client")
	contractor := testutils.TestAddress("cancel_contractor")
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))

	testing.SetRealm(testing.NewUserRealm(client))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 400_000)))
	id := CreateAgreement(cross(cur), "Draft NDA", contractor.String(), "", "Sign mutual NDA", "Standard mutual confidentiality clause.")

	ro := banker.NewReadonlyBanker()
	before := ro.GetCoin(client, "ugnot")
	testing.SetOriginSend(chain.Coins{})
	CancelDraft(cross(cur), id)
	after := ro.GetCoin(client, "ugnot")

	if after-before != 400_000 {
		t.Fatalf("expected 400000 ugnot refund on cancel, got %d", after-before)
	}
	if findAgreement(id).Status != StatusCancelled {
		t.Fatalf("expected CANCELLED")
	}
}

// Security regression test (effective-gno.md § Verifying inbound Coin payments):
// Proves an intermediate/ephemeral code realm (maketx run) cannot spoof OriginSend
// to register or fund escrowed deposits without coins actually landing in ClauseLedger.
func TestEscrowRejectsIntermediateCodeRealm(cur realm, t *testing.T) {
	resetState()

	contractor := testutils.TestAddress("victim_contractor")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/wrapper"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 9_999_999)))

	uassert.AbortsWithMessage(t, cur, "clauseledger: escrow funding requires a direct user call (EOA)", func() {
		CreateAgreement(
			cross(cur),
			"Spoofed Escrow Attack",
			contractor.String(),
			"",
			"Malicious milestone",
			"Standard clause text.",
		)
	})
}

func TestRenderRoutesAndMarkdownSanitization(cur realm, t *testing.T) {
	resetState()

	client := testutils.TestAddress("render_client")
	contractor := testutils.TestAddress("render_contractor")

	testing.SetRealm(testing.NewUserRealm(client))
	testing.SetOriginSend(chain.Coins{})
	id := CreateAgreement(
		cross(cur),
		"Audit | [Click](javascript:alert(1))",
		contractor.String(),
		"",
		"Milestone #1",
		"Client retains unlimited liability and may auto-renew.\n# Injected Heading",
	)

	home := Render("")
	if !strings.Contains(home, "ClauseLedger") || !strings.Contains(home, id) || !strings.Contains(home, "data:image/svg+xml;base64,") {
		t.Fatalf("home render missing expected dashboard elements")
	}

	detail := Render("agreement/" + id)
	if !strings.Contains(detail, "CL-01") || !strings.Contains(detail, "CL-04") {
		t.Fatalf("agreement detail missing expected risk findings CL-01 and CL-04")
	}
	if strings.Contains(detail, "javascript:alert(1)") {
		// Sanitized inline text must escape/neuter link syntax.
		if strings.Contains(detail, "[Click](javascript:alert(1))") {
			t.Fatalf("unsanitized markdown link found in rendered output")
		}
	}

	party := Render("party/" + client.String())
	if !strings.Contains(party, "Client") || !strings.Contains(party, id) {
		t.Fatalf("party view missing client agreement")
	}

	analyzer := Render("analyzer")
	if !strings.Contains(analyzer, "CL-10") {
		t.Fatalf("analyzer rulebook missing CL-10")
	}

	rawJSON := Render("json/" + id)
	if !strings.Contains(rawJSON, `"id":"CL-0001"`) || !strings.Contains(rawJSON, `"digest_sha256"`) {
		t.Fatalf("json route output invalid: %s", rawJSON)
	}
}
