package shiplog

import (
	"crypto/bech32"
	"strings"
	"testing"
)

var (
	alice = testAddress("alice")
	bob   = testAddress("bob")
)

// testAddress derives a deterministic bech32 address from a name.
// It mirrors gno.land/p/nt/testutils so tests need no external
// package downloads.
func testAddress(name string) address {
	if len(name) > 20 {
		panic("address name cannot be greater than 20 bytes")
	}
	raw := []byte("____________________")
	copy(raw[:], name)
	converted, err := bech32.ConvertBits(raw, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

func resetState() {
	projects = nil
	nameIndex = map[string]int{}
	kudosGiven = map[string]bool{}
}

// expectPanic fails the test if fn does not panic. Use it for
// local (non-crossing) calls, whose panics are caught by recover().
func expectPanic(t *testing.T, what string, fn func()) {
	t.Helper()
	didPanic := true
	defer func() {
		_ = recover()
		if !didPanic {
			t.Fatalf("expected panic: %s", what)
		}
	}()
	fn()
	didPanic = false
}

// expectAbort fails the test if fn does not abort. A panic inside a
// crossing call (cross(cur)) surfaces as an abort, not a regular
// panic, so it must be caught with revive() instead of recover().
func expectAbort(t *testing.T, what string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("expected abort: %s", what)
	}
}

func TestRegisterProject(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterProject(cross(cur), "Alpha", "https://example.com/alpha")
	if id != 0 {
		t.Fatalf("first project ID = %d, want 0", id)
	}
	if got := ProjectCount(); got != 1 {
		t.Fatalf("ProjectCount = %d, want 1", got)
	}
	if projects[0].Owner != alice {
		t.Fatalf("owner = %s, want %s", projects[0].Owner, alice)
	}

	// Same name by someone else: still taken (names are global).
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, "duplicate name", func() {
		RegisterProject(cross(cur), "Alpha", "")
	})
	// Empty name.
	expectAbort(t, "empty name", func() {
		RegisterProject(cross(cur), "   ", "")
	})
	// A different name works and gets the next ID.
	id = RegisterProject(cross(cur), "Beta", "")
	if id != 1 {
		t.Fatalf("second project ID = %d, want 1", id)
	}
}

func TestCheckInFlow(t *testing.T) {
	resetState()
	projects = append(projects, &Project{
		ID: 0, Name: "Alpha", Owner: alice, LastDay: -1,
	})
	nameIndex["Alpha"] = 0
	p := projects[0]

	// Day 100: first check-in. Streak 1, +10 points.
	msg := applyCheckIn(alice, 0, "day one", 100)
	if !strings.Contains(msg, "streak 1") || p.Streak != 1 || p.Points != 10 || p.TotalDays != 1 {
		t.Fatalf("day100: msg=%q streak=%d points=%d days=%d", msg, p.Streak, p.Points, p.TotalDays)
	}
	// Day 101: consecutive. Streak 2, +11 points.
	applyCheckIn(alice, 0, "day two", 101)
	if p.Streak != 2 || p.Points != 21 || p.TotalDays != 2 {
		t.Fatalf("day101: streak=%d points=%d days=%d, want 2/21/2", p.Streak, p.Points, p.TotalDays)
	}
	// Day 101 again: duplicate, nothing changes, no extra entry.
	msg = applyCheckIn(alice, 0, "same day again", 101)
	if !strings.Contains(msg, "already checked in") {
		t.Fatalf("duplicate msg = %q", msg)
	}
	if p.TotalDays != 2 || p.Points != 21 || len(p.Entries) != 2 {
		t.Fatalf("duplicate changed state: days=%d points=%d entries=%d", p.TotalDays, p.Points, len(p.Entries))
	}
	// Day 104: gap of 2 missed days. Streak resets to 1, +10 points.
	applyCheckIn(alice, 0, "back after a break", 104)
	if p.Streak != 1 || p.Points != 31 || p.TotalDays != 3 {
		t.Fatalf("day104: streak=%d points=%d days=%d, want 1/31/3", p.Streak, p.Points, p.TotalDays)
	}
}

func TestCheckInGuards(t *testing.T) {
	resetState()
	projects = append(projects, &Project{
		ID: 0, Name: "Alpha", Owner: alice, LastDay: -1,
	})
	nameIndex["Alpha"] = 0

	expectPanic(t, "non-owner check-in", func() {
		applyCheckIn(bob, 0, "not mine", 100)
	})
	expectPanic(t, "empty note", func() {
		applyCheckIn(alice, 0, "  ", 100)
	})
	expectPanic(t, "note too long", func() {
		applyCheckIn(alice, 0, strings.Repeat("x", 281), 100)
	})
	expectPanic(t, "unknown project", func() {
		applyCheckIn(alice, 99, "ghost", 100)
	})
	// Exactly 280 characters is fine.
	applyCheckIn(alice, 0, strings.Repeat("x", 280), 100)
	if projects[0].TotalDays != 1 {
		t.Fatalf("280-char note should be accepted, days=%d", projects[0].TotalDays)
	}
}

func TestKudos(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterProject(cross(cur), "Alpha", "")
	basePoints := projects[id].Points

	// Bob gives kudos: +5 points, count 1.
	testing.SetRealm(testing.NewUserRealm(bob))
	Kudos(cross(cur), id)
	if projects[id].KudosCount != 1 || projects[id].Points != basePoints+5 {
		t.Fatalf("after kudos: count=%d points=%d, want 1/%d",
			projects[id].KudosCount, projects[id].Points, basePoints+5)
	}
	// Bob cannot kudos twice.
	expectAbort(t, "double kudos", func() {
		Kudos(cross(cur), id)
	})
	// Alice cannot kudos her own project.
	testing.SetRealm(testing.NewUserRealm(alice))
	expectAbort(t, "self kudos", func() {
		Kudos(cross(cur), id)
	})
}

func TestExportedCheckInSameDay(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterProject(cross(cur), "Alpha", "")

	msg := CheckIn(cross(cur), id, "shipped something")
	if !strings.Contains(msg, "checked in on") {
		t.Fatalf("first CheckIn msg = %q", msg)
	}
	msg = CheckIn(cross(cur), id, "second note same day")
	if !strings.Contains(msg, "already checked in") {
		t.Fatalf("second CheckIn msg = %q", msg)
	}
	if projects[id].TotalDays != 1 {
		t.Fatalf("TotalDays = %d, want 1", projects[id].TotalDays)
	}
}

func TestSanitizeInline(t *testing.T) {
	got := sanitizeInline("a [click](https://evil.example)\nnext <b>line</b> | x")
	want := "a \\[click\\]\\(https://evil.example\\) next &lt;b&gt;line&lt;/b&gt; \\| x"
	if got != want {
		t.Fatalf("sanitizeInline:\n got %q\nwant %q", got, want)
	}
	if got := sanitizeInline("plain text"); got != "plain text" {
		t.Fatalf("plain text changed: %q", got)
	}
}

func TestRender(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterProject(cross(cur), "Alpha", "https://example.com/alpha")
	applyCheckIn(alice, id, "first day of shipping", 100)
	applyCheckIn(alice, id, "second day of shipping", 101)

	home := Render("")
	if !strings.Contains(home, "Alpha") || !strings.Contains(home, "Points") {
		t.Fatalf("home render missing project:\n%s", home)
	}
	page := Render("p/0")
	if !strings.Contains(page, "second day of shipping") ||
		!strings.Contains(page, "Total check-in days: 2") {
		t.Fatalf("project render wrong:\n%s", page)
	}
	user := Render("u/" + alice.String())
	if !strings.Contains(user, "Alpha") {
		t.Fatalf("user render missing project:\n%s", user)
	}
	if got := Render("p/99"); !strings.Contains(got, "not found") {
		t.Fatalf("unknown project render = %q", got)
	}
	if got := Render("nonsense"); !strings.Contains(got, "Unknown page") {
		t.Fatalf("unknown path render = %q", got)
	}
	// Leaderboard order: Beta registers but has no check-ins,
	// so Alpha (21 points) must rank first.
	testing.SetRealm(testing.NewUserRealm(bob))
	RegisterProject(cross(cur), "Beta", "")
	home = Render("")
	if strings.Index(home, "Alpha") > strings.Index(home, "Beta") {
		t.Fatalf("leaderboard order wrong:\n%s", home)
	}
}
