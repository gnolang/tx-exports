package realmguard_v2

import (
	"strings"
	"testing"
)

const (
	validHash1 = "a1b2c3d4e5f60718293a4b5c6d7e8f901234567890abcdef1234567890abcdef"
	validHash2 = "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
)

func resetState() {
	latestByPath = make(map[string]*AuditRecord)
	historyByPath = make(map[string][]*AuditRecord)
	totalAudits = 0
}

func TestSubmitAndQueryAudit(cur realm, t *testing.T) {
	resetState()

	SubmitAudit(
		cross(cur),
		"gno.land/r/demo/counter",
		validHash1,
		92,
		0, 0, 1, 0,
		"Clean realm with minor style warning",
	)

	if got := GetTotalAudits(); got != 1 {
		t.Fatalf("expected 1 total audit, got %d", got)
	}
	if got := GetAuditCount("gno.land/r/demo/counter"); got != 1 {
		t.Fatalf("expected 1 audit for counter, got %d", got)
	}
	if !IsTrusted("gno.land/r/demo/counter", 80) {
		t.Fatalf("expected counter to be trusted at minScore 80")
	}
	if !VerifySourceHash("gno.land/r/demo/counter", validHash1) {
		t.Fatalf("expected validHash1 to verify")
	}
	if VerifySourceHash("gno.land/r/demo/counter", validHash2) {
		t.Fatalf("expected mismatched hash to fail verification")
	}

	jsonStr := GetLatestAudit("gno.land/r/demo/counter")
	if !strings.Contains(jsonStr, `"score":92`) {
		t.Fatalf("expected score 92 in JSON, got %s", jsonStr)
	}

	home := Render("")
	if !strings.Contains(home, "gno.land/r/demo/counter") || !strings.Contains(home, "PASS") {
		t.Fatalf("expected counter PASS in home render, got:\n%s", home)
	}

	detail := Render("?realm=gno.land/r/demo/counter")
	if !strings.Contains(detail, validHash1) {
		t.Fatalf("expected full hash in detail render, got:\n%s", detail)
	}
}

func TestMultipleAuditsUpdateLatest(cur realm, t *testing.T) {
	resetState()

	SubmitAudit(cross(cur), "gno.land/r/test/app", validHash1, 40, 1, 1, 0, 0, "Missing cross check")
	SubmitAudit(cross(cur), "gno.land/r/test/app", validHash2, 95, 0, 0, 0, 1, "Fixed cross check")

	if got := GetAuditCount("gno.land/r/test/app"); got != 2 {
		t.Fatalf("expected 2 audits in history, got %d", got)
	}
	latest := GetLatestAudit("gno.land/r/test/app")
	if !strings.Contains(latest, `"score":95`) || !strings.Contains(latest, validHash2) {
		t.Fatalf("expected latest audit to reflect second submission, got %s", latest)
	}
}

func TestValidationHelpers(t *testing.T) {
	if isValidTargetPath("invalid/path") {
		t.Fatalf("expected invalid/path to be rejected")
	}
	if !isValidTargetPath("gno.land/r/demo/counter") || !isValidTargetPath("gno.land/p/demo/avl") {
		t.Fatalf("expected valid gno.land/r/ and gno.land/p/ paths to be accepted")
	}
	if isValidSHA256("tooshort") {
		t.Fatalf("expected short hash to be rejected")
	}
	if !isValidSHA256(validHash1) {
		t.Fatalf("expected valid 64-char hex hash to be accepted")
	}
	if badgeFor(90, 0) != "PASS" || badgeFor(90, 1) != "FAIL" || badgeFor(65, 0) != "WARN" {
		t.Fatalf("unexpected badgeFor classification")
	}
}
