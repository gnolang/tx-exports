package rsvp

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestRSVPV2_R07_SyncFromHostPreservesCustomCapacityAndHandlesTabs(cur realm, t *testing.T) {
	owner := testutils.TestAddress("v2-r07-owner")

	// Owner directly sets custom capacity 200.
	testing.SetRealm(testing.NewUserRealm(owner))
	Configure(cross(cur), "r07evt", "Custom Event", 200)

	// Host realm calls SyncFromHost with empty cfg and a tab in fallbackTitle.
	testing.SetRealm(testing.NewCodeRealm(croftHostPkgPath))
	SyncFromHost(cross(cur), owner, "r07evt", "Fallback\tTitle", "")

	ev := getEvent(owner, "r07evt")
	if ev == nil {
		t.Fatalf("R-07: event missing")
	}
	if ev.Capacity != 200 {
		t.Fatalf("R-07: SyncFromHost clobbered custom capacity 200 to %d", ev.Capacity)
	}
	if ev.Title != "Custom Event" {
		t.Fatalf("R-07: SyncFromHost clobbered existing title to %q", ev.Title)
	}

	// New event with tab in fallbackTitle must not panic.
	SyncFromHost(cross(cur), owner, "r07tab", "Tab\tEvent", "")
	evTab := getEvent(owner, "r07tab")
	if evTab == nil || evTab.Title != "Tab Event" {
		t.Fatalf("R-07: expected sanitized title 'Tab Event', got %+v", evTab)
	}
}
