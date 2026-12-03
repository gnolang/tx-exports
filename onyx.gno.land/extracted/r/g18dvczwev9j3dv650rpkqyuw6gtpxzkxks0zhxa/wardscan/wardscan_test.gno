package wardscan

import (
	"strings"
	"testing"
)

const (
	testAuditor = address("g18dvczwev9j3dv650rpkqyuw6gtpxzkxks0zhxa")
	testPeer    = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	validHashA  = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	validHashB  = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
)

func resetRegistry() {
	nextReportID = 0
	reports = nil
	pkgOrder = nil
	latestByPkg = make(map[string]uint64)
	historyByPkg = make(map[string][]uint64)
	disputesByID = make(map[uint64][]*Dispute)
}

func mustAbort(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("%s: expected abort", label)
	}
}

func TestSubmitVerifyAndRender(cur realm, t *testing.T) {
	resetRegistry()
	testing.SetOriginCaller(testAuditor)
	testing.SetRealm(testing.NewUserRealm(testAuditor))

	id1 := SubmitReport(
		cross(cur),
		"gno.land/r/demo/vault",
		validHashA,
		62,
		1, 2, 1, 0,
		"Initial audit flagged unsafe escape",
		"v1.0.0",
	)
	if id1 != 1 {
		t.Fatalf("expected id 1, got %d", id1)
	}
	if !VerifySourceHash("gno.land/r/demo/vault", validHashA) {
		t.Fatal("expected VerifySourceHash true for validHashA")
	}
	if VerifySourceHash("gno.land/r/demo/vault", validHashB) {
		t.Fatal("expected VerifySourceHash false for validHashB")
	}

	// Second version of the same package updates latest while preserving history.
	id2 := SubmitReport(
		cross(cur),
		"gno.land/r/demo/vault",
		validHashB,
		100,
		0, 0, 0, 0,
		"Patched with wardguard",
		"v1.0.0",
	)
	if id2 != 2 || ReportCount() != 2 {
		t.Fatalf("expected id2=2 count=2, got %d/%d", id2, ReportCount())
	}
	if !VerifySourceHash("gno.land/r/demo/vault", validHashB) {
		t.Fatal("expected latest hash to match validHashB")
	}

	latestJSON := GetLatestReport("gno.land/r/demo/vault")
	if !strings.Contains(latestJSON, `"grade":"A+"`) || !strings.Contains(latestJSON, `"score":100`) {
		t.Fatalf("unexpected GetLatestReport JSON: %s", latestJSON)
	}

	home := Render("")
	if !strings.Contains(home, "data:image/svg+xml;base64,") {
		t.Fatalf("home missing SVG data URI badge: %s", home)
	}
	if !strings.Contains(home, "gno.land/r/demo/vault") {
		t.Fatalf("home missing audited package: %s", home)
	}

	detail := Render("report/2")
	if !strings.Contains(detail, validHashB) || !strings.Contains(detail, "Package Audit History") {
		t.Fatalf("detail missing expected sections: %s", detail)
	}
}

func TestDisputeAndSanitization(cur realm, t *testing.T) {
	resetRegistry()
	testing.SetOriginCaller(testAuditor)
	testing.SetRealm(testing.NewUserRealm(testAuditor))

	id := SubmitReport(
		cross(cur),
		"gno.land/r/demo/xss",
		validHashA,
		88,
		0, 0, 1, 1,
		"Summary <script>alert(1)</script> | [evil](javascript:x)",
		"v1.0.0",
	)

	testing.SetOriginCaller(testPeer)
	testing.SetRealm(testing.NewUserRealm(testPeer))
	DisputeReport(cross(cur), id, "Dispute <img src=x onerror=alert(1)> | breakout")

	detail := Render("report/1")
	if strings.Contains(detail, "<script>") || strings.Contains(detail, "<img ") {
		t.Fatalf("Render leaked raw HTML tags: %s", detail)
	}
	if !strings.Contains(detail, "Community Disputes (1)") {
		t.Fatalf("expected 1 dispute in detail: %s", detail)
	}

	notFound := Render("report/<script>alert(9)</script>")
	if strings.Contains(notFound, "<script>") {
		t.Fatalf("404 Render leaked raw HTML tag: %s", notFound)
	}
}

func TestValidationGuards(cur realm, t *testing.T) {
	resetRegistry()
	testing.SetOriginCaller(testAuditor)
	testing.SetRealm(testing.NewUserRealm(testAuditor))

	mustAbort(t, "bad pkg prefix", func() {
		SubmitReport(cross(cur), "evil.com/r/x", validHashA, 90, 0, 0, 0, 0, "ok", "v1")
	})
	mustAbort(t, "bad sha256", func() {
		SubmitReport(cross(cur), "gno.land/r/demo/a", "not-a-hash", 90, 0, 0, 0, 0, "ok", "v1")
	})
	mustAbort(t, "score out of range", func() {
		SubmitReport(cross(cur), "gno.land/r/demo/a", validHashA, 105, 0, 0, 0, 0, "ok", "v1")
	})
	mustAbort(t, "dispute missing report", func() {
		DisputeReport(cross(cur), 999, "does not exist")
	})

	// Non-EOA code realm caller must be rejected by AssertOriginCall.
	codeCaller := testing.NewCodeRealm("gno.land/r/evil/proxy")
	testing.SetRealm(codeCaller)
	mustAbort(t, "cross-realm submit blocked", func() {
		SubmitReport(cross(cur), "gno.land/r/demo/a", validHashA, 90, 0, 0, 0, 0, "ok", "v1")
	})
}
