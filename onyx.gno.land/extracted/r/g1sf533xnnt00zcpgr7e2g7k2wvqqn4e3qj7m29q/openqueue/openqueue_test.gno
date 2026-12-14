package openqueue

import (
	"strings"
	"testing"
)

var (
	adminAddr = address("g1tpl6j3t5cq44n3ndl09rtp3cfmx90hck86j34z")
	aliceAddr = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	bobAddr   = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
)

func reset() {
	admin = adminAddr
	queue = nil
	nextTicket = 1
	servedCount = 0
	lastServed = ""
}

func mustPanic(t *testing.T, substr string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected panic containing %q, got none", substr)
	}
	if !strings.Contains(r.(string), substr) {
		t.Fatalf("panic %q does not contain %q", r, substr)
	}
}

func TestJoinPositionCancel(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	if pos := Join(cross(cur), "Alice", "first"); pos != 1 {
		t.Fatalf("alice position = %d, want 1", pos)
	}
	testing.SetOriginCaller(bobAddr)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	if pos := Join(cross(cur), "Bob", ""); pos != 2 {
		t.Fatalf("bob position = %d, want 2", pos)
	}
	if PositionOf(string(aliceAddr)) != 1 || PositionOf(string(bobAddr)) != 2 {
		t.Fatalf("PositionOf mismatch")
	}
	testing.SetOriginCaller(bobAddr)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	mustPanic(t, "already in the queue", func() { Join(cross(cur), "Bob2", "") })
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	if !Cancel(cross(cur)) {
		t.Fatalf("alice cancel returned false")
	}
	if PositionOf(string(bobAddr)) != 1 {
		t.Fatalf("bob should move to position 1 after alice cancels")
	}
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	if Cancel(cross(cur)) {
		t.Fatalf("second cancel should return false")
	}
}

func TestProcessNextAdminOnly(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Join(cross(cur), "Alice", "")
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	mustPanic(t, "only the admin", func() { ProcessNext(cross(cur)) })
	testing.SetOriginCaller(adminAddr)
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	served := ProcessNext(cross(cur))
	if !strings.Contains(served, "Alice") {
		t.Fatalf("served = %q, want Alice", served)
	}
	if QueueLength() != 0 || ServedCount() != 1 {
		t.Fatalf("queue/served = %d/%d, want 0/1", QueueLength(), ServedCount())
	}
	testing.SetOriginCaller(adminAddr)
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	mustPanic(t, "queue is empty", func() { ProcessNext(cross(cur)) })
}

func TestValidationAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	mustPanic(t, "name must not be empty", func() { Join(cross(cur), "  ", "") })
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	mustPanic(t, "must not contain", func() { Join(cross(cur), "A|B", "") })
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Join(cross(cur), "Alice", "window seat")
	out := Render("")
	if !strings.Contains(out, "Alice") || !strings.Contains(out, "Waiting: 1") {
		t.Fatalf("render missing queue info:\n%s", out)
	}
}
