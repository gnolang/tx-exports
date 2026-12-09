package secondshelf

import (
	"strings"
	"testing"
)

var (
	poster  = address("g1poster00000000000000000000000000000000")
	claimer = address("g1claimer0000000000000000000000000000000")
)

func TestPostClaimCollect(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(poster))
	id := PostItem(cross(cur), "Ayam kremes surplus", "12 portions", "Shelter Timur PDAM", 6)
	if id != 1 {
		t.Fatalf("expected id 1, got %d", id)
	}
	testing.SetRealm(testing.NewUserRealm(claimer))
	ClaimItem(cross(cur), id)
	if got := GetItem(id); !strings.Contains(got, "status=claimed") {
		t.Fatalf("expected claimed, got %s", got)
	}
	testing.SetRealm(testing.NewUserRealm(poster))
	ConfirmPickup(cross(cur), id)
	if got := Stats(); !strings.Contains(got, "rescued=1") {
		t.Fatalf("expected rescued=1, got %s", got)
	}
}

func TestReleaseAndCancel(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(poster))
	id := PostItem(cross(cur), "Nasi box", "20 boxes", "UNS gate", 3)
	testing.SetRealm(testing.NewUserRealm(claimer))
	ClaimItem(cross(cur), id)
	ReleaseClaim(cross(cur), id)
	if got := GetItem(id); !strings.Contains(got, "status=open") {
		t.Fatalf("expected open after release, got %s", got)
	}
	testing.SetRealm(testing.NewUserRealm(poster))
	CancelItem(cross(cur), id)
	if got := GetItem(id); !strings.Contains(got, "status=cancelled") {
		t.Fatalf("expected cancelled, got %s", got)
	}
}

func TestRender(cur realm, t *testing.T) {
	out := Render("")
	if !strings.Contains(out, "SecondShelf") {
		t.Fatalf("render missing title: %s", out)
	}
}
