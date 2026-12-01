package realmcheck

import "testing"

func TestSubmitReport(cur realm, t *testing.T) {
	id := SubmitReport(cross(cur), "gno.land/r/demo/counter", 80, "page_ok,render_ok", "has_tests")
	if id != 0 {
		t.Fatalf("expected first report id 0, got %d", id)
	}
	if ReportCount() != 1 {
		t.Fatalf("expected 1 report, got %d", ReportCount())
	}
	got := ReportString(0)
	if got == "not found" {
		t.Fatalf("expected report 0 to exist")
	}
	if ReportString(99) != "not found" {
		t.Fatalf("expected out-of-range id to return not found")
	}
}

func TestCheckScore(cur realm, t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatalf("expected panic for score out of range")
		}
	}()
	checkScore(101)
}

func TestRenderEmpty(cur realm, t *testing.T) {
	out := Render("")
	if out == "" {
		t.Fatalf("expected non-empty Render output")
	}
}
