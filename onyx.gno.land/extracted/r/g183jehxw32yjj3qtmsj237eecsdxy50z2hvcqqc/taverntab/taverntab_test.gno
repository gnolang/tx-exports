package taverntab

import (
	"strings"
	"testing"
)

// Valid bech32 test addresses (generated for tests only; no keys exist).
var (
	alice = address("g1hpvrwhulue8yzkcm96w2pfuz52y25rdus9e6e2")
	bob   = address("g147dhwvmm4ukt57katc2fvwqakyhgtqrl8qcfv6")
	carol = address("g1qwu5amxq8235e2m02agw6sdzu5tuz8n9cyldqm")
)

func threeMemberTable(t *testing.T) int {
	t.Helper()
	id := createTable(alice, "Guild Night")
	addMember(alice, id, bob)
	addMember(alice, id, carol)
	return id
}

func expectBalance(t *testing.T, tableID int, who address, want int64) {
	t.Helper()
	if got := balanceOf(tableID, who); got != want {
		t.Fatalf("balance(%s) = %d, want %d", string(who), got, want)
	}
}

func TestEqualSplitAndSettle(t *testing.T) {
	id := threeMemberTable(t)
	eid := addExpense(alice, id, "Pizza", 90, mustTable(id).Members, nil)
	expectBalance(t, id, alice, 60)
	expectBalance(t, id, bob, -30)
	expectBalance(t, id, carol, -30)

	settle(bob, eid)
	expectBalance(t, id, alice, 30)
	expectBalance(t, id, bob, 0)
	expectBalance(t, id, carol, -30)

	settle(carol, eid)
	expectBalance(t, id, alice, 0)
	expectBalance(t, id, bob, 0)
	expectBalance(t, id, carol, 0)

	closeTable(alice, id)
	if !mustTable(id).Closed {
		t.Fatal("table should be closed")
	}
}

func TestRemainderGoesToFirstMembers(t *testing.T) {
	id := threeMemberTable(t)
	addExpense(alice, id, "Ale", 100, mustTable(id).Members, nil)
	// Shares: alice 34, bob 33, carol 33. Alice fronted 100.
	expectBalance(t, id, alice, 66)
	expectBalance(t, id, bob, -33)
	expectBalance(t, id, carol, -33)
}

func TestWeightedSplit(t *testing.T) {
	id := threeMemberTable(t)
	addExpense(alice, id, "Feast", 100, mustTable(id).Members, []int64{2, 1, 1})
	// Shares: alice 50, bob 25, carol 25.
	expectBalance(t, id, alice, 50)
	expectBalance(t, id, bob, -25)
	expectBalance(t, id, carol, -25)
}

func TestParticipantSubset(t *testing.T) {
	id := threeMemberTable(t)
	// Bob fronts 40 for bob+carol only; alice is not a participant.
	eid := addExpense(bob, id, "Dessert", 40, []address{bob, carol}, nil)
	expectBalance(t, id, alice, 0)
	expectBalance(t, id, bob, 20)
	expectBalance(t, id, carol, -20)
	settle(carol, eid)
	expectBalance(t, id, bob, 0)
	expectBalance(t, id, carol, 0)
}

func TestBalanceConservation(t *testing.T) {
	id := threeMemberTable(t)
	e1 := addExpense(alice, id, "Pizza", 91, mustTable(id).Members, nil)
	addExpense(bob, id, "Ale", 37, mustTable(id).Members, []int64{1, 2, 3})
	settle(carol, e1)
	sum := balanceOf(id, alice) + balanceOf(id, bob) + balanceOf(id, carol)
	if sum != 0 {
		t.Fatalf("balances must sum to zero, got %d", sum)
	}
}

func TestCrossingCreateTable(cur realm, t *testing.T) {
	id := CreateTable(cross(cur), "Smoke Table")
	if id < 1 {
		t.Fatalf("expected table id >= 1, got %d", id)
	}
	if !strings.Contains(TableInfo(id), "Smoke Table") {
		t.Fatalf("TableInfo missing name: %s", TableInfo(id))
	}
}

func TestRenderShowsTable(t *testing.T) {
	id := createTable(alice, "Render Tavern")
	if !strings.Contains(Render(""), "Render Tavern") {
		t.Fatal("index render missing table name")
	}
	detail := Render("table/" + itoa(id))
	if !strings.Contains(detail, "Balances") {
		t.Fatal("detail render missing balances section")
	}
}

func TestSanitizeStripsMarkdown(t *testing.T) {
	if got := sanitize("a[b](c)<d>#e*f`g|h\\i", 64); got != "abcdefghi" {
		t.Fatalf("sanitize = %q, want %q", got, "abcdefghi")
	}
}

func itoa(i int) string {
	if i == 0 {
		return "0"
	}
	neg := i < 0
	if neg {
		i = -i
	}
	s := ""
	for i > 0 {
		s = string(rune('0'+i%10)) + s
		i /= 10
	}
	if neg {
		s = "-" + s
	}
	return s
}
