package taverntabs

import "testing"

func TestNewTabAndExpense(cur realm, t *testing.T) {
	id := NewTab(cross(cur), "Friday round", "g1y3aydkkszm2a7y02tvv675ueaerc2txmau4gtp")
	if id != 1 {
		t.Fatalf("want tab 1, got %d", id)
	}
	n := AddExpense(cross(cur), 1, 4800, "round of drinks", "")
	if n != 1 {
		t.Fatalf("want 1 expense, got %d", n)
	}
	out := Render("/tab/1")
	if len(out) == 0 {
		t.Fatal("empty render")
	}
	t.Log(out)
}
