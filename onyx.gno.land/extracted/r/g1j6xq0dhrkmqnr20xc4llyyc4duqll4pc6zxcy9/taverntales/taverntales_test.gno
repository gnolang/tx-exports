package taverntales

import (
	"strings"
	"testing"
)

var (
	alice = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	bob   = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	carol = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
)

func reset() {
	tales = nil
	lineCounts = map[address]int{}
	storyteller = nil
}

// NOTE on caller simulation: testing.SetRealm must be called inline
// in the test body. It sets the realm for the *current frame only*,
// so wrapping it in a helper function silently loses the identity.
// Guard rails are exercised through the internal helpers (openTale /
// addLine) because a panic raised across a realm crossing cannot be
// recovered inside a Gno test; the exported functions panic on the
// same error strings the helpers return.

func TestOpenTale(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenTale(cross(cur), "The Bell That Never Rang", "On the last night of autumn, the tavern bell rang itself.")
	if id != 1 {
		t.Fatalf("first tale ID = %d, want 1", id)
	}
	if TaleCount() != 1 || LineCount(1) != 1 {
		t.Fatalf("counts = %d tales / %d lines, want 1/1", TaleCount(), LineCount(1))
	}
	if Status(1) != "open" {
		t.Fatalf("status = %q, want open", Status(1))
	}
	if TitleOf(1) != "The Bell That Never Rang" {
		t.Fatalf("title = %q", TitleOf(1))
	}
	if LinesBy(alice) != 1 {
		t.Fatalf("alice lines = %d, want 1", LinesBy(alice))
	}
}

func TestTurnTaking(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	OpenTale(cross(cur), "Turns", "Alice begins.")

	// The same patron may not speak twice in a row.
	if err := addLine(alice, 1, "Alice again."); err == "" {
		t.Fatalf("expected rejection when the same patron speaks twice in a row")
	}
	if LineCount(1) != 1 {
		t.Fatalf("line count after rejected line = %d, want 1", LineCount(1))
	}

	// Another patron may continue, then the opener may speak again.
	testing.SetRealm(testing.NewUserRealm(bob))
	AddLine(cross(cur), 1, "Bob answers.")
	testing.SetRealm(testing.NewUserRealm(alice))
	AddLine(cross(cur), 1, "Alice returns, mug in hand.")
	if LineCount(1) != 3 {
		t.Fatalf("line count = %d, want 3", LineCount(1))
	}
	if LinesBy(alice) != 2 || LinesBy(bob) != 1 {
		t.Fatalf("leaderboard = alice %d / bob %d, want 2/1", LinesBy(alice), LinesBy(bob))
	}
	top, n := TopStoryteller()
	if top != alice || n != 2 {
		t.Fatalf("top storyteller = %s with %d, want alice with 2", top, n)
	}
}

func TestTaleSealsWhenComplete(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	OpenTale(cross(cur), "A Short Tale", "Line one.")
	patrons := []address{bob, carol}
	for i := 2; i <= maxLinesPerTale; i++ {
		testing.SetRealm(testing.NewUserRealm(patrons[i%2]))
		AddLine(cross(cur), 1, "Another line of the tale.")
	}
	if Status(1) != "complete" {
		t.Fatalf("status = %q, want complete", Status(1))
	}
	if LineCount(1) != maxLinesPerTale {
		t.Fatalf("line count = %d, want %d", LineCount(1), maxLinesPerTale)
	}
	// A sealed tale takes no more lines.
	if err := addLine(bob, 1, "One line too many."); err == "" {
		t.Fatalf("expected rejection when adding to a sealed tale")
	}
	if LineCount(1) != maxLinesPerTale {
		t.Fatalf("line count after rejected line = %d, want %d", LineCount(1), maxLinesPerTale)
	}
}

func TestGuardRails(t *testing.T) {
	reset()
	if _, err := openTale(alice, "", "Opening."); err == "" {
		t.Fatalf("expected rejection for empty title")
	}
	if _, err := openTale(alice, "Title", "   "); err == "" {
		t.Fatalf("expected rejection for blank opening line")
	}
	if _, err := openTale(alice, "Title", strings.Repeat("x", maxLineLen+1)); err == "" {
		t.Fatalf("expected rejection for over-long line")
	}
	if _, err := openTale(alice, strings.Repeat("t", maxTitleLen+1), "Opening."); err == "" {
		t.Fatalf("expected rejection for over-long title")
	}
	if TaleCount() != 0 {
		t.Fatalf("rejected tales must not be stored; count = %d", TaleCount())
	}
	if _, err := openTale(alice, "Real Tale", "A real opening."); err != "" {
		t.Fatalf("valid tale rejected: %s", err)
	}
	if err := addLine(bob, 99, "Into the void."); err == "" {
		t.Fatalf("expected rejection for unknown tale ID")
	}
	if err := addLine(bob, 1, ""); err == "" {
		t.Fatalf("expected rejection for empty line")
	}
	if Status(99) != "unknown" || LineCount(99) != 0 || TitleOf(99) != "" {
		t.Fatalf("unknown-tale getters misbehave")
	}
}

func TestRender(t *testing.T) {
	reset()
	// Build state directly; Render is a pure read of realm state.
	tales = append(tales, &Tale{
		Title:  "The First Fire",
		Opener: alice,
		Lines: []Line{
			{Author: alice, Text: "It was a dark and stormy night."},
			{Author: bob, Text: "The gnome ordered another round."},
		},
	})
	lineCounts[alice] = 1
	lineCounts[bob] = 1
	storyteller = []address{alice, bob}

	home := Render("")
	if !strings.Contains(home, "The First Fire") || !strings.Contains(home, "being told") {
		t.Fatalf("home render missing tale:\n%s", home)
	}
	page := Render("tale/1")
	if !strings.Contains(page, "dark and stormy") || !strings.Contains(page, "another round") {
		t.Fatalf("tale render missing lines:\n%s", page)
	}
	board := Render("board")
	if !strings.Contains(board, alice.String()) || !strings.Contains(board, "1 lines") {
		t.Fatalf("board render wrong:\n%s", board)
	}
	if Render("tale/42") == "" || Render("nonsense") == "" {
		t.Fatalf("render must answer unknown paths with a page, not empty string")
	}
	// User text must not be able to forge markdown structure.
	tales[0].Title = "Evil\n# Heading [click](http://x)"
	home = Render("")
	if strings.Contains(home, "\n# Heading") || strings.Contains(home, "[click](http://x)") {
		t.Fatalf("render did not neutralize user markdown:\n%s", home)
	}
}
