package guarded

import (
	"strings"
	"testing"

	"gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/checker"
)

const op address = "g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec"

func TestTakeoverRefused(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(op))
	Setup(cross(cur))
	id := DemoPropose(cross(cur), "bob", "bob", 1000)
	DemoVote(cross(cur), id, "bob")
	DemoDelegate(cross(cur), "ann", "bob")
	// The guard refuses di -> bob. A refused call aborts, so check the ledger directly.
	if err := dao.Book.Delegate("di", "bob"); err == nil {
		t.Fatalf("guard must refuse di -> bob")
	}
	if err := dao.Execute(id); err == nil {
		t.Fatalf("payout must fail: bob has only 50 of 100 votes")
	}
	page := Render("")
	for _, want := range []string{"# Guarded DAO", "Sway guard: on", "**1,000** points in the treasury", "**Open**", "[!WARNING] AMBER"} {
		if !strings.Contains(page, want) {
			t.Fatalf("expected %q in:\n%s", want, page)
		}
	}
	if checker.Verdict(selfPath) != "amber" {
		t.Fatalf("checker verdict should be amber, got %s", checker.Verdict(selfPath))
	}
	w := checker.Render("whatif?dao=" + selfPath + "&from=di&to=bob")
	if !strings.Contains(w, "[!CAUTION] Takeover") {
		t.Fatalf("what-if should warn about a takeover:\n%s", w)
	}
}
