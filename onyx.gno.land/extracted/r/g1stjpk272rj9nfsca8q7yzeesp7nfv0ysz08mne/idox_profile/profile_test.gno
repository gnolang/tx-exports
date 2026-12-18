package idox_profile

import (
	"strings"
	"testing"
)

func TestMemberPassEvolution(cur realm, t *testing.T) {
	alice := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(alice))
	ClaimMemberPass(cross(cur), "Edwin", "ed25519:demoSessionKey")

	if got := Render("json/member/" + alice.String()); !strings.Contains(got, `"stage":1`) {
		t.Fatalf("expected stage 1, got: %s", got)
	}
	if got := Render("svg/" + alice.String()); !strings.Contains(got, "<svg") {
		t.Fatalf("expected svg output")
	}

	testing.SetRealm(testing.NewUserRealm(admin))
	RecordActivity(cross(cur), alice, 6, 1, 0, false)
	if got := Render("json/member/" + alice.String()); !strings.Contains(got, `"stage":2`) {
		t.Fatalf("expected stage 2, got: %s", got)
	}

	RecordActivity(cross(cur), alice, 0, 0, 1, true)
	if got := Render("json/member/" + alice.String()); !strings.Contains(got, `"stage":4`) {
		t.Fatalf("expected stage 4, got: %s", got)
	}
	if got := Render("svg/" + alice.String()); !strings.Contains(got, "#B48A3E") {
		t.Fatalf("expected stage 4 gold aura in svg")
	}
}
