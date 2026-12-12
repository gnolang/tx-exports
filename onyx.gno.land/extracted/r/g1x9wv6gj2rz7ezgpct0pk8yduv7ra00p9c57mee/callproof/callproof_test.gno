package callproof

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

var (
	alice = address("g1alice000000000000000000000000000000000")
	bob   = address("g1bob00000000000000000000000000000000000")
)

func reset() {
	calls = nil
	nextID = 0
}

// XAUUSD long: entry 2650, SL 2640 (risk 10), TP 2675 (reward 25 = 2.5R).
func xauHash() string {
	return HashCall("XAUUSD", "long", 2650000000, 2640000000, 2675000000, "s3cret")
}

func TestCommitRevealResolveTP(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Commit(cross(cur), xauHash(), 1000000)
	if id != 1 || Count() != 1 {
		t.Fatalf("id=%d count=%d", id, Count())
	}
	Reveal(cross(cur), id, "XAUUSD", "long", 2650000000, 2640000000, 2675000000, "s3cret")
	r := Resolve(cross(cur), id, 2680000000) // beyond TP
	if r != 250 {
		t.Fatalf("expected +250 (2.50R), got %d", r)
	}
	if !strings.Contains(Render(""), "+2.50R") {
		t.Fatalf("leaderboard missing score:\n%s", Render(""))
	}
}

func TestResolveSLAndPartial(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Commit(cross(cur), xauHash(), 1000000)
	Reveal(cross(cur), id, "XAUUSD", "long", 2650000000, 2640000000, 2675000000, "s3cret")
	if r := Resolve(cross(cur), id, 2639000000); r != -100 {
		t.Fatalf("SL hit must be -100, got %d", r)
	}

	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id = Commit(cross(cur), xauHash(), 1000000)
	Reveal(cross(cur), id, "XAUUSD", "long", 2650000000, 2640000000, 2675000000, "s3cret")
	// Exit halfway to TP: +12.5 on 10 risk = +1.25R.
	if r := Resolve(cross(cur), id, 2662500000); r != 125 {
		t.Fatalf("partial must be +125, got %d", r)
	}
}

// Pins the cross-language commitment: the Python CLI must produce this
// exact hash for the same call (tests/test_cli.py asserts the same value).
func TestHashMatchesPythonCLI(t *testing.T) {
	want := "177595a2b361eabe3f358f0a72a8c36a3272ea0eabfc892d1532a4d3955767f6"
	if got := xauHash(); got != want {
		t.Fatalf("hash mismatch: %s != %s", got, want)
	}
}

func TestShortScoring(t *testing.T) {
	// Short BTC: entry 100000, SL 102000 (risk 2000), TP 94000 (3R).
	r, out := ScoreR100("short", 100000000000, 102000000000, 94000000000, 94000000000)
	if r != 300 || out != "tp" {
		t.Fatalf("short tp: %d %s", r, out)
	}
	r, out = ScoreR100("short", 100000000000, 102000000000, 94000000000, 103000000000)
	if r != -100 || out != "sl" {
		t.Fatalf("short sl: %d %s", r, out)
	}
}

func TestWrongPreimagePanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Commit(cross(cur), xauHash(), 1000000)
	uassert.AbortsContains(t, cur, "preimage does not match", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(alice))
		Reveal(cross(cur), id, "XAUUSD", "long", 2650000000, 2640000000, 2675000000, "wrong")
	})
}

func TestOnlyAuthorRevealsAndResolves(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Commit(cross(cur), xauHash(), 1000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only the author can reveal", func(cur realm) {
		Reveal(cross(cur), id, "XAUUSD", "long", 2650000000, 2640000000, 2675000000, "s3cret")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, "XAUUSD", "long", 2650000000, 2640000000, 2675000000, "s3cret")
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only the author can resolve", func(cur realm) {
		Resolve(cross(cur), id, 2675000000)
	})
}

func TestDoubleResolvePanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Commit(cross(cur), xauHash(), 1000000)
	Reveal(cross(cur), id, "XAUUSD", "long", 2650000000, 2640000000, 2675000000, "s3cret")
	Resolve(cross(cur), id, 2675000000)
	uassert.AbortsContains(t, cur, "already resolved", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(alice))
		Resolve(cross(cur), id, 2675000000)
	})
}

func TestBadCommitmentPanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "64 lowercase hex", func(cur realm) {
		Commit(cross(cur), "not-a-hash", 1000000)
	})
}

func TestRenderEmptyAndSealed(cur realm, t *testing.T) {
	reset()
	if !strings.Contains(Render(""), "No resolved calls yet") {
		t.Fatalf("empty render wrong:\n%s", Render(""))
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), xauHash(), 1000000)
	if !strings.Contains(Render(""), "_sealed_") {
		t.Fatalf("sealed call must render sealed:\n%s", Render(""))
	}
	if got := GetCall(1); !strings.Contains(got, "|false|") {
		t.Fatalf("GetCall record wrong: %s", got)
	}
}
