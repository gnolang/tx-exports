package ledger

import (
	"testing"

	"gno.land/p/g18pt48gtsxdrhdveuq7yay2nsacf35gpledwlmg/sway/power"
)

func demo(guard bool) *Ledger {
	l := New(power.Threshold{Num: 1, Den: 2}, 2, guard)
	l.SetWeight("bob", 30)
	l.SetWeight("ann", 20)
	l.SetWeight("cy", 20)
	l.SetWeight("di", 15)
	l.SetWeight("ed", 15)
	return l
}

func TestStoryGreenAmberRed(t *testing.T) {
	l := demo(false)
	if v := l.Analyze().Verdict; v != power.Green {
		t.Fatalf("start: want green, got %s", v)
	}
	if err := l.Delegate("ann", "bob"); err != nil {
		t.Fatal(err)
	}
	if r := l.Analyze(); r.Verdict != power.Amber || r.PassNumber != 2 {
		t.Fatalf("after ann->bob: got %s pass=%d", r.Verdict, r.PassNumber)
	}
	if err := l.Delegate("di", "bob"); err != nil {
		t.Fatal(err)
	}
	if r := l.Analyze(); r.Verdict != power.Red || r.Controllers[0].ID != "bob" || r.Controllers[0].Weight != 65 {
		t.Fatalf("after di->bob: got %s top=%s/%d", r.Verdict, r.Controllers[0].ID, r.Controllers[0].Weight)
	}
}

func TestGuardRefusesRed(t *testing.T) {
	l := demo(true)
	if err := l.Delegate("ann", "bob"); err != nil {
		t.Fatalf("amber should be allowed: %v", err)
	}
	if err := l.Delegate("di", "bob"); err == nil {
		t.Fatalf("guard should refuse a hand-over that makes bob decide alone")
	}
	if r := l.Analyze(); r.Verdict != power.Amber {
		t.Fatalf("refused change must not stick, got %s", r.Verdict)
	}
}

func TestLoopRefused(t *testing.T) {
	l := demo(false)
	l.Delegate("ann", "bob")
	if err := l.Delegate("bob", "ann"); err == nil {
		t.Fatalf("loop should be refused")
	}
	if l.Analyze().Verdict == power.Grey {
		t.Fatalf("ledger must stay readable after refusing a loop")
	}
}

func TestWhatIfChangesNothing(t *testing.T) {
	l := demo(false)
	before, after := l.WhatIfDelegate("ann", "bob")
	if before.Verdict != power.Green || after.Verdict != power.Amber {
		t.Fatalf("got %s -> %s", before.Verdict, after.Verdict)
	}
	if l.Analyze().Verdict != power.Green {
		t.Fatalf("what-if must not change the ledger")
	}
}

func TestUndelegateAndBadInput(t *testing.T) {
	l := demo(false)
	l.Delegate("ann", "bob")
	l.Undelegate("ann")
	if l.Analyze().Verdict != power.Green {
		t.Fatalf("undelegate should restore green")
	}
	if l.Delegate("ann", "zed") == nil {
		t.Fatalf("unknown member must be refused")
	}
	if l.SetWeight("bad name!", 5) == nil {
		t.Fatalf("invalid id must be refused")
	}
	if l.SetWeight("neg", -1) == nil {
		t.Fatalf("negative votes must be refused")
	}
}

func TestGuardOnWeight(t *testing.T) {
	l := demo(true)
	if l.SetWeight("bob", 200) == nil {
		t.Fatalf("guard should refuse giving bob a majority")
	}
	if l.Holders()[0].Weight != 30 {
		t.Fatalf("refused weight change must not stick")
	}
}
