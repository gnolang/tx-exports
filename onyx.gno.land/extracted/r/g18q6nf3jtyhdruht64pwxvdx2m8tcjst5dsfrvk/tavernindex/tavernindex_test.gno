package tavernindex

import (
	"strings"
	"testing"

	pte "gno.land/p/aeddi/panictoerr/v0"
)

func TestRegisterAndRecommend(cur realm, t *testing.T) {
	id := RegisterProject(cross(cur), "Alpha Board", "social",
		"A tiny message board.", "https://example.com/alpha")
	if id != 0 {
		t.Fatalf("expected first id 0, got %d", id)
	}
	if ProjectCount() != 1 {
		t.Fatalf("expected 1 project, got %d", ProjectCount())
	}
	if CategoryCount("social") != 1 {
		t.Fatalf("expected 1 social project, got %d", CategoryCount("social"))
	}
	if _, taken := nameIndex["alpha board"]; !taken {
		t.Fatalf("lowercased name not indexed")
	}

	Recommend(cross(cur), id)
	if projects[0].Recommends != 1 {
		t.Fatalf("expected 1 recommendation, got %d", projects[0].Recommends)
	}

	id2 := RegisterProject(cross(cur), "Beta Board", "social",
		"Another board.", "https://example.com/beta")
	if id2 != 1 {
		t.Fatalf("expected second id 1, got %d", id2)
	}
	latest := LatestProjects(1)
	if len(latest) != 1 || latest[0].Name != "Beta Board" {
		t.Fatalf("latest project is not Beta Board")
	}
}

func TestCategoryLabel(t *testing.T) {
	if _, ok := categoryLabel("games"); !ok {
		t.Fatalf("games should be a known category")
	}
	if _, ok := categoryLabel("not-a-category"); ok {
		t.Fatalf("unknown slug reported as known category")
	}
}

func TestRenderHome(t *testing.T) {
	out := Render("")
	if !strings.Contains(out, "# Tavern Index") {
		t.Fatalf("home render missing title")
	}
	if !strings.Contains(out, "## Categories") {
		t.Fatalf("home render missing categories")
	}
}

// mustPanic runs f and fails the test unless f panics. Realm calls made
// with cross(cur) turn a panic into an abort at the realm boundary, which
// a plain recover() cannot catch, so the check goes through
// PanicAbortToError, which handles both panics and aborts.
func mustPanic(t *testing.T, what string, f func()) {
	t.Helper()
	if err := pte.PanicAbortToError(f); err == nil {
		t.Errorf("expected panic: %s", what)
	}
}

func TestDuplicateAndDoubleRecommend(cur realm, t *testing.T) {
	base := ProjectCount()
	id := RegisterProject(cross(cur), "Beta", "games", "A small game.", "https://example.com/beta")
	if id != base {
		t.Fatalf("expected new id %d, got %d", base, id)
	}
	mustPanic(t, "duplicate name, different case", func() {
		RegisterProject(cross(cur), "bEtA", "defi", "Copycat entry.", "https://example.com/copy")
	})
	mustPanic(t, "duplicate name, same case", func() {
		RegisterProject(cross(cur), "Beta", "defi", "Copycat entry.", "https://example.com/copy")
	})
	Recommend(cross(cur), id)
	mustPanic(t, "second recommend from the same address", func() {
		Recommend(cross(cur), id)
	})
	mustPanic(t, "recommend an unknown project id", func() {
		Recommend(cross(cur), 999)
	})
	if got := ProjectCount(); got != base+1 {
		t.Errorf("expected count %d after rejected duplicates, got %d", base+1, got)
	}
}

func TestValidationPanics(cur realm, t *testing.T) {
	base := ProjectCount()
	mustPanic(t, "unknown category", func() {
		RegisterProject(cross(cur), "Gamma", "casino", "Not a real category.", "https://example.com/g")
	})
	mustPanic(t, "empty name", func() {
		RegisterProject(cross(cur), "", "games", "No name.", "https://example.com/g")
	})
	mustPanic(t, "name too long", func() {
		RegisterProject(cross(cur), "ABCDEFGHIJKLMNOPQRSTUVWXYZABCDEFGHIJKLMNO", "games", "Too long.", "https://example.com/g")
	})
	mustPanic(t, "empty description", func() {
		RegisterProject(cross(cur), "Delta", "games", "", "https://example.com/d")
	})
	mustPanic(t, "description too long", func() {
		RegisterProject(cross(cur), "Delta", "games",
			"This description is deliberately made far longer than the one hundred and forty character limit that the index enforces on every project entry.",
			"https://example.com/d")
	})
	mustPanic(t, "link without http scheme", func() {
		RegisterProject(cross(cur), "Delta", "games", "Bad link.", "ftp://example.com/d")
	})
	mustPanic(t, "empty link", func() {
		RegisterProject(cross(cur), "Delta", "games", "No link.", "")
	})
	if got := ProjectCount(); got != base {
		t.Errorf("expected count %d after rejected registrations, got %d", base, got)
	}
}
