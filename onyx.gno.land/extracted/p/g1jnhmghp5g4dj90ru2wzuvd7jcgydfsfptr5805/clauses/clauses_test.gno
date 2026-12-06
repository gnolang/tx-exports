package clauses

import (
	"strings"
	"testing"
)

func TestAnalyzeCleanClause(t *testing.T) {
	text := "Contractor will deliver the audited Gno smart contract within 14 days. Liability is capped at fees paid and IP transfers upon full escrow release."
	rep := AnalyzeClause(text)

	if rep.Score != 0 {
		t.Fatalf("expected score 0 for clean clause, got %d", rep.Score)
	}
	if rep.Grade != GradeLow {
		t.Fatalf("expected grade LOW, got %s", rep.Grade)
	}
	if len(rep.Findings) != 0 {
		t.Fatalf("expected 0 findings, got %d", len(rep.Findings))
	}
	if len(rep.DigestSHA256) != 64 {
		t.Fatalf("expected 64-char sha256 hex digest, got %d (%q)", len(rep.DigestSHA256), rep.DigestSHA256)
	}
	if rep.WordCount < 20 {
		t.Fatalf("expected word count >= 20, got %d", rep.WordCount)
	}
}

func TestAnalyzeHighRiskClause(t *testing.T) {
	text := "Vendor accepts unlimited liability and irrevocably assigns all intellectual property immediately. Client may terminate at any time without notice and pay net 90 with unlimited revisions."
	rep := AnalyzeClause(text)

	if rep.Score < 60 {
		t.Fatalf("expected score >= 60 (CRITICAL), got %d", rep.Score)
	}
	if rep.Grade != GradeCritical {
		t.Fatalf("expected grade CRITICAL, got %s", rep.Grade)
	}
	if len(rep.Findings) != 5 {
		t.Fatalf("expected 5 findings (CL-01, CL-02, CL-03, CL-07, CL-08), got %d", len(rep.Findings))
	}
}

func TestScoreCappedAt100(t *testing.T) {
	text := "unlimited liability; terminate at any time without notice; irrevocably assigns all intellectual property; automatically renew; solely indemnify; worldwide non-compete; net 120; unlimited revisions; forfeit all fees; waives right to jury"
	rep := AnalyzeClause(text)

	if rep.Score != 100 {
		t.Fatalf("expected score capped at 100, got %d", rep.Score)
	}
	if len(rep.Findings) != 10 {
		t.Fatalf("expected all 10 findings, got %d", len(rep.Findings))
	}
}

func TestFingerprintDeterministic(t *testing.T) {
	a := Fingerprint("  Section 1: Escrow release upon approval.  ")
	b := Fingerprint("Section 1: Escrow release upon approval.")
	if a != b {
		t.Fatalf("expected normalized fingerprints to match: %s vs %s", a, b)
	}
	c := Fingerprint("Section 1: Escrow release upon approval!")
	if a == c {
		t.Fatalf("expected different text to yield different digest")
	}
}

func TestReportToJSON(t *testing.T) {
	rep := AnalyzeClause(`Vendor agrees to "auto-renew" terms and net-90 billing.`)
	out := ReportToJSON(rep)
	if !strings.Contains(out, `"grade":"MEDIUM"`) {
		t.Fatalf("expected MEDIUM grade in JSON: %s", out)
	}
	if !strings.Contains(out, `"CL-04"`) || !strings.Contains(out, `"CL-07"`) {
		t.Fatalf("expected CL-04 and CL-07 in JSON: %s", out)
	}
}
