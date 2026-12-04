package parallax

import (
	"chain"
	"encoding/base64"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func assertPanics(t *testing.T, label string, fn func()) {
	t.Helper()
	didPanic := false
	abortVal := revive(func() {
		defer func() {
			if r := recover(); r != nil {
				didPanic = true
			}
		}()
		fn()
	})
	if !didPanic && abortVal == nil {
		t.Fatalf("%s: expected panic/abort, got none", label)
	}
}

func TestAuditAttestationSourceSHA256GetLatestAuditAndProbes(cur realm, t *testing.T) {
	adm := Admin()
	if adm.IsValid() {
		testing.SetRealm(testing.NewUserRealm(adm))
	} else {
		auditor := testutils.TestAddress("auditor")
		adminAddr = auditor
		testing.SetRealm(testing.NewUserRealm(auditor))
	}

	const (
		continuumPkg = "gno.land/r/nym-continuum418/continuum"
		hyperPkg     = "gno.land/r/nym-hypercycle327/hypercycle"
		validSHA1    = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
		validSHA2    = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
		communitySHA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	)

	// Invalid sourceSHA256 digests MUST be rejected.
	for _, bad := range []string{
		"",
		"0123456789abcdef", // too short
		"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcde",   // 63 chars
		"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0", // 65 chars
		"0123456789ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef",  // uppercase hex forbidden
		"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdeg",  // non-hex 'g'
	} {
		badHash := bad
		assertPanics(t, "invalid sha256 "+badHash, func() {
			RegisterAudit(cross(cur), continuumPkg, badHash, 0, "1a,1b,2,3,4,SubRealm,Apply", "bad hash")
		})
	}

	// Unaudited package returns zero values in GetLatestAudit.
	if qID, qAddr, qSHA, qFind, qVer, qH := GetLatestAudit("gno.land/r/unknown/pkg"); qID != 0 || qAddr != "" || qSHA != "" || qFind != 0 || qVer || qH != 0 {
		t.Fatalf("expected zero GetLatestAudit for unknown pkg, got id=%d addr=%s sha=%s", qID, qAddr, qSHA)
	}

	testing.SetHeight(420)
	aid1 := RegisterAudit(
		cross(cur),
		continuumPkg,
		validSHA1,
		0,
		"1a,1b,2,3,4,SubRealm,Apply",
		"Zero Interrealm-v2 findings; nominal IsCanonical and cur.Sub verified",
	)
	if aid1 != 1 {
		t.Fatalf("expected audit id=1, got %d", aid1)
	}

	wantContinuumAddr := chain.PackageAddress(continuumPkg)
	if audits[aid1].TargetAddr != wantContinuumAddr {
		t.Fatalf("expected TargetAddr=%s, got %s", wantContinuumAddr, audits[aid1].TargetAddr)
	}

	qID, qAddr, qSHA, qFind, qVer, qH := GetLatestAudit(continuumPkg)
	if qID != 1 || qAddr != wantContinuumAddr.String() || qSHA != validSHA1 || qFind != 0 || !qVer || qH != 420 {
		t.Fatalf("unexpected GetLatestAudit for verified continuum: id=%d addr=%s sha=%s find=%d ver=%v h=%d", qID, qAddr, qSHA, qFind, qVer, qH)
	}

	tid1 := RunLiveDefenseProbe(cross(cur), "Parallax Runtime Pre-Flight X-Ray")
	if tid1 != 1 {
		t.Fatalf("expected trace id=1, got %d", tid1)
	}

	tid2 := RunInvariantProbe(cross(cur))
	if tid2 != 2 {
		t.Fatalf("expected invariant probe trace id=2, got %d", tid2)
	}
	if len(traces[tid2].Hops) != 4 {
		t.Fatalf("expected 4 hops in invariant probe, got %d", len(traces[tid2].Hops))
	}
	for i, hop := range traces[tid2].Hops {
		if hop.Status != "PASS" {
			t.Fatalf("expected hop %d PASS, got %s", i, hop.Status)
		}
	}

	// Random community caller cannot hijack GetLatestAudit for a VERIFIED package OR hijack the hero SVG banner.
	outsider := testutils.TestAddress("outsider")
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetHeight(425)

	aid2 := RegisterAudit(
		cross(cur),
		continuumPkg,
		communitySHA,
		2,
		"community-scan",
		"Unverified community attempt on already-verified continuum",
	)
	if audits[aid2].Verified {
		t.Fatalf("expected outsider audit to be unverified")
	}
	// GetLatestAudit(continuumPkg) MUST still return verified audit #1, not community audit #2!
	if gotID, _, gotSHA, _, gotVer, _ := GetLatestAudit(continuumPkg); gotID != 1 || gotSHA != validSHA1 || !gotVer {
		t.Fatalf("SECURITY FAILURE: community audit overwrote verified GetLatestAudit: id=%d sha=%s ver=%v", gotID, gotSHA, gotVer)
	}

	// Package with ONLY community audits falls back to newest COMMUNITY audit.
	aid3 := RegisterAudit(
		cross(cur),
		hyperPkg,
		validSHA2,
		0,
		"1a,1b,2,3,4,SubRealm,Apply",
		"Community audit for hypercycle",
	)
	wantHyperAddr := chain.PackageAddress(hyperPkg)
	if gotID, gotAddr, gotSHA, _, gotVer, gotH := GetLatestAudit(hyperPkg); gotID != aid3 || gotAddr != wantHyperAddr.String() || gotSHA != validSHA2 || gotVer || gotH != 425 {
		t.Fatalf("expected fallback to newest COMMUNITY audit for hypercycle, got id=%d addr=%s sha=%s ver=%v h=%d", gotID, gotAddr, gotSHA, gotVer, gotH)
	}

	tid3 := RunLiveDefenseProbe(cross(cur), "UNVERIFIED CALLER BANNER")
	if traces[tid3].Verified {
		t.Fatalf("expected outsider trace to be unverified")
	}

	home := Render("")
	if !strings.Contains(home, "data:image/svg+xml;base64,") {
		t.Fatalf("expected Base64 SVG in home render")
	}
	if !strings.Contains(home, continuumPkg) {
		t.Fatalf("expected continuum attestation in home render")
	}
	if !strings.Contains(home, wantContinuumAddr.String()) {
		t.Fatalf("expected TargetAddr %s in home render", wantContinuumAddr.String())
	}
	if !strings.Contains(home, "0123456789ab..") {
		t.Fatalf("expected truncated 12-hex SHA-256 column in home render, got:\n%s", home)
	}
	if !strings.Contains(home, "[Agent / gnomcp Feed (:agent)](/r/nym-parallax804/parallax:agent)") {
		t.Fatalf("expected :agent feed link in home render")
	}
	if !strings.Contains(home, "VERIFIED") || !strings.Contains(home, "COMMUNITY") {
		t.Fatalf("expected VERIFIED and COMMUNITY tiers in home render")
	}

	// Decode hero SVG and verify it renders verified Trace #2 (NOT outsider Trace #3) and has zero stale strings.
	heroXML := decodeFirstSVG(t, home)
	if !strings.Contains(heroXML, "TRACE #2") || strings.Contains(heroXML, "UNVERIFIED CALLER BANNER") {
		t.Fatalf("hero SVG hijacked by unverified caller: %s", heroXML)
	}

	tp1 := Render("trace/1")
	tp1XML := decodeFirstSVG(t, tp1)
	if strings.Contains(tp1XML, "001") || strings.Contains(tp1XML, "r/parallax/v1") {
		t.Fatalf("stale namespace string found in trace/1 SVG: %s", tp1XML)
	}

	agentFeed := Render("agent")
	if len(agentFeed) >= 1800 {
		t.Fatalf("expected :agent feed < 1800 bytes, got %d bytes", len(agentFeed))
	}
	if strings.Contains(agentFeed, "data:image/svg+xml") {
		t.Fatalf("expected NO Base64 SVG in :agent feed")
	}
	if !strings.Contains(agentFeed, "sha256="+validSHA1) {
		t.Fatalf("expected sha256=%s in :agent feed:\n%s", validSHA1, agentFeed)
	}
	if !strings.Contains(agentFeed, "GetLatestAudit") || !strings.Contains(agentFeed, "gno_eval") || !strings.Contains(agentFeed, "gno_call") {
		t.Fatalf("expected GetLatestAudit and gnomcp commands in :agent feed:\n%s", agentFeed)
	}
}

func decodeFirstSVG(t *testing.T, md string) string {
	const prefix = "data:image/svg+xml;base64,"
	idx := strings.Index(md, prefix)
	if idx == -1 {
		t.Fatalf("missing Base64 SVG in markdown")
	}
	rest := md[idx+len(prefix):]
	end := strings.Index(rest, ")")
	if end == -1 {
		t.Fatalf("unterminated Base64 SVG markdown link")
	}
	raw, err := base64.StdEncoding.DecodeString(rest[:end])
	if err != nil {
		t.Fatalf("failed decoding SVG base64: %v", err)
	}
	return string(raw)
}
