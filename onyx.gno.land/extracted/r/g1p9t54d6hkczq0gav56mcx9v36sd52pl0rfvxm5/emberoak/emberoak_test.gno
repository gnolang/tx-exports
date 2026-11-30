package emberoak

import (
	"strings"
	"testing"
)

func TestOrderAndTab(cur realm, t *testing.T) {
	before := OrderCount()
	receipt := Order(cross(cur), 1) // Ember Ale, 12 copper
	if OrderCount() != before+1 {
		t.Fatalf("order count should grow by 1, before=%d after=%d", before, OrderCount())
	}
	if !strings.Contains(receipt, "Ember Ale") {
		t.Fatalf("receipt should name the item, got %q", receipt)
	}
}

func TestLeaveNote(cur realm, t *testing.T) {
	before := NoteCount()
	msg := LeaveNote(cross(cur), "Great ale, will return after the quest!")
	if NoteCount() != before+1 {
		t.Fatalf("note count should grow by 1, before=%d after=%d", before, NoteCount())
	}
	if msg == "" {
		t.Fatal("empty confirmation")
	}
	page := Render("guestbook")
	if !strings.Contains(page, "Great ale") {
		t.Fatalf("guestbook should show the note, got:\n%s", page)
	}
}

func TestRollDice(cur realm, t *testing.T) {
	face := RollDice(cross(cur))
	if face < 1 || face > 6 {
		t.Fatalf("dice face out of range: %d", face)
	}
	if DiceRollCount() < 1 {
		t.Fatal("dice roll counter should have moved")
	}
}

func TestRenderPages(cur realm, t *testing.T) {
	home := Render("")
	if !strings.Contains(home, "Ember & Oak Tavern") {
		t.Fatal("home page missing tavern name")
	}
	menu := Render("menu")
	if !strings.Contains(menu, "Ember Ale") || !strings.Contains(menu, "Moonberry Tart") {
		t.Fatal("menu page missing items")
	}
	orders := Render("orders")
	if !strings.Contains(orders, "Order ledger") {
		t.Fatal("orders page missing heading")
	}
}
