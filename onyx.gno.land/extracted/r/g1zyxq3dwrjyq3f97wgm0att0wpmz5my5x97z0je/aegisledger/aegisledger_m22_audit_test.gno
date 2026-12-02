package aegisledger

// M2.2 Audit Closure & Acceptance Regression Tests
// Directly verifies all Codex TASK-002 Stage 2 findings:
//   - H1: genesisPeer is non-voting; committee bootstrapping -> ACTIVE(4); live verify + dispute
//   - M3: strict live vs. genesis valuation event & telemetry column separation
//   - M7: lossless framed 1/2/3/8 sources with embedded \t and \n across p/evidence & r/aegisledger
//   - Medium: 2-step ProposeAdmin / AcceptAdmin / CancelAdminProposal + strict bech32 validation
//   - Low: clamped pagination sync (empty, last page, page=999, overflowing huge page)
//   - Extra: mixed positive/negative signals + clamp + dispute preserving remaining signals + 100-signal archival

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/evidence"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestM22GenesisPeerNonVotingAndTelemetrySplit(cur realm, t *testing.T) {
	resetRealmForTest()

	// Pure genesis state checks (H1 + M3).
	if ReviewerCount() != 1 || IsCommitteeReady() || CommitteeStatus() != "BOOTSTRAPPING:1/4" {
		t.Fatalf("unexpected genesis committee state: count=%d ready=%v status=%s",
			ReviewerCount(), IsCommitteeReady(), CommitteeStatus())
	}
	if IsAccreditedReviewer(genesisPeer.String()) {
		t.Fatal("synthetic genesisPeer must NOT hold active accredited reviewer role")
	}
	if LiveValuationEventCount() != 0 || GenesisValuationEventCount() != 1 {
		t.Fatalf("expected live=0 genesis=1 valuation events, got %d / %d",
			LiveValuationEventCount(), GenesisValuationEventCount())
	}

	home := Render("")
	if !strings.Contains(home, "| Valuation Recalculations | **0** live events | 1 genesis showcase |") {
		t.Fatalf("home telemetry row mismatch at pure genesis:\n%s", home)
	}
	if !strings.Contains(home, "BOOTSTRAPPING:1/4") {
		t.Fatalf("home missing committee bootstrap status:\n%s", home)
	}
	summary := GetLedgerSummaryJSON()
	if !strings.Contains(summary, `"live_counts":{"protocols":0,"evidences":0,"verified":0,"pending":0,"rejected":0,"disputed":0,"expired":0,"valuation_events":0,"verifiers":0}`) {
		t.Fatalf("summary live_counts mismatch: %s", summary)
	}
	if !strings.Contains(summary, `"genesis_counts":{"protocols":4,"evidences":1,"verified":1,"valuation_events":1,"verifiers":2}`) {
		t.Fatalf("summary genesis_counts mismatch: %s", summary)
	}

	// Synthetic genesisPeer attempting to vote MUST abort.
	sub := testutils.TestAddress("m22_sub_1")
	testing.SetRealm(testing.NewUserRealm(sub))
	SubmitEvidence(cross(cur),
		"m22-live-1", "pendle-boros", "Live audit milestone claim", "confirmed", 8000,
		"Pendle", "https://www.pendle.finance/", "", "", "2026-12-01T00:00:00Z", "")
	uassert.AbortsContains(t, cur, "accredited reviewer role required", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(genesisPeer))
		AttestEvidence(cross(cur), "ev-000002", true, "Genesis peer must fail")
	})

	// Onboard 4 real independent reviewers -> ACTIVE, then run verify + dispute -> live valuation events == 2.
	r1, r2, r3, r4 := setupCommittee(cur)
	if !IsCommitteeReady() || ReviewerCount() != 5 || CommitteeStatus() != "ACTIVE:5" {
		t.Fatalf("committee should be active after adding 4 reviewers: %s", CommitteeStatus())
	}
	testing.SetRealm(testing.NewUserRealm(r1))
	AttestEvidence(cross(cur), "ev-000002", true, "Checked 1")
	testing.SetRealm(testing.NewUserRealm(r2))
	AttestEvidence(cross(cur), "ev-000002", true, "Checked 2")
	if LiveValuationEventCount() != 1 || GenesisValuationEventCount() != 1 {
		t.Fatalf("after 1 live verify expected live=1 genesis=1, got %d/%d",
			LiveValuationEventCount(), GenesisValuationEventCount())
	}

	testing.SetRealm(testing.NewUserRealm(r3))
	ChallengeVerified(cross(cur), "ev-000002", "Dispute 1")
	testing.SetRealm(testing.NewUserRealm(r4))
	ChallengeVerified(cross(cur), "ev-000002", "Dispute 2")
	if LiveValuationEventCount() != 2 || GenesisValuationEventCount() != 1 {
		t.Fatalf("after verify+dispute expected live=2 genesis=1, got %d/%d",
			LiveValuationEventCount(), GenesisValuationEventCount())
	}
	homeAfter := Render("")
	if !strings.Contains(homeAfter, "| Valuation Recalculations | **2** live events | 1 genesis showcase |") {
		t.Fatalf("home telemetry row mismatch after live verify+dispute:\n%s", homeAfter)
	}
}

func TestM22TwoStepAdminHandoverAndIdempotentReviewer(cur realm, t *testing.T) {
	resetRealmForTest()

	stranger := testutils.TestAddress("m22_stranger")
	newAdmin := testutils.TestAddress("m22_new_admin")
	revA := testutils.TestAddress("m22_rev_a")
	revB := testutils.TestAddress("m22_rev_b")

	// 1. Unauthorized ProposeAdmin must abort.
	uassert.AbortsContains(t, cur, "admin authorization required", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(stranger))
		ProposeAdmin(cross(cur), newAdmin)
	})

	// 2. Invalid bech32 address on ProposeAdmin & AddReviewer must abort.
	uassert.AbortsContains(t, cur, "invalid new admin bech32 address", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(genesisDeployer))
		ProposeAdmin(cross(cur), address("not-a-valid-gno-address"))
	})
	uassert.AbortsContains(t, cur, "invalid reviewer bech32 address", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(genesisDeployer))
		AddReviewer(cross(cur), address("g1invalidchecksum00000"), "bad", "bad")
	})

	// 3. Propose + unauthorized accept rejected + cancel works.
	testing.SetRealm(testing.NewUserRealm(genesisDeployer))
	ProposeAdmin(cross(cur), newAdmin)
	if PendingAdminAddress() != newAdmin.String() || AdminAddress() != genesisDeployer.String() {
		t.Fatalf("unexpected pending/current admin: pending=%s cur=%s", PendingAdminAddress(), AdminAddress())
	}
	uassert.AbortsContains(t, cur, "only the proposed pending admin", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(stranger))
		AcceptAdmin(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(genesisDeployer))
	CancelAdminProposal(cross(cur))
	if PendingAdminAddress() != "" {
		t.Fatalf("pending admin should be cleared after cancel, got %s", PendingAdminAddress())
	}

	// 4. Re-propose; old admin still holds authority until newAdmin accepts; post-accept flips cleanly.
	testing.SetRealm(testing.NewUserRealm(genesisDeployer))
	ProposeAdmin(cross(cur), newAdmin)
	addMsg := AddReviewer(cross(cur), revA, "rev-a", "Pre-handover reviewer")
	if !strings.Contains(addMsg, "Accredited reviewer") || ReviewerCount() != 2 {
		t.Fatalf("unexpected AddReviewer output: %s count=%d", addMsg, ReviewerCount())
	}
	// Updating existing reviewer must NOT double-count ReviewerCount and returns Updated message.
	updMsg := AddReviewer(cross(cur), revA, "rev-a-v2", "Updated bio")
	if !strings.Contains(updMsg, "Updated accredited reviewer") || ReviewerCount() != 2 {
		t.Fatalf("idempotent AddReviewer update failed: %s count=%d", updMsg, ReviewerCount())
	}

	// New admin accepts handover.
	testing.SetRealm(testing.NewUserRealm(newAdmin))
	accMsg := AcceptAdmin(cross(cur))
	if !strings.Contains(accMsg, "Admin transferred") || AdminAddress() != newAdmin.String() || PendingAdminAddress() != "" {
		t.Fatalf("AcceptAdmin failed: %s admin=%s pending=%s", accMsg, AdminAddress(), PendingAdminAddress())
	}

	// Old admin is now unauthorized; new admin succeeds.
	uassert.AbortsContains(t, cur, "admin authorization required", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(genesisDeployer))
		AddReviewer(cross(cur), revB, "rev-b", "Should fail")
	})
	testing.SetRealm(testing.NewUserRealm(newAdmin))
	AddReviewer(cross(cur), revB, "rev-b", "Added by new admin")
	if !IsAccreditedReviewer(revB.String()) || ReviewerCount() != 3 {
		t.Fatalf("new admin failed to add reviewer: count=%d", ReviewerCount())
	}
}

func TestM22LosslessMultiSourceCrossPackageAndRealm(cur realm, t *testing.T) {
	resetRealmForTest()
	sub := testutils.TestAddress("m22_multisrc")

	// 3 sources with embedded newlines & tabs (previously impossible in plain \t/\n framing).
	sources3 := []evidence.Source{
		{Title: "Quarterly Report\nSection 2\tTVL", URL: "https://example.org/q4"},
		{Title: "On-Chain Proof\tBlock #1517675", URL: "https://192.0.2.123/proof"},
		{Title: "多行中文说明\n附带\t制表符", URL: "https://sub.xn--bcher-kva.example/doc"},
	}
	env3 := evidence.NormalizeEnvelope(evidence.Envelope{
		Version:       evidence.EnvelopeVersion,
		CaseSlug:      "m22-tricky-3src",
		ProtocolSlug:  "veda",
		Claim:         "Lossless 3-source envelope with tabs and newlines in titles.",
		Verdict:       evidence.VerdictConfirmed,
		ConfidenceBps: 8200,
		Sources:       sources3,
		IssuedAt:      "2026-12-01T01:00:00Z",
	})
	pureSeal3, err := evidence.SealEnvelope(env3)
	if err != nil {
		t.Fatalf("pure SealEnvelope failed: %v", err)
	}
	spec3, err := evidence.EncodeSourcesSpec(sources3)
	if err != nil {
		t.Fatalf("EncodeSourcesSpec failed: %v", err)
	}
	check3 := VerifyExternalPackageWithSources(
		env3.CaseSlug, env3.ProtocolSlug, env3.Claim, env3.Verdict, env3.ConfidenceBps,
		spec3, env3.IssuedAt, pureSeal3,
	)
	if check3 != "SEAL_MATCH:"+pureSeal3 {
		t.Fatalf("VerifyExternalPackageWithSources mismatch: want SEAL_MATCH:%s got %s", pureSeal3, check3)
	}

	testing.SetRealm(testing.NewUserRealm(sub))
	subMsg := SubmitEvidenceWithSources(
		cross(cur),
		env3.CaseSlug, env3.ProtocolSlug, env3.Claim, env3.Verdict, env3.ConfidenceBps,
		spec3, env3.IssuedAt, pureSeal3,
	)
	if !strings.Contains(subMsg, pureSeal3) {
		t.Fatalf("SubmitEvidenceWithSources did not anchor exact pure seal: %s", subMsg)
	}

	// Also verify 1, 2, and 8 sources end-to-end across pure seal -> realm submit -> verify.
	for _, n := range []int{1, 2, 8} {
		srcs := make([]evidence.Source, n)
		for i := 0; i < n; i++ {
			srcs[i] = evidence.Source{
				Title: "Citation #" + strconv.Itoa(i+1) + "\tline\nbreak",
				URL:   "https://example.org/n/" + strconv.Itoa(n) + "/" + strconv.Itoa(i+1),
			}
		}
		envN := evidence.NormalizeEnvelope(evidence.Envelope{
			Version:       evidence.EnvelopeVersion,
			CaseSlug:      "m22-src-" + strconv.Itoa(n),
			ProtocolSlug:  "etherfi-cash",
			Claim:         "End-to-end check for " + strconv.Itoa(n) + " framed sources.",
			Verdict:       evidence.VerdictConfirmed,
			ConfidenceBps: 7500,
			Sources:       srcs,
			IssuedAt:      "2026-12-01T01:05:00Z",
		})
		sealN, err := evidence.SealEnvelope(envN)
		if err != nil {
			t.Fatalf("n=%d pure seal failed: %v", n, err)
		}
		specN, err := evidence.EncodeSourcesSpec(srcs)
		if err != nil {
			t.Fatalf("n=%d encode failed: %v", n, err)
		}
		if got := VerifyExternalPackageWithSources(envN.CaseSlug, envN.ProtocolSlug, envN.Claim, envN.Verdict, envN.ConfidenceBps, specN, envN.IssuedAt, sealN); got != "SEAL_MATCH:"+sealN {
			t.Fatalf("n=%d verify mismatch: %s", n, got)
		}
		testing.SetRealm(testing.NewUserRealm(sub))
		msgN := SubmitEvidenceWithSources(cross(cur), envN.CaseSlug, envN.ProtocolSlug, envN.Claim, envN.Verdict, envN.ConfidenceBps, specN, envN.IssuedAt, sealN)
		if !strings.Contains(msgN, sealN) {
			t.Fatalf("n=%d submit mismatch: %s", n, msgN)
		}
	}
}

func TestM22MixedSignalsClampingFull100ArchivalAndPaginationSync(cur realm, t *testing.T) {
	resetRealmForTest()
	r1, r2, r3, r4 := setupCommittee(cur)
	sub := testutils.TestAddress("m22_mix_sub")

	// 1. Mixed positive + negative verified signals crossing clamp, then disputing one preserves others.
	// Use a fresh protocol starting at 9500 bps so +589 hits 9800 clamp, then -706 drops to 9094.
	testing.SetRealm(testing.NewUserRealm(sub))
	RegisterProtocol(cross(cur),
		"clamp-proto", "Clamp Protocol", "Derivatives",
		200000000,
		8000, 8000, 8000, 8000, 8000, 8000, 8000, 8000,
		9500)

	// Signal A (+589 bps): 9500 -> clamped 9800.
	testing.SetRealm(testing.NewUserRealm(sub))
	msgA := SubmitEvidence(cross(cur), "mix-a", "clamp-proto", "Positive surge A", "confirmed", 10000,
		"Doc A", "https://example.org/a", "", "", "2026-12-01T02:00:00Z", "")
	idA := strings.Split(msgA, " ")[1]
	testing.SetRealm(testing.NewUserRealm(r1))
	AttestEvidence(cross(cur), idA, true, "OK A1")
	testing.SetRealm(testing.NewUserRealm(r2))
	AttestEvidence(cross(cur), idA, true, "OK A2")

	// Signal B (-706 bps): 9800 - 706 = 9094.
	testing.SetRealm(testing.NewUserRealm(sub))
	msgB := SubmitEvidence(cross(cur), "mix-b", "clamp-proto", "Negative finding B", "refuted", 10000,
		"Doc B", "https://example.org/b", "", "", "2026-12-01T02:01:00Z", "")
	idB := strings.Split(msgB, " ")[1]
	testing.SetRealm(testing.NewUserRealm(r1))
	AttestEvidence(cross(cur), idB, true, "OK B1")
	testing.SetRealm(testing.NewUserRealm(r2))
	AttestEvidence(cross(cur), idB, true, "OK B2")

	prClamp := protocols.Get("clamp-proto").(*ProtocolRecord)
	if prClamp.Current.TGEProbBps != 9094 {
		t.Fatalf("expected 9500->9800(clamped)->9094, got %d", prClamp.Current.TGEProbBps)
	}

	// Now dispute Signal A! Replay MUST preserve Signal B from baseline 9500: 9500 - 706 = 8794!
	testing.SetRealm(testing.NewUserRealm(r3))
	ChallengeVerified(cross(cur), idA, "A was false")
	testing.SetRealm(testing.NewUserRealm(r4))
	ChallengeVerified(cross(cur), idA, "Confirmed A false")
	if prClamp.Current.TGEProbBps != 8794 {
		t.Fatalf("disputing A while preserving B must yield 8794, got %d", prClamp.Current.TGEProbBps)
	}

	// 2. Fill ActiveSignals to exact MaxActiveSignalsPerProtocol (100) on etherfi-cash,
	// verify 101st inside dispute window aborts, then skip past dispute window -> auto-archival succeeds!
	for i := 1; i <= MaxActiveSignalsPerProtocol; i++ {
		testing.SetRealm(testing.NewUserRealm(sub))
		m := SubmitEvidence(cross(cur), "sig-"+strconv.Itoa(i), "etherfi-cash",
			"Verified signal #"+strconv.Itoa(i), "uncertain", 5000,
			"Doc", "https://example.org/s/"+strconv.Itoa(i), "", "", "2026-12-01T02:10:00Z", "")
		eid := strings.Split(m, " ")[1]
		testing.SetRealm(testing.NewUserRealm(r1))
		AttestEvidence(cross(cur), eid, true, "OK 1")
		testing.SetRealm(testing.NewUserRealm(r2))
		AttestEvidence(cross(cur), eid, true, "OK 2")
	}
	prEth := protocols.Get("etherfi-cash").(*ProtocolRecord)
	if prEth.ActiveSignals.Size() != MaxActiveSignalsPerProtocol {
		t.Fatalf("expected 100 active signals, got %d", prEth.ActiveSignals.Size())
	}

	// 101st submission is allowed into PendingQueue, but verifying it while all 100 are unfinalized aborts.
	testing.SetRealm(testing.NewUserRealm(sub))
	m101 := SubmitEvidence(cross(cur), "sig-101", "etherfi-cash",
		"Signal #101 triggering archival", "confirmed", 8500,
		"Doc 101", "https://example.org/s/101", "", "", "2026-12-01T02:20:00Z", "")
	id101 := strings.Split(m101, " ")[1]
	testing.SetRealm(testing.NewUserRealm(r1))
	AttestEvidence(cross(cur), id101, true, "OK 101-1")
	uassert.AbortsContains(t, cur, "active unfinalized signal window full", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(r2))
		AttestEvidence(cross(cur), id101, true, "OK 101-2 too early")
	})

	// Advance past dispute window (1001 blocks) -> 101st verification auto-archives oldest 10 and succeeds!
	testing.SkipHeights(DisputeWindowBlocks + 1)
	testing.SetRealm(testing.NewUserRealm(r2))
	v101 := AttestEvidence(cross(cur), id101, true, "OK 101-2 after archival")
	if !strings.Contains(v101, "VERIFIED") {
		t.Fatalf("101st verification should succeed after auto-archival, got %s", v101)
	}
	if prEth.ArchivedSignalCount != 10 || prEth.ActiveSignals.Size() != 91 {
		t.Fatalf("expected archived=10 active=91, got archived=%d active=%d",
			prEth.ArchivedSignalCount, prEth.ActiveSignals.Size())
	}
	// Newly verified 101st signal can still be disputed cleanly within its fresh dispute window!
	testing.SetRealm(testing.NewUserRealm(r3))
	ChallengeVerified(cross(cur), id101, "Dispute 101-1")
	testing.SetRealm(testing.NewUserRealm(r4))
	d101 := ChallengeVerified(cross(cur), id101, "Dispute 101-2")
	if !strings.Contains(d101, "DISPUTED") || prEth.ActiveSignals.Size() != 90 {
		t.Fatalf("dispute on 101st signal failed: %s active=%d", d101, prEth.ActiveSignals.Size())
	}

	// 3. Clamped Pagination Sync checks (empty, exact last page, out-of-bounds page=999, huge overflow page).
	if p, tp, off := normalizePage(5, 20, 0); p != 1 || tp != 1 || off != 0 {
		t.Fatalf("empty normalizePage mismatch: (%d,%d,%d)", p, tp, off)
	}
	totalEv := EvidenceCount() // 1 genesis + 2 clamp + 101 etherfi = 104 -> 6 pages at DefaultPageSize=20
	lastPage := (totalEv + DefaultPageSize - 1) / DefaultPageSize
	exactLast := Render("evidences?page=" + strconv.Itoa(lastPage))
	overPage := Render("evidences?page=999")
	hugePage := Render("evidences?page=999999999999999999999999")
	if exactLast != overPage || exactLast != hugePage {
		t.Fatal("out-of-bounds and overflowing page numbers must render identical content and pager as exact last page")
	}
	if !strings.Contains(exactLast, "ev-000001") || !strings.Contains(exactLast, "Page **"+strconv.Itoa(lastPage)+"** / "+strconv.Itoa(lastPage)) {
		t.Fatalf("last page missing oldest genesis entry or synced pager:\n%s", exactLast)
	}
}
