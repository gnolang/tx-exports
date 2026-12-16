package prooftrail

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

func reset() {
	builders = map[address]*Builder{}
	names = map[string]address{}
	order = nil
}

func mustPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: expected panic", label)
		}
	}()
	fn()
}

func TestRegisterUnique(t *testing.T) {
	reset()
	register(alice, "alice")
	mustPanic(t, "duplicate name", func() { register(bob, "alice") })
	mustPanic(t, "duplicate address", func() { register(alice, "alice2") })
	mustPanic(t, "empty name", func() { register(bob, "  ") })
}

func TestCommitRevealRoundtrip(t *testing.T) {
	reset()
	register(alice, "alice")
	commitOn(alice, 100, hashNote("shipped v1", "s3cret!!"), 1)
	// Wrong salt cannot open the commitment.
	mustPanic(t, "wrong salt", func() { revealOn(alice, 100, 100, "shipped v1", "wrong123") })
	// Note is hidden before reveal.
	_, revealed, note, _, _ := GetEntry(alice, 100)
	if revealed || note != "" {
		t.Fatalf("entry leaked before reveal: %v %q", revealed, note)
	}
	revealOn(alice, 100, 101, "shipped v1", "s3cret!!")
	_, revealed, note, _, _ = GetEntry(alice, 100)
	if !revealed || note != "shipped v1" {
		t.Fatalf("reveal failed: %v %q", revealed, note)
	}
	mustPanic(t, "double reveal", func() { revealOn(alice, 100, 101, "shipped v1", "s3cret!!") })
}

func TestCommitRules(t *testing.T) {
	reset()
	mustPanic(t, "unregistered commit", func() {
		commitOn(alice, 100, hashNote("x", "salt1234"), 1)
	})
	register(alice, "alice")
	mustPanic(t, "bad hash", func() { commitOn(alice, 100, "not-a-hash", 1) })
	commitOn(alice, 100, hashNote("x", "salt1234"), 1)
	mustPanic(t, "second commit same day", func() {
		commitOn(alice, 100, hashNote("x2", "salt1234"), 2)
	})
}

func TestRevealWindowExpires(t *testing.T) {
	reset()
	register(alice, "alice")
	commitOn(alice, 100, hashNote("late", "salt1234"), 1)
	mustPanic(t, "reveal after window", func() { revealOn(alice, 100, 108, "late", "salt1234") })
	// Day 107 is the last valid reveal day.
	revealOn(alice, 100, 107, "late", "salt1234")
}

func TestStreaks(t *testing.T) {
	reset()
	register(alice, "alice")
	for _, d := range []int64{10, 11, 12, 14, 15} {
		commitOn(alice, d, hashNote("n", "salt1234"), d)
		revealOn(alice, d, d, "n", "salt1234")
	}
	b := builders[alice]
	if got := bestStreak(b); got != 3 {
		t.Fatalf("bestStreak = %d, want 3", got)
	}
	if got := streakEndingAt(b, 15); got != 2 {
		t.Fatalf("streak at 15 = %d, want 2", got)
	}
	// Yesterday grace: streak still alive on day 16 before revealing.
	if got := streakEndingAt(b, 16); got != 2 {
		t.Fatalf("streak at 16 = %d, want 2", got)
	}
	if got := streakEndingAt(b, 17); got != 0 {
		t.Fatalf("streak at 17 = %d, want 0", got)
	}
	// An unrevealed commit never extends a streak.
	commitOn(alice, 16, hashNote("hidden", "salt1234"), 16)
	if got := streakEndingAt(b, 16); got != 2 {
		t.Fatalf("unrevealed commit changed streak: %d", got)
	}
}

func TestEndorse(t *testing.T) {
	reset()
	register(alice, "alice")
	register(bob, "bob")
	commitOn(alice, 100, hashNote("work", "salt1234"), 1)
	mustPanic(t, "endorse unrevealed", func() { endorse(bob, alice, 100) })
	revealOn(alice, 100, 100, "work", "salt1234")
	mustPanic(t, "self endorse", func() { endorse(alice, alice, 100) })
	endorse(bob, alice, 100)
	mustPanic(t, "double endorse", func() { endorse(bob, alice, 100) })
	_, _, _, n, _ := GetEntry(alice, 100)
	if n != 1 {
		t.Fatalf("endorsements = %d, want 1", n)
	}
}

func TestRenderEscapesAndRanks(t *testing.T) {
	reset()
	register(alice, "alice|evil")
	register(bob, "bob")
	commitOn(bob, today(), hashNote("hi [x](y)", "salt1234"), 1)
	revealOn(bob, today(), today(), "hi [x](y)", "salt1234")
	out := Render("")
	if strings.Contains(out, "alice|evil") || strings.Contains(out, "[x](y)") {
		t.Fatalf("render did not escape user text:\n%s", out)
	}
	if !strings.Contains(out, "bob") {
		t.Fatalf("render missing builder:\n%s", out)
	}
}

// The commitment encoding must be unambiguous: shifting text across the
// note/salt boundary must not open the same commitment.
func TestHashNoteUnambiguousAndValidated(t *testing.T) {
	if hashNote("x:y", "salt1234") == hashNote("x", "y:salt1234") {
		t.Fatalf("note/salt boundary shift produced identical hash")
	}
	mustPanic(t, "short salt", func() { hashNote("note", "short") })
	mustPanic(t, "empty salt", func() { hashNote("note", "") })
	mustPanic(t, "blank note", func() { hashNote("   ", "salt1234") })
	mustPanic(t, "oversize note", func() {
		hashNote(strings.Repeat("a", 281), "salt1234")
	})
	// Boundary values are accepted.
	hashNote(strings.Repeat("a", 280), "12345678")
}

func TestRegisterNameEdges(t *testing.T) {
	reset()
	register(alice, "Alice")
	// Case-insensitive uniqueness blocks leaderboard impersonation.
	mustPanic(t, "case variant name", func() { register(bob, "alice") })
	mustPanic(t, "padded case variant", func() { register(bob, "  ALICE ") })
	mustPanic(t, "control char name", func() { register(bob, "bo\nb") })
	mustPanic(t, "33-char name", func() {
		register(bob, strings.Repeat("b", 33))
	})
	register(bob, strings.Repeat("b", 32)) // boundary accepted
}

func TestCommitHashFormatEdges(t *testing.T) {
	reset()
	register(alice, "alice")
	good := hashNote("x", "salt1234")
	mustPanic(t, "uppercase hash", func() {
		commitOn(alice, 100, strings.ToUpper(good), 1)
	})
	mustPanic(t, "63-char hash", func() { commitOn(alice, 100, good[:63], 1) })
	mustPanic(t, "65-char hash", func() { commitOn(alice, 100, good+"0", 1) })
	mustPanic(t, "non-hex hash", func() {
		commitOn(alice, 100, strings.Repeat("g", 64), 1)
	})
	commitOn(alice, 100, good, 1)
}

func TestRevealEdges(t *testing.T) {
	reset()
	mustPanic(t, "unregistered reveal", func() {
		revealOn(alice, 100, 100, "x", "salt1234")
	})
	register(alice, "alice")
	commitOn(alice, 100, hashNote("x", "salt1234"), 1)
	mustPanic(t, "reveal before commit day", func() {
		revealOn(alice, 100, 99, "x", "salt1234")
	})
	mustPanic(t, "reveal unknown day", func() {
		revealOn(alice, 101, 101, "x", "salt1234")
	})
	mustPanic(t, "reveal short salt", func() {
		revealOn(alice, 100, 100, "x", "short")
	})
	// Same-day reveal is valid.
	revealOn(alice, 100, 100, "x", "salt1234")
}

func TestEndorseEdges(t *testing.T) {
	reset()
	register(alice, "alice")
	commitOn(alice, 100, hashNote("work", "salt1234"), 1)
	revealOn(alice, 100, 100, "work", "salt1234")
	mustPanic(t, "unregistered endorser", func() { endorse(bob, alice, 100) })
	register(bob, "bob")
	mustPanic(t, "unknown builder", func() { endorse(bob, carol, 100) })
	mustPanic(t, "unknown day", func() { endorse(bob, alice, 999) })
	// Two distinct endorsers both count.
	register(carol, "carol")
	endorse(bob, alice, 100)
	endorse(carol, alice, 100)
	_, _, _, _, _, end, found := GetBuilder(alice)
	if !found || end != 2 {
		t.Fatalf("GetBuilder endorsements = %d found=%v, want 2/true", end, found)
	}
}

func TestUnknownBuilderViews(t *testing.T) {
	reset()
	if _, _, _, _, _, _, found := GetBuilder(alice); found {
		t.Fatalf("unknown builder reported found")
	}
	if _, _, _, _, found := GetEntry(alice, 100); found {
		t.Fatalf("unknown entry reported found")
	}
	register(alice, "alice")
	if _, _, _, _, found := GetEntry(alice, 100); found {
		t.Fatalf("missing day reported found")
	}
}

func TestStreakEdges(t *testing.T) {
	reset()
	register(alice, "alice")
	b := builders[alice]
	if bestStreak(b) != 0 || streakEndingAt(b, 100) != 0 {
		t.Fatalf("empty builder must have zero streaks")
	}
	commitOn(alice, 50, hashNote("one", "salt1234"), 1)
	revealOn(alice, 50, 57, "one", "salt1234") // revealed late, counts for day 50
	if got := bestStreak(b); got != 1 {
		t.Fatalf("bestStreak = %d, want 1", got)
	}
	if got := streakEndingAt(b, 51); got != 1 {
		t.Fatalf("streak at 51 (yesterday grace) = %d, want 1", got)
	}
	if got := streakEndingAt(b, 52); got != 0 {
		t.Fatalf("streak at 52 = %d, want 0", got)
	}
}

func TestRenderRankingAndEmpty(t *testing.T) {
	reset()
	if out := Render(""); !strings.Contains(out, "No builders yet") {
		t.Fatalf("empty render missing placeholder:\n%s", out)
	}
	register(alice, "alice")
	register(bob, "bob")
	// bob reveals today; alice only commits (never counts).
	commitOn(alice, today(), hashNote("hidden", "salt1234"), 1)
	commitOn(bob, today(), hashNote("shown", "salt1234"), 1)
	revealOn(bob, today(), today(), "shown", "salt1234")
	out := Render("")
	bobAt := strings.Index(out, "| bob |")
	aliceAt := strings.Index(out, "| alice |")
	if bobAt < 0 || aliceAt < 0 || bobAt > aliceAt {
		t.Fatalf("ranking wrong (revealed streak must rank first):\n%s", out)
	}
	if strings.Contains(out, "hidden") {
		t.Fatalf("unrevealed note leaked into render:\n%s", out)
	}
	// Markdown/HTML payloads in notes are neutralised.
	register(carol, "carol")
	commitOn(carol, today(), hashNote("![x](y) <b>&amp;</b> `code`", "salt1234"), 1)
	revealOn(carol, today(), today(), "![x](y) <b>&amp;</b> `code`", "salt1234")
	out = Render("")
	for _, bad := range []string{"![", "<b>", "&amp;", "`code`"} {
		if strings.Contains(out, bad) {
			t.Fatalf("render leaked %q:\n%s", bad, out)
		}
	}
}
