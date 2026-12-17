package playground

import (
	"strings"
	"testing"

	"gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/checker"
)

const judge address = "g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec"

func TestAnyoneCanPlay(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(judge))
	Reset(cross(cur))
	Hand(cross(cur), "ann", "bob")
	// With the guard on, di -> bob is refused (refused calls abort, so check the ledger directly).
	if dao.Book.Delegate("di", "bob") == nil {
		t.Fatalf("guard must refuse di -> bob")
	}
	if checker.Verdict(selfPath) != "amber" {
		t.Fatalf("sway verdict should be amber, got %s", checker.Verdict(selfPath))
	}

	// Guard off: the takeover goes through and the treasury is drained.
	Guard(cross(cur), false)
	Hand(cross(cur), "di", "bob")
	id := ProposeFor(cross(cur), "bob", "bob", 1000)
	VoteFor(cross(cur), id, "bob")
	Execute(cross(cur), id)
	if dao.Treasury != 0 {
		t.Fatalf("treasury should be 0, got %d", dao.Treasury)
	}
	if checker.Verdict(selfPath) != "red" {
		t.Fatalf("sway verdict should be red, got %s", checker.Verdict(selfPath))
	}

	// Reset, then the judge joins and tries a takeover with their own account.
	Reset(cross(cur))
	Join(cross(cur), 30)
	Hand(cross(cur), "ann", string(judge))
	if dao.Book.Delegate("bob", string(judge)) == nil {
		t.Fatalf("guard must refuse bob -> judge")
	}
	page := Render("")
	for _, want := range []string{"Sway guard: on", "**1,000** points in the treasury", "## Try it yourself", "<gno-form exec=\"Hand\">", "$help&func=Reset"} {
		if !strings.Contains(page, want) {
			t.Fatalf("expected %q in:\n%s", want, page)
		}
	}
}
