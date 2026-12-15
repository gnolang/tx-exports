package waxseal

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

// NOTE on helpers: testing.SetRealm/SetOriginCaller override the
// calling frame's realm context, so every helper takes `cur realm`,
// sets the caller directly, and makes its cross(cur) call inside
// itself. Never switch caller in one helper and call in another.

// sealAs/revealAs call the internal implementations directly: panics
// crossing a realm boundary abort the transaction and cannot be
// recovered in tests. TestCrossCall exercises the exported wrappers.
func sealAs(cur realm, who address, title, category, commitment string, unlock int64) int {
	return seal(who, title, category, commitment, unlock)
}

func revealAs(cur realm, who address, id int, message, salt string) {
	reveal(who, id, message, salt)
}

// TestCrossCall exercises the exported Seal/Reveal wrappers through a
// real cross-realm call, the way gnoweb Actions invoke them.
func TestCrossCall(cur realm, t *testing.T) {
	testing.SetHeight(500)
	msg := "Cross-call smoke test."
	salt := "cross-call-salt-1234"
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Seal(cross(cur), "Smoke", "meta", CommitmentFor(msg, salt), 500)
	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, msg, salt)
	if got := LetterSummary(id); !strings.Contains(got, "|open|500|500|") {
		t.Fatalf("unexpected summary after cross-call reveal: %s", got)
	}
}

func assertPanics(t *testing.T, label string, fn func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: expected panic, got none", label)
		}
	}()
	fn()
}

func TestSealAndReveal(cur realm, t *testing.T) {
	testing.SetHeight(100)
	msg := "The tavern cat will knock over exactly one mug tonight."
	salt := "correct-horse-battery-staple-42"
	id := sealAs(cur, alice, "Tonight's prediction", "prediction",
		CommitmentFor(msg, salt), 110)
	if id <= 0 {
		t.Fatalf("expected positive id, got %d", id)
	}
	if got := LetterSummary(id); !strings.Contains(got, "|sealed|100|110|") {
		t.Fatalf("unexpected summary before reveal: %s", got)
	}

	// Too early: still sealed.
	testing.SetHeight(109)
	assertPanics(t, "early reveal", func() {
		revealAs(cur, alice, id, msg, salt)
	})

	// Wrong preimage at/after unlock: rejected, letter stays sealed.
	testing.SetHeight(110)
	assertPanics(t, "wrong message", func() {
		revealAs(cur, alice, id, msg+" (edited)", salt)
	})
	assertPanics(t, "wrong salt", func() {
		revealAs(cur, alice, id, msg, "wrong-salt-value")
	})
	if got := LetterSummary(id); !strings.Contains(got, "|sealed|") {
		t.Fatalf("letter must stay sealed after bad reveals: %s", got)
	}

	// Anyone holding the preimage may reveal; authorship is unchanged.
	revealAs(cur, bob, id, msg, salt)
	if got := LetterSummary(id); !strings.Contains(got, "|open|100|110|") {
		t.Fatalf("unexpected summary after reveal: %s", got)
	}
	letterPage := renderLetter(id)
	if !strings.Contains(letterPage, "knock over exactly one mug") {
		t.Fatalf("letter page missing revealed message:\n%s", letterPage)
	}
	if !strings.Contains(letterPage, alice.String()) {
		t.Fatalf("letter page missing author:\n%s", letterPage)
	}

	// Double reveal is rejected.
	assertPanics(t, "double reveal", func() {
		revealAs(cur, alice, id, msg, salt)
	})
}

func TestSealValidation(cur realm, t *testing.T) {
	testing.SetHeight(200)
	good := CommitmentFor("hello future", "a-long-enough-salt")

	assertPanics(t, "empty title", func() {
		sealAs(cur, alice, "  ", "", good, 210)
	})
	assertPanics(t, "title too long", func() {
		sealAs(cur, alice, strings.Repeat("x", maxTitleLen+1), "", good, 210)
	})
	assertPanics(t, "category too long", func() {
		sealAs(cur, alice, "t", strings.Repeat("x", maxCategoryLen+1), good, 210)
	})
	assertPanics(t, "commitment not hex", func() {
		sealAs(cur, alice, "t", "", strings.Repeat("z", 64), 210)
	})
	assertPanics(t, "commitment wrong length", func() {
		sealAs(cur, alice, "t", "", "abcd", 210)
	})
	assertPanics(t, "unlock in the past", func() {
		sealAs(cur, alice, "t", "", good, 199)
	})

	// Uppercase hex is normalized, not rejected.
	id := sealAs(cur, alice, "Case test", "", strings.ToUpper(good), 200)
	revealAs(cur, alice, id, "hello future", "a-long-enough-salt")
}

func TestRevealValidation(cur realm, t *testing.T) {
	testing.SetHeight(300)
	assertPanics(t, "unknown id", func() {
		revealAs(cur, alice, 999999, "m", "a-long-enough-salt")
	})
	id := sealAs(cur, alice, "Salt rules", "",
		CommitmentFor("m", "short"), 300)
	// Salt below minimum length is rejected even if it would match:
	// weak salts make commitments brute-forceable.
	assertPanics(t, "salt too short", func() {
		revealAs(cur, alice, id, "m", "short")
	})
}

func TestRenderPages(cur realm, t *testing.T) {
	testing.SetHeight(400)
	msg := "Sealed <script>alert(1)</script> | not a table"
	salt := "render-test-salt-1234"
	id := sealAs(cur, alice, "Render | test <b>", "meta",
		CommitmentFor(msg, salt), 400)
	revealAs(cur, alice, id, msg, salt)

	home := Render("")
	if !strings.Contains(home, "WaxSeal") || !strings.Contains(home, "Render") {
		t.Fatalf("home page incomplete:\n%s", home)
	}
	if strings.Contains(home, "<b>") {
		t.Fatalf("home page leaked raw HTML from title:\n%s", home)
	}
	opened := Render("opened")
	if !strings.Contains(opened, "Opened letters") {
		t.Fatalf("opened page incomplete:\n%s", opened)
	}
	author := Render("author/" + alice.String())
	if !strings.Contains(author, "Render") {
		t.Fatalf("author page missing letter:\n%s", author)
	}
	letter := renderLetter(id)
	if strings.Contains(letter, "<script>") {
		t.Fatalf("letter page leaked raw HTML from message:\n%s", letter)
	}
	if !strings.Contains(Render("about"), "Honest caveats") {
		t.Fatal("about page incomplete")
	}
	if !strings.Contains(Render("letter/999999"), "No letter") {
		t.Fatal("missing-letter page wrong")
	}
	if !strings.Contains(Render("author/not-an-address"), "not a valid") {
		t.Fatal("bad-author page wrong")
	}
	sealed, openedCount, height := Stats()
	if sealed < 1 || openedCount < 1 || height != 400 {
		t.Fatalf("bad stats: %d %d %d", sealed, openedCount, height)
	}
}

func TestCommitmentScheme(t *testing.T) {
	// Length prefix prevents boundary ambiguity: ("ab","c...") and
	// ("a","bc...") must not collide.
	a := CommitmentFor("ab", "cdefghij")
	b := CommitmentFor("a", "bcdefghij")
	if a == b {
		t.Fatal("commitment boundary ambiguity")
	}
	if len(a) != 64 || !isCommitment(a) {
		t.Fatalf("commitment not canonical hex: %s", a)
	}
}
