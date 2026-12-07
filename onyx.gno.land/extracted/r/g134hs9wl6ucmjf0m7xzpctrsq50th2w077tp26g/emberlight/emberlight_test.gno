package emberlight

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// NOTE on test style: testing.SetRealm must be called in the test
// function's own frame, immediately before the calls it should identify
// (it sets the realm for the current frame). Wrapping it in a helper that
// returns before the calls silently loses the identity switch.

func TestCheckIn(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	if err := CheckIn(cross(cur), "AliceTheFox"); err != nil {
		t.Fatalf("check-in failed: %v", err)
	}
	if _, ok := guests[alice]; !ok {
		t.Fatal("alice not in guest ledger after check-in")
	}

	// Empty and over-long names are refused.
	if err := CheckIn(cross(cur), "   "); err == nil {
		t.Fatal("expected error for empty name")
	}
	if err := CheckIn(cross(cur), "ThisNameIsFarTooLongForTheTavern"); err == nil {
		t.Fatal("expected error for over-long name")
	}

	// A second guest cannot steal the name.
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := CheckIn(cross(cur), "AliceTheFox"); err == nil {
		t.Fatal("expected error for duplicate trail name")
	}
	if err := CheckIn(cross(cur), "BobTheBear"); err != nil {
		t.Fatalf("bob check-in failed: %v", err)
	}

	// Renaming frees the old name.
	testing.SetRealm(testing.NewUserRealm(alice))
	if err := CheckIn(cross(cur), "AliceTheRed"); err != nil {
		t.Fatalf("rename failed: %v", err)
	}
	carol := testutils.TestAddress("carol")
	testing.SetRealm(testing.NewUserRealm(carol))
	if err := CheckIn(cross(cur), "AliceTheFox"); err != nil {
		t.Fatalf("freed name should be claimable, got: %v", err)
	}
	if GuestCount() != 3 {
		t.Fatalf("expected 3 guests, got %d", GuestCount())
	}
}

func TestOrder(cur realm, t *testing.T) {
	dave := testutils.TestAddress("dave")
	testing.SetRealm(testing.NewUserRealm(dave))

	// Ordering before check-in is refused.
	if err := Order(cross(cur), "Honey Mead"); err == nil {
		t.Fatal("expected error ordering before check-in")
	}
	if err := CheckIn(cross(cur), "DaveTheOwl"); err != nil {
		t.Fatalf("check-in failed: %v", err)
	}
	// Off-menu items are refused.
	if err := Order(cross(cur), "Dragon Steak"); err == nil {
		t.Fatal("expected error for off-menu item")
	}
	if err := Order(cross(cur), "Honey Mead"); err != nil {
		t.Fatalf("order failed: %v", err)
	}
	if err := Order(cross(cur), "Ember Ale"); err != nil {
		t.Fatalf("order failed: %v", err)
	}
	if got := TabOf(dave.String()); got != 20 { // 12 + 8 coppers
		t.Fatalf("expected tab of 20 coppers, got %d", got)
	}
	if orderCount["Honey Mead"] != 1 {
		t.Fatal("menu order count not tracked")
	}
}

func TestNotesAndToasts(cur realm, t *testing.T) {
	erin := testutils.TestAddress("erin")
	testing.SetRealm(testing.NewUserRealm(erin))
	if err := CheckIn(cross(cur), "ErinTheLark"); err != nil {
		t.Fatalf("check-in failed: %v", err)
	}
	frank := testutils.TestAddress("frank")
	testing.SetRealm(testing.NewUserRealm(frank))
	if err := CheckIn(cross(cur), "FrankTheBoar"); err != nil {
		t.Fatalf("check-in failed: %v", err)
	}

	before := NoteCount()
	if err := LeaveNote(cross(cur), ""); err == nil {
		t.Fatal("expected error for empty note")
	}
	if err := LeaveNote(cross(cur), "The pass over the ridge is snowed in until thaw."); err != nil {
		t.Fatalf("leave note failed: %v", err)
	}
	if NoteCount() != before+1 {
		t.Fatal("note was not pinned to the board")
	}
	if notes[NoteCount()-1].AuthorName != "FrankTheBoar" {
		t.Fatal("note not signed with the author's trail name")
	}

	// Self-toasts are refused; toasting another guest lands.
	if err := RaiseToast(cross(cur), "FrankTheBoar"); err == nil {
		t.Fatal("expected error for self-toast")
	}
	testing.SetRealm(testing.NewUserRealm(erin))
	if err := RaiseToast(cross(cur), "FrankTheBoar"); err != nil {
		t.Fatalf("toast failed: %v", err)
	}
	if guests[frank].Toasts != 1 {
		t.Fatal("toast not recorded on the guest")
	}

	page := Render("")
	for _, want := range []string{
		"The Emberlight Tavern",
		"Honey Mead",
		"ErinTheLark",
		"snowed in until thaw",
	} {
		if !strings.Contains(page, want) {
			t.Fatalf("render is missing %q", want)
		}
	}
	if !strings.Contains(Render("menu"), "Mushroom Stew") {
		t.Fatal("menu subpath does not render the menu")
	}
	if !strings.Contains(Render("board"), "Hearth Board") {
		t.Fatal("board subpath does not render the board")
	}
}
