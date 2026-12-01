package alpha

import (
	"strings"
	"testing"
)

func TestStrangerCannotJoin(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")))

	r := revive(func() {
		Join(cross(cur))
	})
	if r == nil || strings.Contains(Render(""), "**PulseLoop**") {
		t.Fatal("only the owner may join")
	}
}

func TestOwnerJoins(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	Join(cross(cur))

	got := Render("")
	if !strings.Contains(got, "**PulseLoop**") {
		t.Fatalf("footer missing: %s", got)
	}
}
