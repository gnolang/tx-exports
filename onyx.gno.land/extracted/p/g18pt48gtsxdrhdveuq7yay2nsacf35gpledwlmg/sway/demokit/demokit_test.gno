package demokit

import (
	"strings"
	"testing"
)

func TestTakeoverWithoutGuard(t *testing.T) {
	d := New("Open DAO", false, 1000)
	id, err := d.Propose("bob", "bob", 1000)
	if err != nil {
		t.Fatal(err)
	}
	if err := d.Vote(id, "bob"); err != nil {
		t.Fatal(err)
	}
	if d.Execute(id) == nil {
		t.Fatalf("bob alone (30%%) must not pass")
	}
	if err := d.Book.Delegate("ann", "bob"); err != nil {
		t.Fatal(err)
	}
	if err := d.Book.Delegate("di", "bob"); err != nil {
		t.Fatal(err)
	}
	if yes, total := d.YesWeight(id); yes != 65 || total != 100 {
		t.Fatalf("yes=%d total=%d", yes, total)
	}
	if err := d.Execute(id); err != nil {
		t.Fatalf("bob with 65%% should pass: %v", err)
	}
	if d.Treasury != 0 || d.Paid["bob"] != 1000 {
		t.Fatalf("treasury=%d paid=%d", d.Treasury, d.Paid["bob"])
	}
	page := d.Render("/check", "/history")
	if !strings.Contains(page, "Status: **executed**") || !strings.Contains(page, "bob: 1000 points") {
		t.Fatalf("page:\n%s", page)
	}
}

func TestGuardStopsTakeover(t *testing.T) {
	d := New("Guarded DAO", true, 1000)
	id, _ := d.Propose("bob", "bob", 1000)
	d.Vote(id, "bob")
	if err := d.Book.Delegate("ann", "bob"); err != nil {
		t.Fatalf("amber step should be allowed: %v", err)
	}
	if d.Book.Delegate("di", "bob") == nil {
		t.Fatalf("guard must refuse the hand-over that makes bob decisive")
	}
	if d.Execute(id) == nil {
		t.Fatalf("bob with 50%% must not pass")
	}
	if d.Treasury != 1000 {
		t.Fatalf("treasury must be untouched, got %d", d.Treasury)
	}
	if !strings.Contains(d.Render("/c", "/h"), "Sway guard: on.") {
		t.Fatalf("guard line missing")
	}
}

func TestVotingRules(t *testing.T) {
	d := New("X", false, 100)
	if _, err := d.Propose("zed", "zed", 10); err == nil {
		t.Fatalf("non-member must not propose")
	}
	if _, err := d.Propose("bob", "bob", 101); err == nil {
		t.Fatalf("amount above treasury must fail")
	}
	id, _ := d.Propose("bob", "cy", 50)
	d.Book.Delegate("ann", "bob")
	if d.Vote(id, "ann") == nil {
		t.Fatalf("a member who handed its votes away must not vote")
	}
	if d.Vote(id, "bob") != nil || d.Vote(id, "bob") == nil {
		t.Fatalf("bob votes once only")
	}
	if d.Vote(99, "bob") == nil {
		t.Fatalf("unknown proposal must fail")
	}
	// Majority from several members passes: bob(50 with ann) + cy 20 = 70.
	d.Vote(id, "cy")
	if err := d.Execute(id); err != nil {
		t.Fatal(err)
	}
	if d.Execute(id) == nil {
		t.Fatalf("cannot execute twice")
	}
}
