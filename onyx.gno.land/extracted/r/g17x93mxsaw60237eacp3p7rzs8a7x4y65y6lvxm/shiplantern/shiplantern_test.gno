package shiplantern

import (
	"strings"
	"testing"
)

// Test-only addresses (valid bech32, no keys or funds behind them).
var (
	alice = address("g15v3we80crm42yt93qr6pgfywcvzuca7f4ptuxv")
	bob   = address("g1df4c40hevuq2uft0jf7ma0rrzhqk377pzcendc")
	carol = address("g1u04qje4jd03s48wwtrc2neye3p2n94fk7cl669")
)

func reset() {
	projects = nil
	ships = nil
	realmPaths = map[string]bool{}
	endorsed = map[string]bool{}
}

// aborts runs fn and fails the test unless it panics with a message
// containing sub. Realm panics cross a crossing boundary, so revive()
// is required instead of defer/recover.
func aborts(t *testing.T, sub string, fn func()) {
	t.Helper()
	ex := revive(fn)
	if ex == nil {
		t.Fatalf("expected panic containing %q, got none", sub)
	}
	if !strings.Contains(ex.(string), sub) {
		t.Fatalf("expected panic containing %q, got %v", sub, ex)
	}
}

func TestRegisterAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterProject(cross(cur), "Lantern Demo", "gno.land/r/demo/lantern", "tool", "A demo project.")
	if id != 1 || ProjectCount() != 1 {
		t.Fatalf("expected first project id 1, got %d (count %d)", id, ProjectCount())
	}
	board := Render("")
	if !strings.Contains(board, "Lantern Demo") || !strings.Contains(board, "Dark") {
		t.Fatalf("board should list the new dark lantern:\n%s", board)
	}
}

func TestRegisterValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	aborts(t, "must not be empty", func() {
		RegisterProject(cross(cur), "  ", "gno.land/r/demo/x", "tool", "d")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	aborts(t, "must start with", func() {
		RegisterProject(cross(cur), "X", "example.com/x", "tool", "d")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProject(cross(cur), "X", "gno.land/r/demo/x", "tool", "d")
	testing.SetRealm(testing.NewUserRealm(bob))
	aborts(t, "already exists", func() {
		RegisterProject(cross(cur), "Copycat", "gno.land/r/demo/x", "tool", "d")
	})
}

func TestLogShipOwnerOnlyAndScore(cur realm, t *testing.T) {
	reset()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterProject(cross(cur), "Shipper", "gno.land/r/demo/shipper", "dapp", "Ships weekly.")

	testing.SetRealm(testing.NewUserRealm(bob))
	aborts(t, "only the project owner", func() {
		LogShip(cross(cur), id, "Fake release", "https://example.com/fake")
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	aborts(t, "proof must be", func() {
		LogShip(cross(cur), id, "No proof", "trust me")
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	if n := LogShip(cross(cur), id, "v1.0 live on testnet", "https://example.com/v1"); n != 1 {
		t.Fatalf("expected 1 ship, got %d", n)
	}
	// 1 ship (10) + fresh (20) = 30 -> Lit.
	if s := LanternScore(id); s != 30 {
		t.Fatalf("expected score 30, got %d", s)
	}
	if m := Milestone(id); m != "Lit" {
		t.Fatalf("expected tier Lit, got %s", m)
	}
	page := Render("project/1")
	if !strings.Contains(page, "v1.0 live on testnet") {
		t.Fatalf("project page should show the ship log:\n%s", page)
	}
}

func TestEndorseRules(cur realm, t *testing.T) {
	reset()
	testing.SetHeight(500)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterProject(cross(cur), "Glow", "gno.land/r/demo/glow", "game", "Glows.")

	testing.SetRealm(testing.NewUserRealm(alice))
	aborts(t, "cannot endorse their own", func() { Endorse(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(bob))
	if n := Endorse(cross(cur), id); n != 1 {
		t.Fatalf("expected 1 endorsement, got %d", n)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	aborts(t, "already endorsed", func() { Endorse(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(carol))
	Endorse(cross(cur), id)
	// 0 ships + 2 endorsements*7 + no freshness = 14.
	if s := LanternScore(id); s != 14 {
		t.Fatalf("expected score 14, got %d", s)
	}
}

func TestFreshnessDimsOverTime(cur realm, t *testing.T) {
	reset()
	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterProject(cross(cur), "Dimmer", "gno.land/r/demo/dimmer", "tool", "Dims.")
	testing.SetRealm(testing.NewUserRealm(alice))
	LogShip(cross(cur), id, "v1", "gno.land/r/demo/dimmer")
	if s := LanternScore(id); s != 30 {
		t.Fatalf("fresh score should be 30, got %d", s)
	}
	testing.SetHeight(1000 + 60000) // age 60k blocks -> +5
	if s := LanternScore(id); s != 15 {
		t.Fatalf("aged score should be 15, got %d", s)
	}
	testing.SetHeight(1000 + 500000) // age 500k blocks -> +0
	if s := LanternScore(id); s != 10 {
		t.Fatalf("stale score should be 10, got %d", s)
	}
}

func TestLeaderboardOrderAndEscaping(cur realm, t *testing.T) {
	reset()
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(alice))
	quiet := RegisterProject(cross(cur), "Quiet | # One", "gno.land/r/demo/quiet", "tool", "q")
	testing.SetRealm(testing.NewUserRealm(bob))
	busy := RegisterProject(cross(cur), "Busy", "gno.land/r/demo/busy", "tool", "b")
	testing.SetRealm(testing.NewUserRealm(bob))
	LogShip(cross(cur), busy, "v1", "https://example.com/v1")
	testing.SetRealm(testing.NewUserRealm(bob))
	LogShip(cross(cur), busy, "v2", "https://example.com/v2")

	board := Render("")
	busyAt := strings.Index(board, "Busy")
	quietAt := strings.Index(board, "Quiet")
	if busyAt < 0 || quietAt < 0 || busyAt > quietAt {
		t.Fatalf("busier lantern should rank first:\n%s", board)
	}
	if !strings.Contains(board, "Quiet \\| \\# One") {
		t.Fatalf("user text must be escaped in render:\n%s", board)
	}
	if LanternScore(busy) <= LanternScore(quiet) {
		t.Fatalf("busy (%d) should outscore quiet (%d)", LanternScore(busy), LanternScore(quiet))
	}
	if !strings.Contains(Render("how"), "Lantern Score") {
		t.Fatal("how page should explain the score")
	}
	if !strings.Contains(Render("project/99"), "No lantern") {
		t.Fatal("unknown project id should render a friendly message")
	}
}
