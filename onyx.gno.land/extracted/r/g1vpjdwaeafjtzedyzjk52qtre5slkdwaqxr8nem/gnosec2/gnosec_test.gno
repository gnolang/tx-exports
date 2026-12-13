// Unit tests for the GnoSec realm. Run with: gno test -v .
// State-changing functions are crossing (cur realm), so tests take a realm
// context and call them with cross(cur). A panic inside a crossing call
// aborts, so panic tests use revive() instead of recover().
package gnosec2

import "testing"

func TestPostFinding(cur realm, t *testing.T) {
	id := PostFinding(cross(cur), "gno.land/r/alice/demo", "Reentrancy in Withdraw", "High", "Withdraw updates the balance after the external call.")
	if id != 1 {
		t.Fatalf("expected first finding ID 1, got %d", id)
	}
	f := GetFinding(1)
	if f.Status != "open" {
		t.Fatalf("expected status open, got %q", f.Status)
	}
	if f.Severity != "High" {
		t.Fatalf("expected severity High, got %q", f.Severity)
	}
	if TotalFindings() != 1 {
		t.Fatalf("expected 1 finding, got %d", TotalFindings())
	}
}

func TestInvalidSeverityPanics(cur realm, t *testing.T) {
	r := revive(func() {
		PostFinding(cross(cur), "gno.land/r/alice/demo", "Bad severity", "Fatal", "This severity does not exist.")
	})
	if r == nil {
		t.Fatalf("expected PostFinding to panic on invalid severity")
	}
}

func TestEmptyTitlePanics(cur realm, t *testing.T) {
	r := revive(func() {
		PostFinding(cross(cur), "gno.land/r/alice/demo", "", "Low", "No title.")
	})
	if r == nil {
		t.Fatalf("expected PostFinding to panic on empty title")
	}
}

func TestLifecycle(cur realm, t *testing.T) {
	id := PostFinding(cross(cur), "gno.land/r/bob/vault", "Missing access control on Pause", "Critical", "Anyone can call Pause.")
	Acknowledge(cross(cur), id)
	if GetFinding(id).Status != "acknowledged" {
		t.Fatalf("expected acknowledged, got %q", GetFinding(id).Status)
	}
	MarkFixed(cross(cur), id)
	if GetFinding(id).Status != "fixed" {
		t.Fatalf("expected fixed, got %q", GetFinding(id).Status)
	}
	if CountByStatus("fixed") != 1 {
		t.Fatalf("expected 1 fixed finding, got %d", CountByStatus("fixed"))
	}
}

func TestDismiss(cur realm, t *testing.T) {
	id := PostFinding(cross(cur), "gno.land/r/bob/vault", "Typo in docs", "Info", "README says 'recieve'.")
	Dismiss(cross(cur), id)
	if GetFinding(id).Status != "dismissed" {
		t.Fatalf("expected dismissed, got %q", GetFinding(id).Status)
	}
}

func TestCounts(cur realm, t *testing.T) {
	PostFinding(cross(cur), "gno.land/r/alice/demo", "Unchecked return", "Medium", "Return value ignored.")
	PostFinding(cross(cur), "gno.land/r/alice/demo", "Gas griefing", "Low", "Loop over unbounded list.")
	if CountBySeverity("Medium") != 1 {
		t.Fatalf("expected 1 Medium finding, got %d", CountBySeverity("Medium"))
	}
	if CountBySeverity("Critical") != 1 {
		t.Fatalf("expected 1 Critical finding, got %d", CountBySeverity("Critical"))
	}
	if CountByStatus("open") != 3 {
		// 1 open from TestPostFinding + 2 open added here; the
		// Lifecycle finding is fixed and the Dismiss one is dismissed.
		t.Fatalf("expected 3 open findings, got %d", CountByStatus("open"))
	}
}

func TestAcknowledgeFixedPanics(cur realm, t *testing.T) {
	id := PostFinding(cross(cur), "gno.land/r/alice/demo", "Already fixed", "Low", "Fixed in a later version.")
	MarkFixed(cross(cur), id)
	r := revive(func() {
		Acknowledge(cross(cur), id)
	})
	if r == nil {
		t.Fatalf("expected Acknowledge to panic on a fixed finding")
	}
}
