package taverntab

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// Alice opens a tab, Bob and Carol join. Alice pays 90 for dinner
// (30 each), Bob pays 30 for drinks (10 each).
// Balances: Alice +60-10=+50, Bob -30+20=-10, Carol -30-10=-40.
// Settlement: Bob pays Alice 10, Carol pays Alice 40.
func TestSplitAndSettle(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	tabID, err := CreateTab(cross(cur), "Tavern night", "Alice")
	if err != nil {
		t.Fatalf("CreateTab: %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	if err := JoinTab(cross(cur), tabID, "Bob"); err != nil {
		t.Fatalf("JoinTab bob: %v", err)
	}
	carol := testutils.TestAddress("carol")
	testing.SetRealm(testing.NewUserRealm(carol))
	if err := JoinTab(cross(cur), tabID, "Carol"); err != nil {
		t.Fatalf("JoinTab carol: %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	if err := AddExpense(cross(cur), tabID, 90, "dinner"); err != nil {
		t.Fatalf("AddExpense dinner: %v", err)
	}
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := AddExpense(cross(cur), tabID, 30, "drinks"); err != nil {
		t.Fatalf("AddExpense drinks: %v", err)
	}

	if got := BalanceOf(tabID, alice); got != 50 {
		t.Fatalf("alice balance = %d, want 50", got)
	}
	if got := BalanceOf(tabID, bob); got != -10 {
		t.Fatalf("bob balance = %d, want -10", got)
	}
	if got := BalanceOf(tabID, carol); got != -40 {
		t.Fatalf("carol balance = %d, want -40", got)
	}

	page := Render("")
	for _, want := range []string{"Tavern night", "Bob pays Alice **10**", "Carol pays Alice **40**"} {
		if !strings.Contains(page, want) {
			t.Fatalf("render missing %q", want)
		}
	}
}

// Remainder units go to the earliest members and shares sum exactly:
// 100 split 3 ways is 34/33/33.
func TestRemainderIsExact(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice2")
	testing.SetRealm(testing.NewUserRealm(alice))
	tabID, err := CreateTab(cross(cur), "Remainder", "Alice")
	if err != nil {
		t.Fatalf("CreateTab: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob2")))
	if err := JoinTab(cross(cur), tabID, "Bob"); err != nil {
		t.Fatalf("JoinTab bob: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("carol2")))
	if err := JoinTab(cross(cur), tabID, "Carol"); err != nil {
		t.Fatalf("JoinTab carol: %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice2")))
	if err := AddExpense(cross(cur), tabID, 100, "feast"); err != nil {
		t.Fatalf("AddExpense: %v", err)
	}
	// Alice paid 100 and owes 34, so her balance is +66.
	if got := BalanceOf(tabID, alice); got != 66 {
		t.Fatalf("alice balance = %d, want 66", got)
	}
}

// Non-members cannot add expenses, and a closed tab is frozen.
func TestGuards(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("owner3")))
	tabID, err := CreateTab(cross(cur), "Guards", "Owner")
	if err != nil {
		t.Fatalf("CreateTab: %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("stranger3")))
	if err := AddExpense(cross(cur), tabID, 10, "sneaky"); err == nil {
		t.Fatal("non-member expense should fail")
	}
	if err := CloseTab(cross(cur), tabID); err == nil {
		t.Fatal("non-owner close should fail")
	}

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("owner3")))
	if err := CloseTab(cross(cur), tabID); err != nil {
		t.Fatalf("CloseTab: %v", err)
	}
	if err := AddExpense(cross(cur), tabID, 10, "late"); err == nil {
		t.Fatal("expense on closed tab should fail")
	}
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("latecomer3")))
	if err := JoinTab(cross(cur), tabID, "Late"); err == nil {
		t.Fatal("joining closed tab should fail")
	}
}
