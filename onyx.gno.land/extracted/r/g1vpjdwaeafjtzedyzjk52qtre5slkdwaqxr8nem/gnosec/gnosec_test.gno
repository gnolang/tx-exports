// Unit tests for the GnoSec realm. Run with: gno test -v .
package gnosec

import "testing"

func TestPostFinding(t *testing.T) {
	id := PostFinding("gno.land/r/alice/demo", "Reentrancy in Withdraw", "High", "Withdraw updates the balance after the external call.")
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

func TestInvalidSeverityPanics(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatalf("expected PostFinding to panic on invalid severity")
		}
	}()
	PostFinding("gno.land/r/alice/demo", "Bad severity", "Fatal", "This severity does not exist.")
}

func TestEmptyTitlePanics(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatalf("expected PostFinding to panic on empty title")
		}
	}()
	PostFinding("gno.land/r/alice/demo", "", "Low", "No title.")
}

func TestLifecycle(t *testing.T) {
	id := PostFinding("gno.land/r/bob/vault", "Missing access control on Pause", "Critical", "Anyone can call Pause.")
	Acknowledge(id)
	if GetFinding(id).Status != "acknowledged" {
		t.Fatalf("expected acknowledged, got %q", GetFinding(id).Status)
	}
	MarkFixed(id)
	if GetFinding(id).Status != "fixed" {
		t.Fatalf("expected fixed, got %q", GetFinding(id).Status)
	}
	if CountByStatus("fixed") != 1 {
		t.Fatalf("expected 1 fixed finding, got %d", CountByStatus("fixed"))
	}
}

func TestDismiss(t *testing.T) {
	id := PostFinding("gno.land/r/bob/vault", "Typo in docs", "Info", "README says 'recieve'.")
	Dismiss(id)
	if GetFinding(id).Status != "dismissed" {
		t.Fatalf("expected dismissed, got %q", GetFinding(id).Status)
	}
}

func TestCounts(t *testing.T) {
	PostFinding("gno.land/r/alice/demo", "Unchecked return", "Medium", "Return value ignored.")
	PostFinding("gno.land/r/alice/demo", "Gas griefing", "Low", "Loop over unbounded list.")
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

func TestAcknowledgeFixedPanics(t *testing.T) {
	id := PostFinding("gno.land/r/alice/demo", "Already fixed", "Low", "Fixed in a later version.")
	MarkFixed(id)
	defer func() {
		if recover() == nil {
			t.Fatalf("expected Acknowledge to panic on a fixed finding")
		}
	}()
	Acknowledge(id)
}
