package tavernwall

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

var (
	alice = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	bob   = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
)

func resetState() {
	notes = nil
	noteIndex = map[address]*Note{}
	lastPost = map[address]int64{}
	tipperTotals = map[address]int64{}
	tipperOrder = nil
	totalTips = 0
	totalTipped = 0
}

func TestPostNoteAntiSpamSetup(cur realm, t *testing.T) {
	// NOTE: cross-realm panics are aborts and cannot be recovered in a
	// unit test; the anti-spam/invalid-input aborts are asserted in the
	// z_*_filetest.gno golden tests instead. Here we only verify that
	// different patrons can post in the same block.
	resetState()
	testing.SetHeight(200)
	testing.SetRealm(testing.NewUserRealm(alice))
	PostNote(cross(cur), "first")

	testing.SetRealm(testing.NewUserRealm(bob))
	PostNote(cross(cur), "bob was here")
	if NoteCount() != 2 {
		t.Fatalf("NoteCount = %d, want 2", NoteCount())
	}
}

func TestPostNote(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(alice))

	PostNote(cross(cur), "  gm tavern, first round is on me  ")
	if NoteCount() != 1 {
		t.Fatalf("NoteCount = %d, want 1", NoteCount())
	}
	n, ok := GetNote(alice)
	if !ok {
		t.Fatalf("alice has no note")
	}
	if n.Text != "gm tavern, first round is on me" {
		t.Fatalf("note text = %q (should be trimmed)", n.Text)
	}
	if n.Height != 100 {
		t.Fatalf("note height = %d, want 100", n.Height)
	}

	// Repost in a later block replaces the text, keeps one note.
	testing.SetHeight(101)
	PostNote(cross(cur), "updated note")
	if NoteCount() != 1 {
		t.Fatalf("after repost NoteCount = %d, want 1", NoteCount())
	}
	n, _ = GetNote(alice)
	if n.Text != "updated note" {
		t.Fatalf("reposted text = %q", n.Text)
	}
}

func TestTip(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(400)
	realmAddr := chain.PackageAddress("gno.land/r/nym-tavernwall001/tavernwall")

	testing.SetRealm(testing.NewUserRealm(alice))
	PostNote(cross(cur), "tip me")

	// Bob tips alice 1.5 GNOT: envelope carries the coins and the
	// realm is credited (simulated here with IssueCoins).
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1500000}})
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 1500000}})

	amt := Tip(cross(cur), alice)
	if amt != 1500000 {
		t.Fatalf("Tip returned %d, want 1500000", amt)
	}

	ro := banker.NewReadonlyBanker()
	if got := ro.GetCoin(alice, "ugnot"); got != 1500000 {
		t.Fatalf("alice balance = %d, want 1500000", got)
	}
	if got := ro.GetCoin(realmAddr, "ugnot"); got != 0 {
		t.Fatalf("realm balance = %d, want 0 (tips are forwarded in full)", got)
	}

	n, _ := GetNote(alice)
	if n.TipsReceived != 1500000 || n.TipCount != 1 {
		t.Fatalf("note tips = %d ugnot / %d tips", n.TipsReceived, n.TipCount)
	}
	tips, tipped := Totals()
	if tips != 1 || tipped != 1500000 {
		t.Fatalf("Totals = %d tips / %d ugnot", tips, tipped)
	}
	if got := TipperTotal(bob); got != 1500000 {
		t.Fatalf("TipperTotal(bob) = %d", got)
	}
	if tops := TopTippers(10); len(tops) != 1 || tops[0] != bob {
		t.Fatalf("TopTippers = %v", tops)
	}
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(600)
	testing.SetRealm(testing.NewUserRealm(alice))
	PostNote(cross(cur), "render me")

	out := Render("")
	if !strings.Contains(out, "render me") {
		t.Fatalf("wall render missing note:\n%s", out)
	}
	if !strings.Contains(out, "1 notes") {
		t.Fatalf("wall render missing stats:\n%s", out)
	}
	user := Render("u/" + alice.String())
	if !strings.Contains(user, "render me") {
		t.Fatalf("user render missing note:\n%s", user)
	}
	top := Render("top")
	if !strings.Contains(top, "No tips yet") {
		t.Fatalf("top render unexpected:\n%s", top)
	}
}
