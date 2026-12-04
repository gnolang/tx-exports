package parallax

import (
	"encoding/base64"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestAuditAttestationInvariantProbeAndHeroProtection(cur realm, t *testing.T) {
	adm := Admin()
	if adm.IsValid() {
		testing.SetRealm(testing.NewUserRealm(adm))
	} else {
		auditor := testutils.TestAddress("auditor")
		adminAddr = auditor
		testing.SetRealm(testing.NewUserRealm(auditor))
	}

	aid := RegisterAudit(
		cross(cur),
		"gno.land/r/nym-continuum001/continuum",
		0,
		"1a,1b,2,3,4,SubRealm,Apply",
		"Zero Interrealm-v2 findings; nominal IsCanonical and cur.Sub verified",
	)
	if aid != 1 {
		t.Fatalf("expected audit id=1, got %d", aid)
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

	// Random community caller cannot hijack the homepage hero SVG banner.
	outsider := testutils.TestAddress("outsider")
	testing.SetRealm(testing.NewUserRealm(outsider))
	tid3 := RunLiveDefenseProbe(cross(cur), "UNVERIFIED CALLER BANNER")
	if traces[tid3].Verified {
		t.Fatalf("expected outsider trace to be unverified")
	}

	home := Render("")
	if !strings.Contains(home, "data:image/svg+xml;base64,") {
		t.Fatalf("expected Base64 SVG in home render")
	}
	if !strings.Contains(home, "gno.land/r/nym-continuum001/continuum") {
		t.Fatalf("expected continuum attestation in home render")
	}
	if !strings.Contains(home, "[Agent / gnomcp Feed (:agent)](/r/nym-parallax001/parallax:agent)") {
		t.Fatalf("expected :agent feed link in home render")
	}
	if !strings.Contains(home, "VERIFIED") || !strings.Contains(home, "COMMUNITY") {
		t.Fatalf("expected VERIFIED and COMMUNITY tiers in home render")
	}

	// Decode hero SVG and verify it renders verified Trace #2 (NOT outsider Trace #3) and has zero stale "v1" strings.
	heroXML := decodeFirstSVG(t, home)
	if !strings.Contains(heroXML, "TRACE #2") || strings.Contains(heroXML, "UNVERIFIED CALLER BANNER") {
		t.Fatalf("hero SVG hijacked by unverified caller: %s", heroXML)
	}

	tp1 := Render("trace/1")
	tp1XML := decodeFirstSVG(t, tp1)
	if strings.Contains(tp1XML, "r/parallax/v1") {
		t.Fatalf("stale v1 string found in trace/1 SVG: %s", tp1XML)
	}

	agentFeed := Render("agent")
	if len(agentFeed) >= 1800 {
		t.Fatalf("expected :agent feed < 1800 bytes, got %d bytes", len(agentFeed))
	}
	if strings.Contains(agentFeed, "data:image/svg+xml") {
		t.Fatalf("expected NO Base64 SVG in :agent feed")
	}
	if !strings.Contains(agentFeed, "gno_eval") || !strings.Contains(agentFeed, "gno_call") {
		t.Fatalf("expected gnomcp commands in :agent feed: %s", agentFeed)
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
