package nametag

import (
	"strings"
	"testing"

	"gno.land/p/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/stoolrules"
)

func alice() address {
	return address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
}

func bob() address {
	return address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")
}

func reset() {
	records = nil
}

func TestSetOverwriteAndClear(cur realm, t *testing.T) {
	reset()
	if applySet(alice(), "A") != stoolrules.ErrNameLen {
		t.Fatal("short name should fail")
	}
	if applySet(alice(), "ada!") != stoolrules.ErrNameChar {
		t.Fatal("punctuation should fail")
	}
	if err := applySet(alice(), "Ada"); err != "" {
		t.Fatal(err)
	}
	if Of(alice()) != "Ada" {
		t.Fatalf("got %q", Of(alice()))
	}
	if err := applySet(alice(), "Ada L"); err != "" {
		t.Fatal(err)
	}
	if Of(alice()) != "Ada L" || len(records) != 1 {
		t.Fatalf("overwrite records=%d name=%q", len(records), Of(alice()))
	}
	if err := applySet(bob(), "Bob"); err != "" {
		t.Fatal(err)
	}
	if Of(alice()) != "Ada L" || Of(bob()) != "Bob" {
		t.Fatal("names crossed")
	}
	if applyClear(address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")) != errNoName {
		t.Fatal("clear missing")
	}
	if err := applyClear(alice()); err != "" {
		t.Fatal(err)
	}
	if Of(alice()) != "" || Of(bob()) != "Bob" {
		t.Fatal("clear hit the wrong name")
	}
}

func TestSetAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice()))
	Set(cross(cur), "Ada")
	if Of(alice()) != "Ada" {
		t.Fatal(Of(alice()))
	}
	home := Render("")
	if !strings.Contains(home, "Ada") {
		t.Fatal(home)
	}
	if !strings.Contains(home, "/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/stool:who/"+alice().String()) {
		t.Fatal(home)
	}
	one := Render(alice().String())
	if !strings.Contains(one, "# Ada") || !strings.Contains(one, alice().String()) {
		t.Fatal(one)
	}
	if !strings.Contains(Render("not-an-address"), "not an address") {
		t.Fatal(Render("not-an-address"))
	}
	testing.SetRealm(testing.NewUserRealm(bob()))
	Set(cross(cur), "Bob")
	if Of(alice()) != "Ada" || Of(bob()) != "Bob" {
		t.Fatal("public set crossed users")
	}
	testing.SetRealm(testing.NewUserRealm(alice()))
	Clear(cross(cur))
	if Of(alice()) != "" {
		t.Fatal("clear failed")
	}
	blank := Render(alice().String())
	if !strings.Contains(blank, "has not set a display name") {
		t.Fatal(blank)
	}
}

func TestRenderEmpty(t *testing.T) {
	reset()
	if !strings.Contains(Render(""), "No names yet.") {
		t.Fatal(Render(""))
	}
	if !strings.Contains(Render("/"), "No names yet.") {
		t.Fatal("leading slash")
	}
}
