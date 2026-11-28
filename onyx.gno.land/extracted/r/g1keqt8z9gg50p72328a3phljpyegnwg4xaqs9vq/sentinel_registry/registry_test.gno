package sentinel_registry

import (
	"strings"
	"testing"
)

const (
	testAuditor = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	sampleSHA1  = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
	sampleSHA2  = "8f434346648f6b96df89dda901c5176b10a6d83961dd3c1ac88b59b2dc327aa4"
)

func resetRegistryState() {
	auditHistory = make(map[string][]*AuditRecord)
	latestAudits = make(map[string]*AuditRecord)
	realmOrder = nil
	totalAudits = 0
}

func assertPanics(t *testing.T, name string, fn func()) {
	t.Helper()
	defer func() {
		if r := recover(); r == nil {
			t.Fatalf("%s: expected panic, got none", name)
		}
	}()
	fn()
}

func TestPublishAndRender(cur realm, t *testing.T) {
	resetRegistryState()
	testing.SetRealm(testing.NewUserRealm(testAuditor))

	PublishAudit(
		cross(cur),
		"gno.land/r/demo/safe_vault",
		sampleSHA1,
		100,
		"A",
		0,
		0,
		0,
		"All onyx-1 security checks passed",
	)

	if got := GetTotalAudits(); got != 1 {
		t.Fatalf("expected total audits 1, got %d", got)
	}
	if got := GetAuditCount("gno.land/r/demo/safe_vault"); got != 1 {
		t.Fatalf("expected realm audit count 1, got %d", got)
	}

	summary, ok := GetLatestAudit("gno.land/r/demo/safe_vault")
	if !ok {
		t.Fatal("expected GetLatestAudit to return true")
	}
	if !strings.Contains(summary, "100/100 (Grade A)") {
		t.Fatalf("unexpected summary: %s", summary)
	}
	if !strings.Contains(summary, string(testAuditor)) {
		t.Fatalf("expected auditor in summary, got: %s", summary)
	}

	indexOut := Render("")
	if !strings.Contains(indexOut, "Gno-Sentinel On-Chain Audit Registry") {
		t.Fatalf("missing header in index render: %s", indexOut)
	}
	if !strings.Contains(indexOut, "gno.land/r/demo/safe_vault") {
		t.Fatalf("missing realm path in index render: %s", indexOut)
	}
	if !strings.Contains(indexOut, "100/100") {
		t.Fatalf("missing score in index render: %s", indexOut)
	}

	detailOut := Render("gno.land/r/demo/safe_vault")
	if !strings.Contains(detailOut, sampleSHA1) {
		t.Fatalf("missing full SHA256 in detail render: %s", detailOut)
	}
	if !strings.Contains(detailOut, "All onyx-1 security checks passed") {
		t.Fatalf("missing notes in detail render: %s", detailOut)
	}

	missingOut := Render("gno.land/r/unknown/realm")
	if !strings.Contains(missingOut, "Audit Not Found") {
		t.Fatalf("expected not found message, got: %s", missingOut)
	}
}

func TestMultipleAuditsHistory(cur realm, t *testing.T) {
	resetRegistryState()
	testing.SetRealm(testing.NewUserRealm(testAuditor))

	target := "gno.land/r/demo/dex"
	PublishAudit(cross(cur), target, sampleSHA1, 65, "C", 1, 2, 1, "Initial scan: CEI issue found")
	PublishAudit(cross(cur), target, sampleSHA2, 100, "A", 0, 0, 0, "Remediated and verified")

	if got := GetTotalAudits(); got != 2 {
		t.Fatalf("expected total audits 2, got %d", got)
	}
	if got := GetAuditCount(target); got != 2 {
		t.Fatalf("expected 2 audits for target, got %d", got)
	}

	summary, ok := GetLatestAudit(target)
	if !ok {
		t.Fatal("expected latest audit to exist")
	}
	if !strings.Contains(summary, "100/100 (Grade A)") || !strings.Contains(summary, sampleSHA2) {
		t.Fatalf("latest audit did not update properly: %s", summary)
	}

	detailOut := Render(target)
	if !strings.Contains(detailOut, "Audit #1") || !strings.Contains(detailOut, "Audit #2") {
		t.Fatalf("expected both audit entries in detail render: %s", detailOut)
	}
	if !strings.Contains(detailOut, "Initial scan: CEI issue found") || !strings.Contains(detailOut, "Remediated and verified") {
		t.Fatalf("expected notes from both audits in detail render: %s", detailOut)
	}
}

func TestValidationErrors(t *testing.T) {
	resetRegistryState()

	assertPanics(t, "empty realmPath", func() {
		validateAuditInput("   ", sampleSHA1, 100, "A", 0, 0, 0)
	})

	assertPanics(t, "short sha256", func() {
		validateAuditInput("gno.land/r/demo/test", "abcd", 100, "A", 0, 0, 0)
	})

	assertPanics(t, "non-hex sha256", func() {
		badSHA := strings.Repeat("z", 64)
		validateAuditInput("gno.land/r/demo/test", badSHA, 100, "A", 0, 0, 0)
	})

	assertPanics(t, "score below 0", func() {
		validateAuditInput("gno.land/r/demo/test", sampleSHA1, -1, "F", 0, 0, 0)
	})

	assertPanics(t, "score above 100", func() {
		validateAuditInput("gno.land/r/demo/test", sampleSHA1, 101, "A", 0, 0, 0)
	})

	assertPanics(t, "invalid grade", func() {
		validateAuditInput("gno.land/r/demo/test", sampleSHA1, 80, "E", 0, 0, 0)
	})

	assertPanics(t, "negative findings", func() {
		validateAuditInput("gno.land/r/demo/test", sampleSHA1, 80, "B", -1, 0, 0)
	})
}
