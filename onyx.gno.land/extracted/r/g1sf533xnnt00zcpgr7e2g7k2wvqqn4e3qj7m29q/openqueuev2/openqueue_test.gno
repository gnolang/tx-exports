package openqueuev2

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
	pendingAdmin = ""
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

var (
	carolAddr    = address("g1carol000000000000000000000000000000000")
	deployerAddr = address("g1sf533xnnt00zcpgr7e2g7k2wvqqn4e3qj7m29q")
)

func TestRemoveAdminOnly(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Join(cross(cur), "Alice", "")
	testing.SetOriginCaller(bobAddr)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	Join(cross(cur), "Bob", "")
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	mustPanic(t, "only the admin", func() { Remove(cross(cur), string(bobAddr)) })
	testing.SetOriginCaller(adminAddr)
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	if Remove(cross(cur), string(carolAddr)) {
		t.Fatalf("removing absent address should return false")
	}
	testing.SetOriginCaller(adminAddr)
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	if !Remove(cross(cur), string(aliceAddr)) {
		t.Fatalf("admin remove alice returned false")
	}
	if PositionOf(string(bobAddr)) != 1 || QueueLength() != 1 {
		t.Fatalf("bob should be position 1 after alice removed")
	}
	// Removed address may join again, at the back.
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	if pos := Join(cross(cur), "Alice", "again"); pos != 2 {
		t.Fatalf("alice rejoin position = %d, want 2", pos)
	}
}

func TestTransferAdminTwoStep(cur realm, t *testing.T) {
	reset()
	// Non-admin cannot nominate.
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	mustPanic(t, "only the admin", func() { TransferAdmin(cross(cur), string(deployerAddr)) })
	// Invalid address is rejected and admin is unchanged.
	testing.SetOriginCaller(adminAddr)
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	mustPanic(t, "valid g1 address", func() { TransferAdmin(cross(cur), "g1invalidinvalidinvalidinvalidinvalidinv") })
	if Admin() != string(adminAddr) || PendingAdmin() != "" {
		t.Fatalf("admin/pending changed after invalid transfer")
	}
	// Nomination alone does not move admin rights.
	testing.SetOriginCaller(adminAddr)
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	TransferAdmin(cross(cur), string(deployerAddr))
	if Admin() != string(adminAddr) || PendingAdmin() != string(deployerAddr) {
		t.Fatalf("after nominate admin=%s pending=%s", Admin(), PendingAdmin())
	}
	// A third party cannot accept on the nominee's behalf.
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	mustPanic(t, "only the pending admin", func() { AcceptAdmin(cross(cur)) })
	// Nominee accepts: rights move, pending clears.
	testing.SetOriginCaller(deployerAddr)
	testing.SetRealm(testing.NewUserRealm(deployerAddr))
	AcceptAdmin(cross(cur))
	if Admin() != string(deployerAddr) || PendingAdmin() != "" {
		t.Fatalf("after accept admin=%s pending=%s", Admin(), PendingAdmin())
	}
	// Old admin has lost rights.
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Join(cross(cur), "Alice", "")
	testing.SetOriginCaller(adminAddr)
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	mustPanic(t, "only the admin", func() { ProcessNext(cross(cur)) })
	testing.SetOriginCaller(deployerAddr)
	testing.SetRealm(testing.NewUserRealm(deployerAddr))
	if served := ProcessNext(cross(cur)); !strings.Contains(served, "Alice") {
		t.Fatalf("new admin served = %q, want Alice", served)
	}
}

func TestFifoOrderAndRejoin(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Join(cross(cur), "Alice", "")
	testing.SetOriginCaller(bobAddr)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	Join(cross(cur), "Bob", "")
	testing.SetOriginCaller(carolAddr)
	testing.SetRealm(testing.NewUserRealm(carolAddr))
	Join(cross(cur), "Carol", "")
	for _, want := range []string{"#1 Alice", "#2 Bob", "#3 Carol"} {
		testing.SetOriginCaller(adminAddr)
		testing.SetRealm(testing.NewUserRealm(adminAddr))
		if served := ProcessNext(cross(cur)); !strings.Contains(served, want) {
			t.Fatalf("served = %q, want %q", served, want)
		}
	}
	// Served address may join again with a fresh ticket.
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	if pos := Join(cross(cur), "Alice", "round two"); pos != 1 {
		t.Fatalf("alice rejoin position = %d, want 1", pos)
	}
	if !strings.Contains(Render(""), "#4") {
		t.Fatalf("rejoined ticket should be #4:\n%s", Render(""))
	}
}

func TestRenderEscapesMarkdown(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Join(cross(cur), "**Admin**", "[click](https://example.com) <b>`x`</b>")
	out := Render("")
	if strings.Contains(out, "**Admin**") || strings.Contains(out, "[click](") || strings.Contains(out, "<b>") {
		t.Fatalf("render contains unescaped markdown:\n%s", out)
	}
	if !strings.Contains(out, `\*\*Admin\*\*`) || !strings.Contains(out, `\[click\]`) || !strings.Contains(out, "&lt;b&gt;") {
		t.Fatalf("render missing escaped forms:\n%s", out)
	}
}

func TestControlCharactersRejected(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	mustPanic(t, "control characters", func() { Join(cross(cur), "A\tB", "") })
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	mustPanic(t, "control characters", func() { Join(cross(cur), "Alice", "bad\u0001note") })
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	mustPanic(t, "control characters", func() { Join(cross(cur), "Alice\u202e", "") })
}

func TestQueueFull(cur realm, t *testing.T) {
	reset()
	for i := 0; i < maxQueueSize; i++ {
		queue = append(queue, Entry{Addr: address("g1filler"), Name: "F", Ticket: i + 1})
	}
	testing.SetOriginCaller(aliceAddr)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	mustPanic(t, "queue is full", func() { Join(cross(cur), "Alice", "") })
}
