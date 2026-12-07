package registry

import (
	"strings"
	"testing"
)

const (
	alice = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	bob   = "g14a9hgmpt3ywfa8g8kxj6z2lmn4xmtnsn2g6q7d"
)

func reset() {
	assessments = nil
	seen = make(map[string]bool)
	bySubject = make(map[string]*aggregate)
}

func asUser(addr string) {
	testing.SetRealm(testing.NewUserRealm(address(addr)))
}

func TestSubmitAndReadback(cur realm, t *testing.T) {
	reset()
	asUser(alice)
	msg := Submit(cross(cur), "gno.land/r/demo/counter", 80, 70, 90, 100, "solid")
	if !strings.HasPrefix(msg, "ok: score=87 fingerprint=") {
		t.Fatalf("unexpected submit result: %s", msg)
	}
	if TotalAssessments() != 1 {
		t.Fatalf("expected 1 assessment, got %d", TotalAssessments())
	}
	if Average("gno.land/r/demo/counter") != 87 {
		t.Fatalf("expected avg 87, got %d", Average("gno.land/r/demo/counter"))
	}
	if Count("gno.land/r/demo/counter") != 1 {
		t.Fatalf("expected count 1, got %d", Count("gno.land/r/demo/counter"))
	}
}

func TestDuplicateRejected(cur realm, t *testing.T) {
	reset()
	asUser(alice)
	Submit(cross(cur), "gno.land/r/demo/counter", 80, 70, 90, 100, "first")
	msg := Submit(cross(cur), "gno.land/r/demo/counter", 10, 10, 10, 10, "second")
	if !strings.HasPrefix(msg, "error:") {
		t.Fatalf("duplicate should be rejected, got %s", msg)
	}
	if TotalAssessments() != 1 {
		t.Fatalf("duplicate must not be stored, got %d", TotalAssessments())
	}
}

func TestDifferentReviewerAllowed(cur realm, t *testing.T) {
	reset()
	asUser(alice)
	Submit(cross(cur), "gno.land/r/demo/counter", 80, 70, 90, 100, "alice")
	asUser(bob)
	msg := Submit(cross(cur), "gno.land/r/demo/counter", 0, 0, 0, 0, "bob")
	if !strings.HasPrefix(msg, "ok:") {
		t.Fatalf("second reviewer must be allowed, got %s", msg)
	}
	if TotalAssessments() != 2 {
		t.Fatalf("expected 2 assessments, got %d", TotalAssessments())
	}
	// (87 + 0) / 2 = 43
	if Average("gno.land/r/demo/counter") != 43 {
		t.Fatalf("expected avg 43, got %d", Average("gno.land/r/demo/counter"))
	}
	if Count("gno.land/r/demo/counter") != 2 {
		t.Fatalf("expected count 2, got %d", Count("gno.land/r/demo/counter"))
	}
}

func TestEmptySubjectRejected(cur realm, t *testing.T) {
	reset()
	asUser(alice)
	msg := Submit(cross(cur), "", 80, 70, 90, 100, "note")
	if !strings.HasPrefix(msg, "error:") {
		t.Fatalf("empty subject should be rejected, got %s", msg)
	}
	if TotalAssessments() != 0 {
		t.Fatal("empty subject must not be stored")
	}
}

func TestHasAssessed(cur realm, t *testing.T) {
	reset()
	asUser(alice)
	if HasAssessed(alice, "gno.land/r/demo/x") {
		t.Fatal("should be false before submit")
	}
	Submit(cross(cur), "gno.land/r/demo/x", 80, 70, 90, 100, "note")
	if !HasAssessed(alice, "gno.land/r/demo/x") {
		t.Fatal("should be true after submit")
	}
	if HasAssessed(bob, "gno.land/r/demo/x") {
		t.Fatal("bob should still be false")
	}
}

func TestAssessmentAtAudit(cur realm, t *testing.T) {
	reset()
	asUser(alice)
	Submit(cross(cur), "gno.land/r/demo/counter", 80, 70, 90, 100, "note here")
	if TotalAssessments() != 1 {
		t.Fatal("expected one assessment")
	}
	a := AssessmentAt(0)
	if a.Subject != "gno.land/r/demo/counter" || a.Total != 87 {
		t.Fatalf("audit readback wrong: %+v", a)
	}
	if len(a.Fingerprint) != 64 {
		t.Fatalf("fingerprint should be 64 hex chars, got %d", len(a.Fingerprint))
	}
	if a.Reviewer != alice {
		t.Fatalf("reviewer should be alice, got %s", a.Reviewer)
	}
	if AssessmentAt(99).Subject != "" {
		t.Fatal("out-of-range should return empty struct")
	}
}

func TestRenderContainsLeaderboard(cur realm, t *testing.T) {
	reset()
	asUser(alice)
	Submit(cross(cur), "gno.land/r/demo/counter", 80, 70, 90, 100, "solid")
	out := Render("")
	if !strings.Contains(out, "Leaderboard") {
		t.Fatal("render missing leaderboard")
	}
	if !strings.Contains(out, "gno.land/r/demo/counter") {
		t.Fatal("render missing subject")
	}
	if !strings.Contains(out, "87") {
		t.Fatal("render missing score")
	}
}

func TestBest(cur realm, t *testing.T) {
	reset()
	asUser(alice)
	Submit(cross(cur), "gno.land/r/demo/low", 0, 0, 0, 0, "low")
	asUser(bob)
	Submit(cross(cur), "gno.land/r/demo/high", 100, 100, 100, 100, "high")
	if Best() != "gno.land/r/demo/high" {
		t.Fatalf("best should be high subject, got %s", Best())
	}
}
