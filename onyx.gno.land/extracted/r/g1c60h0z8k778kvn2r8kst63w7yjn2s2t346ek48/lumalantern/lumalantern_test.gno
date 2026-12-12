package lumalantern

import (
	"crypto/bech32"
	"strings"
	"testing"
)

// testAddress builds a deterministic valid g1 address from a short name,
// same trick as gno.land/p/nt/testutils/v0, inlined so this realm has
// zero external package dependencies.
func testAddress(name string) address {
	addr := []byte("____________________")
	copy(addr[:], name)
	converted, err := bech32.ConvertBits(addr, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

// Tests call the internal logic with explicit addresses. A panic raised
// across a realm boundary cannot be recovered in Gno, so the public
// crossing wrappers stay thin (caller check, then delegate) and the
// rules themselves are tested here where recover works.
func mustPanic(t *testing.T, what string, fn func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("expected panic: %s", what)
		}
	}()
	fn()
}

func TestRegisterAndPublishStreak(t *testing.T) {
	alice := testAddress("alice-luma")
	id := registerSeries(alice, "Portal Test Tales", "fantasy shorts")
	if id <= 0 {
		t.Fatalf("bad series id %d", id)
	}
	// Day 100, 101, 102: streak grows to 3.
	ep1 := publishEpisodeAt(alice, id, "Ep one", "https://example.com/1", "hash-episode-1", 100)
	publishEpisodeAt(alice, id, "Ep two", "https://example.com/2", "hash-episode-2", 101)
	publishEpisodeAt(alice, id, "Ep three", "https://example.com/3", "hash-episode-3", 102)
	if ep1 <= 0 {
		t.Fatalf("bad episode id %d", ep1)
	}
	if stats := SeriesStats(id); !strings.Contains(stats, "|3|0|3|3|102") {
		t.Fatalf("expected 3 episodes, streak 3, best 3; got %s", stats)
	}
	mustPanic(t, "second episode same day", func() {
		publishEpisodeAt(alice, id, "Ep again", "https://example.com/x", "hash-episode-x", 102)
	})
	// Miss day 103, publish day 104: streak resets to 1, best stays 3.
	publishEpisodeAt(alice, id, "Ep four", "https://example.com/4", "hash-episode-4", 104)
	if stats := SeriesStats(id); !strings.Contains(stats, "|4|0|1|3|104") {
		t.Fatalf("expected streak reset to 1, best 3; got %s", stats)
	}
}

func TestOnlyOwnerPublishes(t *testing.T) {
	alice := testAddress("alice-owner")
	bob := testAddress("bob-owner")
	id := registerSeries(alice, "Owner Only Show", "daily quotes")
	mustPanic(t, "non-owner publish", func() {
		publishEpisodeAt(bob, id, "Hijack", "https://example.com/h", "hash-hijack-1", 200)
	})
}

func TestLanternRules(t *testing.T) {
	alice := testAddress("alice-lant")
	bob := testAddress("bob-lant")
	carol := testAddress("carol-lant")
	id := registerSeries(alice, "Lantern Show", "fantasy shorts")
	ep := publishEpisodeAt(alice, id, "First light", "https://example.com/first", "hash-first-01", 300)

	mustPanic(t, "owner self-lantern", func() {
		lightLantern(alice, ep)
	})
	if got := lightLantern(bob, ep); got != 1 {
		t.Fatalf("expected 1 lantern, got %d", got)
	}
	mustPanic(t, "double lantern", func() {
		lightLantern(bob, ep)
	})
	if got := lightLantern(carol, ep); got != 2 {
		t.Fatalf("expected 2 lanterns, got %d", got)
	}
	if stats := SeriesStats(id); !strings.Contains(stats, "|1|2|1|1|300") {
		t.Fatalf("series lantern total wrong: %s", stats)
	}
}

func TestValidation(t *testing.T) {
	alice := testAddress("alice-valid")
	id := registerSeries(alice, "Validation Show", "test")
	mustPanic(t, "duplicate series name", func() {
		registerSeries(alice, "validation show", "test")
	})
	mustPanic(t, "non-https link", func() {
		publishEpisodeAt(alice, id, "Bad link", "http://example.com/1", "hash-valid-01", 400)
	})
	mustPanic(t, "short hash", func() {
		publishEpisodeAt(alice, id, "Bad hash", "https://example.com/1", "short", 400)
	})
	mustPanic(t, "unknown series", func() {
		publishEpisodeAt(alice, 99999, "Ghost", "https://example.com/1", "hash-valid-01", 400)
	})
	mustPanic(t, "unknown episode lantern", func() {
		lightLantern(alice, 99999)
	})
	mustPanic(t, "pipe in title", func() {
		publishEpisodeAt(alice, id, "a|b", "https://example.com/1", "hash-valid-01", 400)
	})
}

func TestRenderBoardAndSeries(t *testing.T) {
	alice := testAddress("alice-rend")
	id := registerSeries(alice, "Render Show", "fantasy shorts")
	publishEpisodeAt(alice, id, "Render [episode]", "https://example.com/r", "hash-render-1", 500)

	board := Render("")
	if !strings.Contains(board, "# Luma Lantern") || !strings.Contains(board, "Render Show") {
		t.Fatalf("board render missing content:\n%s", board)
	}
	page := Render("s/" + itoa(id))
	if !strings.Contains(page, `Render \[episode\]`) || !strings.Contains(page, "hash-render-1") {
		t.Fatalf("series render missing or unescaped episode:\n%s", page)
	}
	if help := Render("help"); !strings.Contains(help, "RegisterSeries") {
		t.Fatalf("help render missing usage:\n%s", help)
	}
	if missing := Render("s/99999"); !strings.Contains(missing, "not found") {
		t.Fatalf("missing series render wrong:\n%s", missing)
	}
}

// TestPublicPath exercises the crossing wrappers the way a real
// transaction does: SetRealm makes alice the previous realm.
func TestPublicPath(cur realm, t *testing.T) {
	alice := testAddress("alice-pub")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterSeries(cross(cur), "Public Path Show", "fantasy shorts")
	ep := PublishEpisode(cross(cur), id, "Public episode", "https://example.com/p", "hash-public-1")
	if id <= 0 || ep <= 0 {
		t.Fatalf("public path ids wrong: series %d episode %d", id, ep)
	}
	if stats := SeriesStats(id); !strings.Contains(stats, "Public Path Show") {
		t.Fatalf("public path stats wrong: %s", stats)
	}
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	digits := ""
	for n > 0 {
		digits = string(rune('0'+n%10)) + digits
		n = n / 10
	}
	return digits
}
