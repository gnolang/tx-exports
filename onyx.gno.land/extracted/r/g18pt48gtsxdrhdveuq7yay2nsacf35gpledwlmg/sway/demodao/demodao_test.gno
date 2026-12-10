package demodao

import (
	"strings"
	"testing"

	"gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway"
)

const (
	op   address = "g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec"
	self         = "gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/demodao"
)

func mustContain(t *testing.T, what, page, want string) {
	if !strings.Contains(page, want) {
		t.Fatalf("%s: expected %q in:\n%s", what, want, page)
	}
}

func TestStory(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(op))

	Setup(cross(cur))
	mustContain(t, "after setup", sway.Render("check/"+self), "**GREEN**")
	if sway.Verdict(self) != "green" {
		t.Fatalf("verdict should be green, got %s", sway.Verdict(self))
	}

	mustContain(t, "what-if", WhatIf("di", "bob"), "GREEN -> AMBER")

	DemoDelegate(cross(cur), "ann", "bob")
	mustContain(t, "after ann->bob", sway.Render("check/"+self), "**AMBER**")

	mustContain(t, "sway what-if", sway.WhatIf(self, "di", "bob"), "could pass proposals alone")

	DemoDelegate(cross(cur), "di", "bob")
	page := sway.Render("check/" + self)
	mustContain(t, "after di->bob", page, "**RED**")
	mustContain(t, "path", page, "bob: 65 votes (bob 30 + ann 20 + di 15)")

	hist := sway.Render("history/" + self)
	mustContain(t, "history", hist, "Cause: di handed votes to bob")
	mustContain(t, "history", hist, "Cause: setup: 5 demo members")
	mustContain(t, "json", sway.Render("json/"+self), "\"verdict\":\"red\"")
	mustContain(t, "home", sway.Render(""), self)

	DemoUndelegate(cross(cur), "di")
	mustContain(t, "after undo", sway.Render("check/"+self), "**AMBER**")
	mustContain(t, "dao page", Render(""), "Demo DAO")
}
