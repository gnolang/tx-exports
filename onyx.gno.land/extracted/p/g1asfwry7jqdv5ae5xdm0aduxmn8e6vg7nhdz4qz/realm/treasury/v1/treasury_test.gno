package treasury

import "testing"

func TestBudgetPeriodAndIsolation(t *testing.T) {
	budget, ok := NewBudget(100, 60, 10)
	if !ok || budget.Remaining(9) != 0 {
		t.Fatal("expected a valid budget starting at 10")
	}
	next, ok := budget.Spend(10, 75)
	if !ok || next.Remaining(69) != 25 || next.Remaining(70) != 100 || budget.Remaining(10) != 100 {
		t.Fatal("budget did not reset or copy correctly")
	}
	if _, ok := next.Spend(69, 26); ok {
		t.Fatal("overspend must fail")
	}
}

func TestApprovalSetCountsDistinctWallets(t *testing.T) {
	a := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	b := address("g1ts5s8frjjfwjzg4ld3yu589rh3cgavf4ljyuma")
	if _, ok := NewApprovalSet([]address{a, a}, 2); ok {
		t.Fatal("duplicate eligible wallets are invalid")
	}
	set, ok := NewApprovalSet([]address{a, b}, 2)
	if !ok || set.Ready() {
		t.Fatal("new approval set should be empty")
	}
	set, ok = set.Approve(a)
	if !ok || set.Ready() {
		t.Fatal("one approval cannot meet a two-wallet threshold")
	}
	if _, ok := set.Approve(a); ok {
		t.Fatal("replayed approval must fail")
	}
	set, ok = set.Approve(b)
	if !ok || !set.Ready() {
		t.Fatal("expected approval to meet threshold")
	}
}
