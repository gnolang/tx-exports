package opendao

import (
	"strings"
	"testing"

	"gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway"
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
	for _, want := range []string{"Treasury: **0 demo points**", "bob: 1000 points", "Status: **executed**", "**RED**"} {
		if !strings.Contains(page, want) {
			t.Fatalf("expected %q in:\n%s", want, page)
		}
	}
	if sway.Verdict(selfPath) != "red" {
		t.Fatalf("sway verdict should be red, got %s", sway.Verdict(selfPath))
	}
}
