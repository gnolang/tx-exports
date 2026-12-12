package tabkeeper

import (
	"strings"
	"testing"
)

const (
	alice = address("g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq")
	bob   = address("g1zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz")
	carol = address("g1pppppppppppppppppppppppppppppppppppppp")
	dave  = address("g1yyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyy")
)

func mustPanic(cur realm, t *testing.T, what string, fn func(realm)) {
	t.Helper()
	func(cur realm) {
		defer func() {
			if recover() == nil {
				t.Fatalf("expected panic: %s", what)
			}
		}()
		fn(cur)
	}(cur)
}

func TestFullFlowSettlesToZero(cur realm, t *testing.T) {
	testing.SetOriginCaller(alice)
	id := CreateTab(cross(cur), "Trip to the tavern", "Alice", "USD cents")
	testing.SetOriginCaller(bob)
	JoinTab(cross(cur), id, "Bob")
	testing.SetOriginCaller(carol)
	JoinTab(cross(cur), id, "Carol")

	// Alice pays 9000 split among all three: each share 3000.
	testing.SetOriginCaller(alice)
	AddExpense(cross(cur), id, "Dinner", 9000, "")
	if got := BalanceOf(id, alice); got != 6000 {
		t.Fatalf("alice balance = %d, want 6000", got)
	}
	if got := BalanceOf(id, bob); got != -3000 {
		t.Fatalf("bob balance = %d, want -3000", got)
	}

	// Bob pays 1000 split only between Bob and Carol: 500 each.
	testing.SetOriginCaller(bob)
	AddExpense(cross(cur), id, "Taxi", 1000, string(bob)+","+string(carol))
	if got := BalanceOf(id, bob); got != -2500 {
		t.Fatalf("bob balance = %d, want -2500", got)
	}
	if got := BalanceOf(id, carol); got != -3500 {
		t.Fatalf("carol balance = %d, want -3500", got)
	}
	if IsSettled(id) {
		t.Fatal("tab should not be settled yet")
	}

	plan := SettlementPlan(id)
	if !strings.Contains(plan, "3500") || !strings.Contains(plan, "2500") {
		t.Fatalf("unexpected settlement plan: %s", plan)
	}

	// Execute the plan.
	testing.SetOriginCaller(carol)
	RecordSettlement(cross(cur), id, alice, 3500)
	testing.SetOriginCaller(bob)
	RecordSettlement(cross(cur), id, alice, 2500)
	if !IsSettled(id) {
		t.Fatal("tab should be settled after executing the plan")
	}
	if SettlementPlan(id) != "settled" {
		t.Fatalf("plan after settling = %q, want settled", SettlementPlan(id))
	}

	// Creator can now close it; further expenses are rejected.
	testing.SetOriginCaller(alice)
	CloseTab(cur, id)
	mustPanic(cur, t, "expense on closed tab", func(cur realm) {
		AddExpense(cur, id, "Late round", 100, "")
	})
}

func TestUnevenSplitRemainderIsDeterministic(cur realm, t *testing.T) {
	testing.SetOriginCaller(alice)
	id := CreateTab(cur, "Remainder", "Alice", "ugnot")
	AddMember(cur, id, bob, "Bob")
	AddMember(cur, id, carol, "Carol")
	// 100 split among 3: 34, 33, 33 in member order.
	AddExpense(cur, id, "Snacks", 100, "")
	if got := BalanceOf(id, alice); got != 66 {
		t.Fatalf("alice = %d, want 66 (100-34)", got)
	}
	if got := BalanceOf(id, bob); got != -33 {
		t.Fatalf("bob = %d, want -33", got)
	}
	if got := BalanceOf(id, carol); got != -33 {
		t.Fatalf("carol = %d, want -33", got)
	}
}

func TestGuards(cur realm, t *testing.T) {
	testing.SetOriginCaller(alice)
	id := CreateTab(cur, "Guards", "Alice", "USD cents")
	AddMember(cur, id, bob, "Bob")

	// Non-member cannot add expenses or join twice.
	testing.SetOriginCaller(dave)
	mustPanic(cur, t, "non-member expense", func(cur realm) {
		AddExpense(cur, id, "Nope", 100, "")
	})
	testing.SetOriginCaller(bob)
	mustPanic(cur, t, "double join", func(cur realm) { JoinTab(cur, id, "Bob again") })
	// Non-creator cannot add members or close.
	mustPanic(cur, t, "non-creator add member", func(cur realm) {
		AddMember(cur, id, carol, "Carol")
	})
	mustPanic(cur, t, "non-creator close", func(cur realm) { CloseTab(cur, id) })

	// Bad amounts and bad split lists.
	testing.SetOriginCaller(alice)
	mustPanic(cur, t, "zero amount", func(cur realm) { AddExpense(cur, id, "Free", 0, "") })
	mustPanic(cur, t, "split with non-member", func(cur realm) {
		AddExpense(cur, id, "X", 100, string(dave))
	})
	mustPanic(cur, t, "duplicate split", func(cur realm) {
		AddExpense(cur, id, "X", 100, string(bob)+","+string(bob))
	})

	// Overpayment and closing with outstanding balances are rejected.
	AddExpense(cur, id, "Dinner", 1000, "")
	mustPanic(cur, t, "close with balances", func(cur realm) { CloseTab(cur, id) })
	testing.SetOriginCaller(bob)
	mustPanic(cur, t, "overpay", func(cur realm) { RecordSettlement(cur, id, alice, 501) })
	mustPanic(cur, t, "settle with self", func(cur realm) { RecordSettlement(cur, id, bob, 1) })
	RecordSettlement(cur, id, alice, 500)
	if !IsSettled(id) {
		t.Fatal("expected settled")
	}
}

func TestRenderPages(cur realm, t *testing.T) {
	testing.SetOriginCaller(alice)
	id := CreateTab(cur, "Render check", "Alice", "USD cents")
	AddMember(cur, id, bob, "Bob")
	AddExpense(cur, id, "Coffee", 800, "")

	home := Render("")
	if !strings.Contains(home, "Tabkeeper") || !strings.Contains(home, "Render check") {
		t.Fatalf("home render missing tab:\n%s", home)
	}
	page := Render("tab/999999")
	if !strings.Contains(page, "No tab") {
		t.Fatalf("missing-tab render wrong:\n%s", page)
	}
	// Find our tab page by scanning ids (tests share realm state).
	found := false
	for i := 1; i <= TabCount(); i++ {
		if strings.Contains(Render("tab/"+itoa(i)), "Coffee") {
			found = true
		}
	}
	if !found {
		t.Fatal("tab page with the expense not found")
	}
	if !strings.Contains(Render("help"), "RecordSettlement") {
		t.Fatal("help page incomplete")
	}
	_ = id
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	digits := ""
	for n > 0 {
		digits = string(rune('0'+n%10)) + digits
		n /= 10
	}
	return digits
}
