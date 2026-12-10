package roundtab

// Read-only accessors for other realms and for indexers. They never mutate
// state, so they can be called without a realm argument.

// TabCount returns how many tabs have been opened on this realm.
func TabCount() int {
	return len(tabs)
}

// TabOpen reports whether the tab exists and is still open.
func TabOpen(tabID int) bool {
	return tabID >= 1 && tabID <= len(tabs) && !tabs[tabID-1].Closed
}

// MemberCount returns how many members a tab has, or 0 for an unknown tab.
func MemberCount(tabID int) int {
	if tabID < 1 || tabID > len(tabs) {
		return 0
	}
	return len(tabs[tabID-1].Members)
}

// ExpenseCount returns how many expenses a tab has recorded.
func ExpenseCount(tabID int) int {
	if tabID < 1 || tabID > len(tabs) {
		return 0
	}
	return len(tabs[tabID-1].Expenses)
}

// VoidCount returns how many expenses a tab has voided, or 0 for an unknown tab.
func VoidCount(tabID int) int {
	if tabID < 1 || tabID > len(tabs) {
		return 0
	}
	return len(tabs[tabID-1].Voids)
}

// ExpenseVoided reports whether one expense has been voided.
func ExpenseVoided(tabID int, expenseID int) bool {
	if tabID < 1 || tabID > len(tabs) {
		return false
	}
	t := tabs[tabID-1]
	if expenseID < 1 || expenseID > len(t.Expenses) {
		return false
	}
	return isVoided(t, expenseID)
}
