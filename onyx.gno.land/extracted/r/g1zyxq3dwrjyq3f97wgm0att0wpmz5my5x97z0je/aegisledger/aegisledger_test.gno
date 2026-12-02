package aegisledger

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/evidence"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetRealmForTest() {
	initState()
}

func setupCommittee(cur realm) (address, address, address, address) {
	r1 := testutils.TestAddress("reviewer_one")
	r2 := testutils.TestAddress("reviewer_two")
	r3 := testutils.TestAddress("reviewer_three")
	r4 := testutils.TestAddress("reviewer_four")

	testing.SetRealm(testing.NewUserRealm(genesisDeployer))
	AddReviewer(cross(cur), r1, "rev-1", "Independent verifier 1")
	AddReviewer(cross(cur), r2, "rev-2", "Independent verifier 2")
	AddReviewer(cross(cur), r3, "rev-3", "Independent verifier 3")
	AddReviewer(cross(cur), r4, "rev-4", "Independent verifier 4")
	return r1, r2, r3, r4
}

func TestGenesisSeparationAndVedaBenchmark(cur realm, t *testing.T) {
	resetRealmForTest()

	if ProtocolCount() != 4 || LiveProtocolCount() != 0 {
		t.Fatalf("expected 4 total / 0 live protocols, got %d / %d", ProtocolCount(), LiveProtocolCount())
	}
	if EvidenceCount() != 1 || LiveEvidenceCount() != 0 {
		t.Fatalf("expected 1 genesis / 0 live evidence, got %d / %d", EvidenceCount(), LiveEvidenceCount())
	}
	if !strings.HasPrefix(GetMerkleCommitment(), "rfc6962-v1:1:") {
		t.Fatalf("unexpected genesis commitment: %s", GetMerkleCommitment())
	}

	veda := protocols.Get("veda").(*ProtocolRecord)
	if veda.InitialTGEBps != 8500 || veda.Current.TGEProbBps != 9000 {
		t.Fatalf("expected Veda TGE 8500->9000, got %d->%d", veda.InitialTGEBps, veda.Current.TGEProbBps)
	}
	if veda.InitialFDVUSD != 277428680 || veda.Current.ImpliedFDVUSD != 293748014 {
		t.Fatalf("expected Veda FDV 277428680->293748014, got %d->%d", veda.InitialFDVUSD, veda.Current.ImpliedFDVUSD)
	}
	if got := VerifyEvidenceSeal("ev-000001"); !strings.HasPrefix(got, "OK:") {
		t.Fatalf("expected OK seal check, got %s", got)
	}

	// Genesis demo fixture must be immutable to live dispute calls (M3).
	r1, _, _, _ := setupCommittee(cur)
	uassert.AbortsContains(t, cur, "genesis demo fixture is immutable", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(r1))
		ChallengeVerified(cross(cur), "ev-000001", "Cannot dispute genesis fixture")
	})
}

func TestIndependentReviewerQuorumAndFrozenWeights(cur realm, t *testing.T) {
	resetRealmForTest()
	r1, r2, r3, _ := setupCommittee(cur)

	alice := testutils.TestAddress("alice_submitter")
	stranger := testutils.TestAddress("random_stranger")

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterVerifier(cross(cur), "alice-quant", "DeFi risk researcher")

	beforeCommit := GetMerkleCommitment()
	beforeFDV := protocols.Get("etherfi-cash").(*ProtocolRecord).Current.ImpliedFDVUSD

	// Submit with 3 sources via SubmitEvidenceWithSources (M7).
	sourcesSpec := "Dune Card Metrics\thttps://dune.com/etherfi/cash\n" +
		"Official Docs\thttps://ether.fi/docs\n" +
		"Audit Report\thttps://audits.example.org/etherfi"
	subMsg := SubmitEvidenceWithSources(
		cross(cur),
		"etherfi-card-volume", "etherfi-cash",
		"ether.fi Cash monthly card settlement volume exceeded $120M across EU and APAC corridors.",
		evidence.VerdictConfirmed, 9000,
		sourcesSpec, "2026-11-30T05:00:00Z", "",
	)
	if !strings.Contains(subMsg, "ev-000002") {
		t.Fatalf("unexpected SubmitEvidenceWithSources output: %s", subMsg)
	}
	if GetMerkleCommitment() == beforeCommit || GetMerkleLeafCount() != 2 {
		t.Fatalf("merkle commitment did not advance: %s", GetMerkleCommitment())
	}

	// Non-accredited stranger MUST be blocked from voting (H1).
	uassert.AbortsContains(t, cur, "accredited reviewer role required", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(stranger))
		AttestEvidence(cross(cur), "ev-000002", true, "Sybil vote attempt")
	})

	// Reviewer 1 alone is NOT enough (quorum = 2 independent reviewers, submitter carries 0 votes).
	testing.SetRealm(testing.NewUserRealm(r1))
	m1 := AttestEvidence(cross(cur), "ev-000002", true, "Verified on Dune.")
	if strings.Contains(m1, "VERIFIED") {
		t.Fatalf("1 reviewer alone must not verify: %s", m1)
	}
	if evidenceByID.Get("ev-000002").(*EvidenceRecord).Status != StatusPending {
		t.Fatal("status must still be PENDING after 1 reviewer")
	}

	// Reviewer 2 completes independent quorum -> VERIFIED with frozen weight 10000 bps.
	testing.SetRealm(testing.NewUserRealm(r2))
	m2 := AttestEvidence(cross(cur), "ev-000002", true, "Cross-checked settlement tx.")
	if !strings.Contains(m2, "VERIFIED") {
		t.Fatalf("expected VERIFIED on 2nd independent reviewer, got: %s", m2)
	}
	afterFDV := protocols.Get("etherfi-cash").(*ProtocolRecord).Current.ImpliedFDVUSD
	if afterFDV <= beforeFDV {
		t.Fatalf("expected etherfi-cash FDV increase: %d -> %d", beforeFDV, afterFDV)
	}

	// M1 Frozen-Weight Test: Alice now submits a bad claim on hyperevm-core and gets REJECTED
	// (dropping Alice's reputation from 115 -> 95, SignalWeightBps < 10000).
	testing.SetRealm(testing.NewUserRealm(alice))
	SubmitEvidence(cross(cur),
		"bad-rumor", "hyperevm-core", "False rumor claim", "confirmed", 8000,
		"Post", "https://example.org/rumor", "", "", "2026-11-30T05:10:00Z", "")
	testing.SetRealm(testing.NewUserRealm(r1))
	AttestEvidence(cross(cur), "ev-000003", false, "False.")
	testing.SetRealm(testing.NewUserRealm(r2))
	AttestEvidence(cross(cur), "ev-000003", false, "False.")

	// Now replay etherfi-cash via a neutral UNCERTAIN evidence -> ev-000002's frozen weight MUST NOT drift!
	testing.SetRealm(testing.NewUserRealm(r3))
	SubmitEvidence(cross(cur),
		"neutral-note", "etherfi-cash", "Neutral quarterly update note", "uncertain", 5000,
		"Blog", "https://ether.fi/blog", "", "", "2026-11-30T05:20:00Z", "")
	testing.SetRealm(testing.NewUserRealm(r1))
	AttestEvidence(cross(cur), "ev-000004", true, "Logged.")
	testing.SetRealm(testing.NewUserRealm(r2))
	AttestEvidence(cross(cur), "ev-000004", true, "Logged.")

	afterReplayFDV := protocols.Get("etherfi-cash").(*ProtocolRecord).Current.ImpliedFDVUSD
	if afterReplayFDV != afterFDV {
		t.Fatalf("M1 violation: historical valuation drifted on replay after reputation change (%d -> %d)", afterFDV, afterReplayFDV)
	}
}

func TestTamperRejectionLookupAndNoDirectCoins(cur realm, t *testing.T) {
	resetRealmForTest()
	r1, _, _, _ := setupCommittee(cur)
	alice := testutils.TestAddress("alice_tamper")

	// N1: VerifyExternalPackage returns SEAL_MATCH / REJECTED:SEAL_MISMATCH, and LookupSealStatus checks anchoring.
	env := evidence.Envelope{
		Version:       evidence.EnvelopeVersion,
		CaseSlug:      "check-case",
		ProtocolSlug:  "veda",
		Claim:         "Clean public claim for seal verification",
		Verdict:       evidence.VerdictConfirmed,
		ConfidenceBps: 8500,
		Sources:       []evidence.Source{{Title: "Source A", URL: "https://example.org/a"}},
		IssuedAt:      "2026-11-30T05:00:00Z",
	}
	goodSeal, _ := evidence.SealEnvelope(env)
	if got := VerifyExternalPackage(env.CaseSlug, env.ProtocolSlug, env.Claim, env.Verdict, env.ConfidenceBps,
		"Source A", "https://example.org/a", "", "", env.IssuedAt, goodSeal); !strings.HasPrefix(got, "SEAL_MATCH:") {
		t.Fatalf("expected SEAL_MATCH, got %s", got)
	}
	if LookupSealStatus(goodSeal) != "UNANCHORED" {
		t.Fatalf("expected UNANCHORED before submit, got %s", LookupSealStatus(goodSeal))
	}

	// Mismatched expectedSeal aborts.
	uassert.AbortsContains(t, cur, "seal mismatch", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(alice))
		SubmitEvidence(cross(cur),
			"tamper-case", "veda", "Tampered claim", "confirmed", 8500,
			"Source A", "https://example.org/a", "", "", "2026-11-30T05:00:00Z",
			"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
	})

	// L6: Direct user call attaching coins MUST abort so GNOT cannot be stranded.
	uassert.AbortsContains(t, cur, "does not accept attached coins", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(alice))
		testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1000)})
		RegisterVerifier(cross(cur), "coin-sender", "accidental payment")
	})
	// Clear OriginSend after test.
	testing.SetOriginSend(nil)

	// Self-attestation by an accredited reviewer submitting their own evidence MUST abort.
	testing.SetRealm(testing.NewUserRealm(r1))
	SubmitEvidence(cross(cur),
		"self-vote-case", "veda", "Claim submitted by reviewer 1", "confirmed", 7500,
		"Source B", "https://example.org/b", "", "", "2026-11-30T05:10:00Z", "")
	uassert.AbortsContains(t, cur, "self-attestation forbidden", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(r1))
		AttestEvidence(cross(cur), "ev-000002", true, "Self approval")
	})
}

func TestDisputeIsolationRollbackAndPersonalVerifiedSync(cur realm, t *testing.T) {
	resetRealmForTest()
	r1, r2, r3, r4 := setupCommittee(cur)
	sub := testutils.TestAddress("sub_dispute")

	baseFDV := protocols.Get("pendle-boros").(*ProtocolRecord).Current.ImpliedFDVUSD

	testing.SetRealm(testing.NewUserRealm(sub))
	SubmitEvidence(cross(cur),
		"boros-launch", "pendle-boros", "Pendle Boros entered final audit stage", "confirmed", 8000,
		"Pendle", "https://www.pendle.finance/", "", "", "2026-11-30T05:15:00Z", "")

	testing.SetRealm(testing.NewUserRealm(r1))
	AttestEvidence(cross(cur), "ev-000002", true, "Confirmed 1.")
	testing.SetRealm(testing.NewUserRealm(r2))
	AttestEvidence(cross(cur), "ev-000002", true, "Confirmed 2.")

	boostedFDV := protocols.Get("pendle-boros").(*ProtocolRecord).Current.ImpliedFDVUSD
	if boostedFDV <= baseFDV {
		t.Fatalf("expected boost: %d -> %d", baseFDV, boostedFDV)
	}
	subProf := verifiers.Get(sub.String()).(*VerifierProfile)
	if subProf.VerifiedCount != 1 || liveVerifiedCount != 1 {
		t.Fatalf("expected active verified 1/1, got %d/%d", subProf.VerifiedCount, liveVerifiedCount)
	}

	// M2: Original supporter r1 MUST NOT be allowed to dispute the same evidence!
	uassert.AbortsContains(t, cur, "original supporter cannot dispute", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(r1))
		ChallengeVerified(cross(cur), "ev-000002", "Trying to double-dip reward")
	})

	// Exact boundary: height == ResolvedHeight + 1000 is still INSIDE dispute window!
	testing.SkipHeights(DisputeWindowBlocks)
	testing.SetRealm(testing.NewUserRealm(r3))
	ChallengeVerified(cross(cur), "ev-000002", "Audit delayed per official post.")
	testing.SetRealm(testing.NewUserRealm(r4))
	dispMsg := ChallengeVerified(cross(cur), "ev-000002", "Second independent confirmation of delay.")
	if !strings.Contains(dispMsg, "DISPUTED") {
		t.Fatalf("expected DISPUTED at exact block +1000, got %s", dispMsg)
	}

	// Exact baseline FDV restored + L4 personal/global active VerifiedCount both back to 0!
	if got := protocols.Get("pendle-boros").(*ProtocolRecord).Current.ImpliedFDVUSD; got != baseFDV {
		t.Fatalf("rollback failed: want %d got %d", baseFDV, got)
	}
	if subProf.VerifiedCount != 0 || subProf.DisputedCount != 1 || liveVerifiedCount != 0 || liveDisputedCount != 1 {
		t.Fatalf("L4 counter mismatch: sub=(%d,%d) live=(%d,%d)",
			subProf.VerifiedCount, subProf.DisputedCount, liveVerifiedCount, liveDisputedCount)
	}
}

func TestUnboundedProtocolHistoryBeyond200AndPagination(cur realm, t *testing.T) {
	resetRealmForTest()
	r1, r2, _, _ := setupCommittee(cur)
	sub := testutils.TestAddress("heavy_submitter")

	// H2: Submit and reject 205 items sequentially on one protocol (> old 200 lifetime ceiling!).
	for i := 1; i <= 205; i++ {
		testing.SetRealm(testing.NewUserRealm(sub))
		eidMsg := SubmitEvidence(cross(cur),
			"hist-"+strconv.Itoa(i), "hyperevm-core",
			"Historical evidence entry #"+strconv.Itoa(i),
			"confirmed", 7000,
			"Doc", "https://example.org/h/"+strconv.Itoa(i), "", "",
			"2026-11-30T06:00:00Z", "")
		parts := strings.Split(eidMsg, " ")
		eid := parts[1]

		testing.SetRealm(testing.NewUserRealm(r1))
		AttestEvidence(cross(cur), eid, false, "Reject 1")
		testing.SetRealm(testing.NewUserRealm(r2))
		AttestEvidence(cross(cur), eid, false, "Reject 2")
	}

	pr := protocols.Get("hyperevm-core").(*ProtocolRecord)
	if pr.AllHistory.Size() != 205 || pr.PendingQueue.Size() != 0 {
		t.Fatalf("H2 capacity check failed: history=%d pending=%d", pr.AllHistory.Size(), pr.PendingQueue.Size())
	}

	// M4: Verify paginated JSON and Render routes work cleanly with >200 items.
	page1 := GetEvidencesPageJSON(0, 10)
	if !strings.Contains(page1, `"total":206`) {
		t.Fatalf("expected total 206 (1 genesis + 205 live), got: %s", page1[:120])
	}
	summary := GetLedgerSummaryJSON()
	if !strings.Contains(summary, `"merkle_leaf_count":206`) || !strings.Contains(summary, `"rejected":205`) {
		t.Fatalf("summary mismatch: %s", summary[:260])
	}
}

func TestPermissionlessProtocolAndAllRenderRoutes(cur realm, t *testing.T) {
	resetRealmForTest()

	alice := testutils.TestAddress("alice_proto")
	testing.SetRealm(testing.NewUserRealm(alice))
	msg := RegisterProtocol(
		cross(cur),
		"swap-pool-alpha", "Swap Pool Alpha", "AMM DEX",
		150000000,
		8000, 7500, 8200, 7900, 7700, 8800, 8100, 8500,
		7000,
	)
	if !strings.Contains(msg, "Community") && !strings.Contains(msg, "community-declared") {
		t.Fatalf("RegisterProtocol should note community-declared origin: %s", msg)
	}

	routes := []string{
		"",
		"protocols",
		"protocols?page=1",
		"protocol/veda",
		"protocol/swap-pool-alpha",
		"evidences",
		"evidences?page=1",
		"evidence/ev-000001",
		"verifiers",
		"verify",
		"unknown-`route`",
	}
	for _, rt := range routes {
		out := Render(rt)
		if len(out) < 40 {
			t.Fatalf("route %q rendered unexpectedly short output: %q", rt, out)
		}
	}

	// L1: NotFound must NOT double-wrap InlineCode in extra hand-written backticks.
	nf := Render("bad`path")
	if strings.Contains(nf, "```bad") {
		t.Fatalf("L1 double backtick wrapping detected: %s", nf)
	}
}
