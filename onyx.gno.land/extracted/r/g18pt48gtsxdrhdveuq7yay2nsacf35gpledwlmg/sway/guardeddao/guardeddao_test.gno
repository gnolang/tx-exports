package guardeddao

import (
	"strings"
	"testing"

	"gno.land/r/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway"
)

const op address = "g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec"

func TestGuardHolds(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(op))
	Setup(cross(cur))
	id := DemoPropose(cross(cur), "bob", "bob", 1000)
	DemoVote(cross(cur), id, "bob")
	DemoDelegate(cross(cur), "ann", "bob")
	// The guard refuses di -> bob, and the treasury cannot be drained.
	// (Refused calls abort, so the test checks the state the guard protects.)
	_, after := dao.Book.WhatIfDelegate("di", "bob")
	if after.Verdict != "red" {
		t.Fatalf("what-if should show red, got %s", after.Verdict)
	}
	if dao.Book.Delegate("di", "bob") == nil {
		t.Fatalf("guard must refuse di -> bob")
	}
	page := Render("")
	for _, want := range []string{"Sway guard: on.", "Treasury: **1000 demo points**", "Status: **open**", "**AMBER**"} {
		if !strings.Contains(page, want) {
			t.Fatalf("expected %q in:\n%s", want, page)
		}
	}
	if sway.Verdict(selfPath) != "amber" {
		t.Fatalf("sway verdict should be amber, got %s", sway.Verdict(selfPath))
	}
}
