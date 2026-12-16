package open

import (
	"strings"
	"testing"

	"gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/checker"
)

const op address = "g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec"

func TestTreasuryDrained(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(op))
	Setup(cross(cur))
	id := DemoPropose(cross(cur), "bob", "bob", 1000)
	DemoVote(cross(cur), id, "bob")
	DemoDelegate(cross(cur), "ann", "bob")
	DemoDelegate(cross(cur), "di", "bob")
	Execute(cross(cur), id)
	page := Render("")
	for _, want := range []string{"# Open DAO", "Sway guard: off", "**0** points in the treasury", "bob: 1,000 points", "**Paid out**", "[!CAUTION] RED", "data:image/svg+xml;base64,"} {
		if !strings.Contains(page, want) {
			t.Fatalf("expected %q in:\n%s", want, page)
		}
	}
	if checker.Verdict(selfPath) != "red" {
		t.Fatalf("checker verdict should be red, got %s", checker.Verdict(selfPath))
	}
	check := checker.Render("check/" + selfPath)
	for _, want := range []string{"# Open DAO", "[!CAUTION] RED", "<gno-columns>", "<gno-form path=\"whatif\">", "bob: 65 votes (bob 30 + ann 20 + di 15)"} {
		if !strings.Contains(check, want) {
			t.Fatalf("expected %q in the check page:\n%s", want, check)
		}
	}
}
