package allowancegate

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
)

var (
	own   = testutils.TestAddress("owner")
	agt   = testutils.TestAddress("agent")
	shop  = testutils.TestAddress("shop")
	other = testutils.TestAddress("other")
)

func setup() {
	owner, agent = own, agt
	paused = false
	perCall, winCap, winLen = 100, 250, 10000
	winFrom, winUsed = 0, 0
	allow = map[address]bool{shop: true}
	pays = nil
}

func TestOverCapQueues(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(agt))
	if got := Pay(cross(cur), string(shop), 101, "too big"); got != "queued:0" {
		t.Fatalf("over per-call cap: got %q", got)
	}
	if pays[0].status != "queued" {
		t.Fatalf("status %q", pays[0].status)
	}
}

func TestNotAllowlistedQueues(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(agt))
	if got := Pay(cross(cur), string(other), 10, "stranger"); got != "queued:0" {
		t.Fatalf("not allowlisted: got %q", got)
	}
}

func TestOwnerApprovesAndRejects(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(agt))
	Pay(cross(cur), string(shop), 101, "big")
	Pay(cross(cur), string(other), 10, "stranger")
	testing.SetRealm(testing.NewUserRealm(own))
	if got := Reject(cross(cur), 1); got != "rejected" {
		t.Fatalf("reject: %q", got)
	}
	if pays[0].status != "queued" {
		t.Fatalf("big payment should stay queued, got %q", pays[0].status)
	}
}
