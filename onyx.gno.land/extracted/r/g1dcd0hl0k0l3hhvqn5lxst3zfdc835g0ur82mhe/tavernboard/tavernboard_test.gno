package tavernboard

import (
	"strings"
	"testing"
)

// Plain valid bech32 address literals, in the style of the examples in
// gnolang/gno. Deliberately no gno.land/p/... imports in the tests: the
// realm itself only uses the standard library, so `gno test` stays fully
// offline and does not need to fetch pure packages from a remote RPC.
var (
	alice = address("g1dg7cgrdevgt80c7m5x3vy6k2dywts9hkrptpw0")
	bob   = address("g1lhmlntfyxgtax4hwrtwtts80qga5h3m0e892kh")
)

// resetState gives every test a clean slate. Tests in one package share
// package-level state, exactly like on-chain state is shared.
func resetState() {
	totalCheckIns = 0
	lastVisitDay = make(map[address]int64)
	visitCount = make(map[address]int)
	messages = nil
}

func TestCheckInCountsOncePerDay(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))

	got := CheckIn(cross(cur))
	if !strings.Contains(got, "checked in") {
		t.Fatalf("first check-in: got %q", got)
	}
	if TotalCheckIns() != 1 {
		t.Fatalf("total check-ins = %d, want 1", TotalCheckIns())
	}
	if VisitCount(alice) != 1 {
		t.Fatalf("alice visits = %d, want 1", VisitCount(alice))
	}
	if LastVisitDay(alice) != today() {
		t.Fatalf("alice last visit day = %d, want %d", LastVisitDay(alice), today())
	}

	// Same day again: must not count twice.
	got = CheckIn(cross(cur))
	if got != "already checked in today" {
		t.Fatalf("second check-in same day: got %q", got)
	}
	if TotalCheckIns() != 1 || VisitCount(alice) != 1 {
		t.Fatalf("after duplicate check-in: total=%d alice=%d, want 1/1",
			TotalCheckIns(), VisitCount(alice))
	}
}

func TestCheckInNextDayCountsAgain(t *testing.T) {
	resetState()
	day := today()
	if got := checkIn(alice, day); !strings.Contains(got, "checked in") {
		t.Fatalf("day 1: got %q", got)
	}
	if got := checkIn(alice, day+1); !strings.Contains(got, "checked in") {
		t.Fatalf("day 2: got %q", got)
	}
	if VisitCount(alice) != 2 || TotalCheckIns() != 2 {
		t.Fatalf("visits=%d total=%d, want 2/2", VisitCount(alice), TotalCheckIns())
	}
	if LastVisitDay(alice) != day+1 {
		t.Fatalf("last visit day = %d, want %d", LastVisitDay(alice), day+1)
	}
}

func TestPostMessage(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(bob))

	got := PostMessage(cross(cur), "hello tavern")
	if !strings.Contains(got, "posted") {
		t.Fatalf("post: got %q", got)
	}
	if MessageCount() != 1 {
		t.Fatalf("message count = %d, want 1", MessageCount())
	}
	if messages[0].Author != bob || messages[0].Text != "hello tavern" {
		t.Fatalf("stored message = %+v", messages[0])
	}
}

func TestPostMessageRejectsEmptyAndLong(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))

	if got := PostMessage(cross(cur), "   "); got != "error: empty message" {
		t.Fatalf("empty post: got %q", got)
	}
	long := strings.Repeat("x", maxMessageLen+1)
	if got := PostMessage(cross(cur), long); got != "error: message too long" {
		t.Fatalf("long post: got %q", got)
	}
	if MessageCount() != 0 {
		t.Fatalf("message count = %d, want 0", MessageCount())
	}
}

func TestBoardKeepsOnlyLatestMessages(t *testing.T) {
	resetState()
	for i := 0; i < maxMessages+5; i++ {
		postMessage(alice, "note", today())
	}
	if MessageCount() != maxMessages {
		t.Fatalf("message count = %d, want %d", MessageCount(), maxMessages)
	}
}

func TestRenderShowsTotalsAndMessages(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	CheckIn(cross(cur))
	PostMessage(cross(cur), "first round is on me")

	out := Render("")
	if !strings.Contains(out, "TavernBoard") {
		t.Fatalf("render missing title:\n%s", out)
	}
	if !strings.Contains(out, "Total check-ins: 1") {
		t.Fatalf("render missing total:\n%s", out)
	}
	if !strings.Contains(out, "first round is on me") {
		t.Fatalf("render missing message:\n%s", out)
	}
}
