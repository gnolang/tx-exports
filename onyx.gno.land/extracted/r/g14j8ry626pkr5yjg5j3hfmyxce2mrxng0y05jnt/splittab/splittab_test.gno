package splittab

import (
	"strings"
	"testing"
)

var (
	ownerAddr = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	amyAddr   = address("g1mtmrdmqfu0aryqfl4aw65n35haw2wdjkh5p4cp")
	benAddr   = address("g1w4ek2u33ta047h6lta047h6lta047h6ldvdwpn")
)

func as(cur realm, addr address) {
	testing.SetRealm(testing.NewUserRealm(addr))
	_ = cur
}

func mustPanic(t *testing.T, label string, fn func()) {
	if r := revive(fn); r == nil {
		t.Fatalf("%s: expected panic, got none", label)
	}
}

func checkBalances(t *testing.T, tabID, owner, amy, ben int) {
	if got := BalanceOf(tabID, ownerAddr); got != owner {
		t.Fatalf("owner balance = %d, want %d", got, owner)
	}
	if got := BalanceOf(tabID, amyAddr); got != amy {
		t.Fatalf("amy balance = %d, want %d", got, amy)
	}
	if got := BalanceOf(tabID, benAddr); got != ben {
		t.Fatalf("ben balance = %d, want %d", got, ben)
	}
	if owner+amy+ben != 0 {
		t.Fatalf("test expectation does not sum to zero: %d %d %d", owner, amy, ben)
	}
}

// Full flow: create, join, two expenses (one with a remainder cent), the
// greedy settlement plan, closing, and confirming receipts (one partial)
// until everyone is at zero.
//
// Math: Fang pays 9000 split 3 ways = 3000 each.
// Amy pays 1000 split 3 ways = 334 / 333 / 333 (extra cent to Fang, first
// in join order). Paid: Fang 9000, Amy 1000, Ben 0.
// Shares: Fang 3334, Amy 3333, Ben 3333.
// Nets: Fang +5666, Amy -2333, Ben -3333.
func TestSplitFlow(cur realm, t *testing.T) {
	tabs = nil

	as(cur, ownerAddr)
	tabID := CreateTab(cross(cur), "Team Dinner", "USD", "Fang", 3)
	if tabID != 1 || TabCount() != 1 {
		t.Fatalf("tabID/count = %d/%d, want 1/1", tabID, TabCount())
	}
	if MemberCount(tabID) != 1 || IsClosed(tabID) {
		t.Fatalf("creator should be the only member of an open tab")
	}
	if !IsMember(tabID, ownerAddr) || IsMember(tabID, amyAddr) {
		t.Fatalf("membership wrong after create")
	}

	as(cur, amyAddr)
	if n := JoinTab(cross(cur), tabID, "Amy"); n != 2 {
		t.Fatalf("Amy join order = %d, want 2", n)
	}
	as(cur, benAddr)
	if n := JoinTab(cross(cur), tabID, "Ben"); n != 3 {
		t.Fatalf("Ben join order = %d, want 3", n)
	}
	if MemberCount(tabID) != 3 {
		t.Fatalf("member count = %d, want 3", MemberCount(tabID))
	}

	as(cur, ownerAddr)
	if n := AddExpense(cross(cur), tabID, "Hotpot", 9000); n != 1 {
		t.Fatalf("expense ID = %d, want 1", n)
	}
	checkBalances(t, tabID, 6000, -3000, -3000)

	as(cur, amyAddr)
	if n := AddExpense(cross(cur), tabID, "Taxi", 1000); n != 2 {
		t.Fatalf("expense ID = %d, want 2", n)
	}
	checkBalances(t, tabID, 5666, -2333, -3333)
	if ExpenseCount(tabID) != 2 || TotalSpent(tabID) != 10000 {
		t.Fatalf("expenses/total = %d/%d, want 2/10000", ExpenseCount(tabID), TotalSpent(tabID))
	}
	if IsSettled(tabID) {
		t.Fatalf("tab should not be settled yet")
	}

	// Greedy plan: largest debtor (Ben, 3333) pays the creditor first,
	// then Amy (2333). Two lines for three nonzero balances.
	if n := SettlementCount(tabID); n != 2 {
		t.Fatalf("settlement count = %d, want 2", n)
	}
	board := Render("")
	for _, want := range []string{
		"never holds",
		"Team Dinner",
		"Ben pays Fang USD 33.33",
		"Amy pays Fang USD 23.33",
		"net +USD 56.66 (is owed)",
	} {
		if !strings.Contains(board, want) {
			t.Fatalf("board missing %q:\n%s", want, board)
		}
	}
	if one := Render("1"); !strings.Contains(one, "Team Dinner") {
		t.Fatalf("Render(1) missing tab:\n%s", one)
	}
	if missing := Render("99"); !strings.Contains(missing, "Tab not found") {
		t.Fatalf("Render(99) should report not found:\n%s", missing)
	}

	// Closing freezes the bill but settlements can still be confirmed.
	as(cur, ownerAddr)
	CloseTab(cross(cur), tabID)
	if !IsClosed(tabID) {
		t.Fatalf("tab should be closed")
	}

	// Ben settles in full off-chain; Fang (creditor) confirms receipt.
	ConfirmReceipt(cross(cur), tabID, benAddr, 3333)
	checkBalances(t, tabID, 2333, -2333, 0)
	if n := SettlementCount(tabID); n != 1 {
		t.Fatalf("settlement count after Ben paid = %d, want 1", n)
	}

	// Amy settles in two partial confirmations.
	ConfirmReceipt(cross(cur), tabID, amyAddr, 1000)
	checkBalances(t, tabID, 1333, -1333, 0)
	ConfirmReceipt(cross(cur), tabID, amyAddr, 1333)
	checkBalances(t, tabID, 0, 0, 0)
	if !IsSettled(tabID) || SettlementCount(tabID) != 0 {
		t.Fatalf("tab should be fully settled")
	}
	board = Render("")
	if !strings.Contains(board, "No settlement needed right now") {
		t.Fatalf("settled board missing message:\n%s", board)
	}
	if !strings.Contains(board, "Ben -> Fang USD 33.33") {
		t.Fatalf("board missing confirmed settlement:\n%s", board)
	}
}

// Expenses split among the members present at the time. Joining later is
// not retroactive, and remainder cents go to the first members in join
// order.
//
// Math: Fang pays 1001 split 2 ways = 501 / 500 (extra cent to Fang).
// Ben joins afterwards and owes nothing for that expense.
// Amy pays 100 split 3 ways = 34 / 33 / 33.
// Paid: Fang 1001, Amy 100, Ben 0. Shares: Fang 535, Amy 533, Ben 33.
// Nets: Fang +466, Amy -433, Ben -33.
func TestSnapshotAndRemainder(cur realm, t *testing.T) {
	tabs = nil

	as(cur, ownerAddr)
	tabID := CreateTab(cross(cur), "Weekend Trip", "CNY", "Fang", 3)
	as(cur, amyAddr)
	JoinTab(cross(cur), tabID, "Amy")

	as(cur, ownerAddr)
	AddExpense(cross(cur), tabID, "Tickets", 1001)
	if got := BalanceOf(tabID, ownerAddr); got != 500 {
		t.Fatalf("owner balance = %d, want 500", got)
	}
	if got := BalanceOf(tabID, amyAddr); got != -500 {
		t.Fatalf("amy balance = %d, want -500", got)
	}
	// Ben is not a member yet: balance reads 0, IsMember says false.
	if BalanceOf(tabID, benAddr) != 0 || IsMember(tabID, benAddr) {
		t.Fatalf("non-member should read balance 0 and IsMember false")
	}

	as(cur, benAddr)
	JoinTab(cross(cur), tabID, "Ben")
	if got := BalanceOf(tabID, benAddr); got != 0 {
		t.Fatalf("late joiner balance = %d, want 0 (no retroactive split)", got)
	}

	as(cur, amyAddr)
	AddExpense(cross(cur), tabID, "Snacks", 100)
	checkBalances(t, tabID, 466, -433, -33)

	board := Render("")
	if !strings.Contains(board, "(split 2 ways)") || !strings.Contains(board, "(split 3 ways)") {
		t.Fatalf("board should show both snapshot sizes:\n%s", board)
	}
}

// Validation and permission rules. Every rejected call must leave state
// untouched, so the balances below stay exact after each panic.
func TestValidation(cur realm, t *testing.T) {
	tabs = nil

	as(cur, ownerAddr)
	mustPanic(t, "bad currency", func() {
		CreateTab(cross(cur), "Lunch", "US D", "Fang", 3)
	})
	mustPanic(t, "too few members", func() {
		CreateTab(cross(cur), "Lunch", "USD", "Fang", 1)
	})
	tabID := CreateTab(cross(cur), "Lunch", "USD", "Fang", 2)
	as(cur, amyAddr)
	JoinTab(cross(cur), tabID, "Amy")

	// Full tab, duplicate join, non-member expense, non-creator close.
	as(cur, benAddr)
	mustPanic(t, "join full tab", func() { JoinTab(cross(cur), tabID, "Ben") })
	mustPanic(t, "non-member expense", func() {
		AddExpense(cross(cur), tabID, "Sneaky", 100)
	})
	as(cur, amyAddr)
	mustPanic(t, "duplicate join", func() { JoinTab(cross(cur), tabID, "Amy2") })
	mustPanic(t, "non-creator close", func() { CloseTab(cross(cur), tabID) })

	// Bad amounts and empty description.
	as(cur, ownerAddr)
	mustPanic(t, "zero amount", func() { AddExpense(cross(cur), tabID, "Free", 0) })
	mustPanic(t, "negative amount", func() { AddExpense(cross(cur), tabID, "Free", -5) })
	mustPanic(t, "amount too large", func() {
		AddExpense(cross(cur), tabID, "Yacht", 100000001)
	})
	mustPanic(t, "empty description", func() { AddExpense(cross(cur), tabID, "  ", 100) })
	if ExpenseCount(tabID) != 0 {
		t.Fatalf("rejected expenses must not be recorded")
	}

	// Closed tab: no expenses, no joins, no second close.
	CloseTab(cross(cur), tabID)
	as(cur, amyAddr)
	mustPanic(t, "expense on closed tab", func() {
		AddExpense(cross(cur), tabID, "Late", 100)
	})
	as(cur, benAddr)
	mustPanic(t, "join closed tab", func() { JoinTab(cross(cur), tabID, "Ben") })
	as(cur, ownerAddr)
	mustPanic(t, "second close", func() { CloseTab(cross(cur), tabID) })

	// Settlement confirmation rules on a fresh tab.
	// Fang pays 3000 split 2 ways: Fang +1500, Amy -1500.
	tab2 := CreateTab(cross(cur), "Dinner", "USD", "Fang", 3)
	as(cur, benAddr)
	mustPanic(t, "duplicate nickname", func() { JoinTab(cross(cur), tab2, "FANG") })
	as(cur, amyAddr)
	JoinTab(cross(cur), tab2, "Amy")
	as(cur, ownerAddr)
	AddExpense(cross(cur), tab2, "Noodles", 3000)
	if BalanceOf(tab2, ownerAddr) != 1500 || BalanceOf(tab2, amyAddr) != -1500 {
		t.Fatalf("balances = %d/%d, want 1500/-1500",
			BalanceOf(tab2, ownerAddr), BalanceOf(tab2, amyAddr))
	}

	mustPanic(t, "overpay confirmation", func() {
		ConfirmReceipt(cross(cur), tab2, amyAddr, 1501)
	})
	mustPanic(t, "self confirmation", func() {
		ConfirmReceipt(cross(cur), tab2, ownerAddr, 1)
	})
	mustPanic(t, "non-member sender", func() {
		ConfirmReceipt(cross(cur), tab2, benAddr, 1)
	})
	// The debtor cannot mark themselves paid: Amy is owed nothing.
	as(cur, amyAddr)
	mustPanic(t, "debtor confirms own payment", func() {
		ConfirmReceipt(cross(cur), tab2, ownerAddr, 100)
	})
	if BalanceOf(tab2, ownerAddr) != 1500 || BalanceOf(tab2, amyAddr) != -1500 {
		t.Fatalf("rejected confirmations must not move balances")
	}

	as(cur, ownerAddr)
	ConfirmReceipt(cross(cur), tab2, amyAddr, 1500)
	if !IsSettled(tab2) {
		t.Fatalf("tab2 should be settled after exact confirmation")
	}
	if TabCount() != 2 {
		t.Fatalf("tab count = %d, want 2", TabCount())
	}
}
