package aegisledger

// Boundary & adversarial test suite (Muse M2 boundaries upgraded for M2.1 committee, expiry & archival).

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestBoundaryDisputeWindowExpiry(cur realm, t *testing.T) {
	resetRealmForTest()
	r1, r2, r3, _ := setupCommittee(cur)
	sub := testutils.TestAddress("bw_submitter")

	testing.SetRealm(testing.NewUserRealm(sub))
	SubmitEvidence(cross(cur),
		"window-case", "veda", "Claim that will be verified then expire", "confirmed", 8000,
		"Source W", "https://example.org/w", "", "", "2026-11-30T06:00:00Z", "")

	testing.SetRealm(testing.NewUserRealm(r1))
	AttestEvidence(cross(cur), "ev-000002", true, "Confirmed 1.")
	testing.SetRealm(testing.NewUserRealm(r2))
	msg := AttestEvidence(cross(cur), "ev-000002", true, "Confirmed 2.")
	if !strings.Contains(msg, "VERIFIED") {
		t.Fatalf("expected VERIFIED after 2 reviewers, got %s", msg)
	}

	// Jump 1 block beyond DisputeWindowBlocks (1001 > 1000).
	testing.SkipHeights(DisputeWindowBlocks + 1)

	uassert.AbortsContains(t, cur, "dispute window expired", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(r3))
		ChallengeVerified(cross(cur), "ev-000002", "Too late challenge.")
	}, "challenge after dispute window must panic")

	// After window closes, permissionless archival folds BOTH finalized signals (genesis ev-000001 + live ev-000002).
	testing.SetRealm(testing.NewUserRealm(sub))
	archMsg := ArchiveFinalizedSignals(cross(cur), "veda", 10)
	if !strings.Contains(archMsg, "Archived 2 finalized") {
		t.Fatalf("expected exact 2 finalized signals archived, got: %s", archMsg)
	}
}

func TestBoundaryPendingExpiryAndAuthorCap(cur realm, t *testing.T) {
	resetRealmForTest()
	sub := testutils.TestAddress("spam_submitter")

	testing.SetRealm(testing.NewUserRealm(sub))
	for i := 0; i < MaxPendingPerAuthor; i++ {
		SubmitEvidence(cross(cur),
			"pending-cap-"+string(rune('a'+i)), "veda", "Pending claim "+string(rune('a'+i)), "confirmed", 7000,
			"Doc", "https://example.org/p/"+string(rune('a'+i)), "", "", "2026-11-30T06:00:00Z", "")
	}

	// 6th pending submission by same author must abort (H2).
	uassert.AbortsContains(t, cur, "author pending limit reached", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(sub))
		SubmitEvidence(cross(cur),
			"pending-cap-overflow", "veda", "Overflow pending claim", "confirmed", 7000,
			"Doc", "https://example.org/p/overflow", "", "", "2026-11-30T06:00:00Z", "")
	})

	// After PendingExpiryBlocks+1, anyone can expire ev-000002 and free the slot!
	testing.SkipHeights(PendingExpiryBlocks + 1)
	keeper := testutils.TestAddress("keeper_bot")
	testing.SetRealm(testing.NewUserRealm(keeper))
	expMsg := ExpireStalePending(cross(cur), "ev-000002")
	if !strings.Contains(expMsg, "Expired stale pending") {
		t.Fatalf("unexpected expiry msg: %s", expMsg)
	}
	if liveExpiredCount != 1 {
		t.Fatalf("expected liveExpiredCount=1, got %d", liveExpiredCount)
	}

	// Author can now submit again cleanly!
	testing.SetRealm(testing.NewUserRealm(sub))
	SubmitEvidence(cross(cur),
		"pending-cap-recovered", "veda", "Recovered submission after expiry", "confirmed", 7000,
		"Doc", "https://example.org/p/recovered", "", "", "2026-11-30T06:05:00Z", "")
}

func TestBoundaryDuplicateSealReplay(cur realm, t *testing.T) {
	resetRealmForTest()

	sub := testutils.TestAddress("dup_submitter")
	testing.SetRealm(testing.NewUserRealm(sub))
	SubmitEvidence(cross(cur),
		"replay-case", "veda", "Original claim, sealed once", "confirmed", 8000,
		"Source R", "https://example.org/r", "", "", "2026-11-30T06:10:00Z", "")

	uassert.AbortsContains(t, cur, "duplicate evidence seal", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(sub))
		SubmitEvidence(cross(cur),
			"replay-case", "veda", "Original claim, sealed once", "confirmed", 8000,
			"Source R", "https://example.org/r", "", "", "2026-11-30T06:10:00Z", "")
	})
}

func TestBoundaryDoubleVoteAndDoubleDispute(cur realm, t *testing.T) {
	resetRealmForTest()
	r1, r2, r3, _ := setupCommittee(cur)
	sub := testutils.TestAddress("dv_submitter")

	// Double AttestEvidence.
	testing.SetRealm(testing.NewUserRealm(sub))
	SubmitEvidence(cross(cur),
		"double-vote-case", "veda", "Claim for double vote check", "confirmed", 8000,
		"Source D", "https://example.org/d", "", "", "2026-11-30T06:20:00Z", "")

	testing.SetRealm(testing.NewUserRealm(r1))
	AttestEvidence(cross(cur), "ev-000002", false, "First vote recorded.")

	uassert.AbortsContains(t, cur, "caller already voted", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(r1))
		AttestEvidence(cross(cur), "ev-000002", false, "Second vote must fail.")
	})

	// Double ChallengeVerified.
	testing.SetRealm(testing.NewUserRealm(sub))
	SubmitEvidence(cross(cur),
		"double-dispute-case", "pendle-boros", "Claim for double dispute check", "confirmed", 8000,
		"Source D2", "https://example.org/d2", "", "", "2026-11-30T06:25:00Z", "")

	testing.SetRealm(testing.NewUserRealm(r1))
	AttestEvidence(cross(cur), "ev-000003", true, "Verify 1.")
	testing.SetRealm(testing.NewUserRealm(r2))
	vmsg := AttestEvidence(cross(cur), "ev-000003", true, "Verify 2.")
	if !strings.Contains(vmsg, "VERIFIED") {
		t.Fatalf("expected VERIFIED, got %s", vmsg)
	}

	testing.SetRealm(testing.NewUserRealm(r3))
	ChallengeVerified(cross(cur), "ev-000003", "First dispute recorded.")

	uassert.AbortsContains(t, cur, "caller already disputed", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(r3))
		ChallengeVerified(cross(cur), "ev-000003", "Second dispute must fail.")
	})
}

func TestBoundaryRenderSanitizesPayloads(cur realm, t *testing.T) {
	resetRealmForTest()

	alice := testutils.TestAddress("xss_alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	RegisterProtocol(cross(cur),
		"evil-proto", "Evil|Inject", "DeFi",
		1000000,
		8000, 7500, 8200, 7900, 7700, 8800, 8100, 8500,
		7000)
	protocolsPage := Render("protocols")
	if !strings.Contains(protocolsPage, `Evil\|Inject`) {
		t.Fatalf("pipe in protocol name must be escaped in table cell, page:\n%s", protocolsPage)
	}

	SubmitEvidence(cross(cur),
		"xss-case", "veda", "# PWNED HEADING\n\nInjected paragraph.", "confirmed", 8000,
		"x](javascript:alert(1))", "https://example.org/ok", "", "", "2026-11-30T06:30:00Z", "")
	page := Render("evidence/ev-000002")
	if strings.Contains(page, "\n# PWNED HEADING") {
		t.Fatalf("claim heading injection not neutralized:\n%s", page)
	}
	if !strings.Contains(page, "PWNED HEADING") {
		t.Fatalf("claim text should survive as inert text:\n%s", page)
	}
	if strings.Contains(page, "](javascript:") {
		t.Fatalf("source title link injection not neutralized:\n%s", page)
	}
	if !strings.Contains(page, "](https://example.org/ok)") {
		t.Fatalf("legit source link should render with its real URL:\n%s", page)
	}

	uassert.AbortsContains(t, cur, "valid http(s) sources", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(alice))
		SubmitEvidence(cross(cur),
			"js-url-case", "veda", "Claim with js url source", "confirmed", 8000,
			"evil", "javascript:alert(1)", "", "", "2026-11-30T06:35:00Z", "")
	})
}

func TestBoundaryRealmParamAndUTF8Validation(cur realm, t *testing.T) {
	resetRealmForTest()

	alice := testutils.TestAddress("pv_alice")

	uassert.AbortsContains(t, cur, "slug", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(alice))
		RegisterProtocol(cross(cur),
			"Bad Slug!", "Bad", "DeFi",
			1000000,
			8000, 7500, 8200, 7900, 7700, 8800, 8100, 8500,
			7000)
	})

	uassert.AbortsContains(t, cur, "base FDV", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(alice))
		RegisterProtocol(cross(cur),
			"huge-proto", "Huge", "DeFi",
			1000000000001,
			8000, 7500, 8200, 7900, 7700, 8800, 8100, 8500,
			7000)
	})

	uassert.AbortsContains(t, cur, "claim exceeds 512 bytes", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(alice))
		SubmitEvidence(cross(cur),
			"long-claim-case", "veda", strings.Repeat("x", 513), "confirmed", 8000,
			"Source L", "https://example.org/l", "", "", "2026-11-30T06:40:00Z", "")
	})

	// Invalid UTF-8 rejected at ingress (M6).
	uassert.AbortsContains(t, cur, "invalid UTF-8", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(alice))
		RegisterVerifier(cross(cur), string([]byte{0xff, 0xfe}), "bad utf8")
	})

	// Non-RFC3339 timestamp rejected (L2).
	uassert.AbortsContains(t, cur, "RFC-3339", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(alice))
		SubmitEvidence(cross(cur),
			"bad-time-case", "veda", "Valid claim", "confirmed", 8000,
			"Source T", "https://example.org/t", "", "", "2026-11-30 06:45:00", "")
	})
}
