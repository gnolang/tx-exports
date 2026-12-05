package tavernpass

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"testing"
)

func TestLifecycle(cur realm, t *testing.T) {
	events = nil
	badges = map[string]bool{}
	byHolder = map[address]int64{}
	testing.SetRealm(testing.NewUserRealm(address("g1organizer000000000000000000000000000")))

	sum := sha256.Sum256([]byte("tavern-secret"))
	id := CreateEvent(cross(cur), "Gnome Tavern Demo Night", 2, hex.EncodeToString(sum[:]))
	if id != 1 {
		t.Fatalf("event id = %d, want 1", id)
	}
	ClaimBadge(cross(cur), id, "tavern-secret")
	if !HasBadge(id, address("g1organizer000000000000000000000000000")) {
		t.Fatalf("badge not recorded")
	}
	if got := BadgeCount(address("g1organizer000000000000000000000000000")); got != 1 {
		t.Fatalf("badge count = %d, want 1", got)
	}
	if !strings.Contains(Holders(id), "g1organizer") {
		t.Fatalf("holder list missing organizer: %s", Holders(id))
	}
	CloseEvent(cross(cur), id)
	if events[0].Open {
		t.Fatalf("event still open after close")
	}
	if !strings.Contains(Render(""), "Gnome Tavern Demo Night") {
		t.Fatalf("index render missing event")
	}
	if !strings.Contains(Render("e/1"), "1 / 2") {
		t.Fatalf("event render missing claim count: %s", Render("e/1"))
	}
}
