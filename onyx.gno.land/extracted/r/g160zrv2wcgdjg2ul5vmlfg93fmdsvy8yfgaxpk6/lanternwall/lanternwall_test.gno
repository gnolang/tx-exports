package lanternwall

import (
	"strings"
	"testing"
)

var (
	alice = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	bob   = address("g1m7z09peykm6tlj8y6947ehzdyjsxf92gjan93m")
)

func reset() {
	notes = nil
	nextID = 0
}

func asUser(cur realm, who address) {
	testing.SetRealm(testing.NewUserRealm(who))
}

// expectPanic asserts that fn aborts. Realm functions are entered via
// cross(cur), so their panics cross a realm boundary and surface as
// aborts, which only revive() can catch — recover() cannot.
func expectPanic(t *testing.T, what string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("expected panic: %s", what)
	}
}

func TestPinAndRender(cur realm, t *testing.T) {
	reset()
	asUser(cur, alice)
	id := PinNote(cross(cur), "First lantern on the wall!")
	if id != 1 {
		t.Fatalf("first note id = %d, want 1", id)
	}
	if got := NoteCount(); got != 1 {
		t.Fatalf("NoteCount = %d, want 1", got)
	}
	summary := GetNote(id)
	if !strings.Contains(summary, "First lantern") {
		t.Fatalf("GetNote missing text: %q", summary)
	}
	wall := Render("")
	if !strings.Contains(wall, "First lantern on the wall!") {
		t.Fatalf("wall render missing note:\n%s", wall)
	}
	page := Render("note/1")
	if !strings.Contains(page, "cheers: 0") {
		t.Fatalf("note page wrong:\n%s", page)
	}
}

func TestPinValidation(cur realm, t *testing.T) {
	reset()
	asUser(cur, alice)
	expectPanic(t, "empty text", func() {
		PinNote(cross(cur), "   ")
	})
	expectPanic(t, "text too long", func() {
		PinNote(cross(cur), strings.Repeat("x", 281))
	})
	if got := NoteCount(); got != 0 {
		t.Fatalf("NoteCount = %d, want 0 after rejected pins", got)
	}
}

func TestCheerRules(cur realm, t *testing.T) {
	reset()
	asUser(cur, alice)
	id := PinNote(cross(cur), "Cheer me")

	// The author cannot cheer their own note.
	expectPanic(t, "self cheer", func() {
		Cheer(cross(cur), id)
	})

	// Another visitor can cheer, exactly once.
	asUser(cur, bob)
	if got := Cheer(cross(cur), id); got != 1 {
		t.Fatalf("cheers after first cheer = %d, want 1", got)
	}
	expectPanic(t, "double cheer", func() {
		Cheer(cross(cur), id)
	})
	if got := TotalCheers(); got != 1 {
		t.Fatalf("TotalCheers = %d, want 1", got)
	}
	expectPanic(t, "cheer unknown note", func() {
		Cheer(cross(cur), 999)
	})
}

func TestTakeDownRules(cur realm, t *testing.T) {
	reset()
	asUser(cur, alice)
	id := PinNote(cross(cur), "Here today")

	// A stranger cannot take it down.
	asUser(cur, bob)
	expectPanic(t, "takedown by non-author", func() {
		TakeDown(cross(cur), id)
	})
	if got := NoteCount(); got != 1 {
		t.Fatalf("NoteCount = %d, want 1", got)
	}

	// The author can.
	asUser(cur, alice)
	TakeDown(cross(cur), id)
	if got := NoteCount(); got != 0 {
		t.Fatalf("NoteCount = %d, want 0 after takedown", got)
	}
	if got := GetNote(id); got != "" {
		t.Fatalf("GetNote after takedown = %q, want empty", got)
	}
	if wall := Render(""); strings.Contains(wall, "Here today") {
		t.Fatalf("removed note still on wall:\n%s", wall)
	}
}

func TestRenderSanitizesText(cur realm, t *testing.T) {
	reset()
	asUser(cur, alice)
	PinNote(cross(cur), "# not a heading\nsecond line")
	page := Render("note/1")
	if strings.Contains(page, "# not a heading") {
		t.Fatalf("user text leaked as markdown heading:\n%s", page)
	}
	if !strings.Contains(page, "not a heading second line") {
		t.Fatalf("sanitized text missing:\n%s", page)
	}
}
