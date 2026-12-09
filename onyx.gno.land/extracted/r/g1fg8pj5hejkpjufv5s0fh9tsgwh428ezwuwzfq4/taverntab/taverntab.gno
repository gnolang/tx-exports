// Package taverntab is TavernTab: a shared tab / expense ledger for a
// group of friends drinking (or eating) together.
//
// A tab groups a set of members. Any member records an expense (who paid,
// what for, how much); the realm splits it equally across the current
// members and tracks each member's net balance (paid minus share).
// Positive balance means the tab owes that member; negative means the
// member owes the tab.
//
// No coins ever move through this realm and nothing is held in escrow:
// amounts are accounting records in ugnot (1 GNOT = 1,000,000 ugnot) and
// settlement happens off-chain. That keeps the realm small, auditable,
// and free of custody risk.
//
// Built for the Gnome Tavern Hackathon (Gno.land, Nov-Dec 2026).
package taverntab

import (
	"strconv"
	"strings"
)

// MaxNameLen is the longest allowed tab name.
const MaxNameLen = 64

// MaxMemberNameLen is the longest allowed member display name.
const MaxMemberNameLen = 32

// MaxDescLen is the longest allowed expense description.
const MaxDescLen = 120

// MaxExpense is the largest single expense, in ugnot (1,000,000 GNOT).
const MaxExpense = 1000000000000

// Member is one person on a tab.
type Member struct {
	Addr  address
	Name  string
	Paid  int64 // total ugnot this member paid for the tab
	Share int64 // total ugnot this member owes as their share
}

// Expense is one recorded purchase on a tab.
type Expense struct {
	ID     int
	Desc   string
	Payer  address
	Amount int64 // ugnot
}

// Tab is a shared tab: its members and its expenses.
type Tab struct {
	ID       int
	Name     string
	Creator  address
	Open     bool
	Members  []Member
	Expenses []Expense
}

var tabs []Tab
var nextTabID int = 1
var nextExpenseID int = 1

// findTab returns the tab with the given id, or nil.
func findTab(tabID int) *Tab {
	for i := range tabs {
		if tabs[i].ID == tabID {
			return &tabs[i]
		}
	}
	return nil
}

// memberIndex returns the position of addr in t.Members, or -1.
func memberIndex(t *Tab, addr address) int {
	for i := range t.Members {
		if t.Members[i].Addr == addr {
			return i
		}
	}
	return -1
}

// CreateTab opens a new tab. The caller becomes its creator and first
// member, listed under memberName. Returns the new tab id.
func CreateTab(cur realm, name string, memberName string) int {
	name = strings.TrimSpace(name)
	if name == "" || len(name) > MaxNameLen {
		panic("tab name must be 1-64 characters")
	}
	memberName = strings.TrimSpace(memberName)
	if memberName == "" || len(memberName) > MaxMemberNameLen {
		panic("member name must be 1-32 characters")
	}
	creator := cur.Previous().Address()
	tab := Tab{
		ID:      nextTabID,
		Name:    name,
		Creator: creator,
		Open:    true,
		Members: []Member{{Addr: creator, Name: memberName, Paid: 0, Share: 0}},
	}
	nextTabID++
	tabs = append(tabs, tab)
	return tab.ID
}

// JoinTab adds the caller to an open tab under display name.
// Panics if the tab does not exist, is closed, the caller already
// joined, or the name is empty/too long.
func JoinTab(cur realm, tabID int, name string) {
	name = strings.TrimSpace(name)
	if name == "" || len(name) > MaxMemberNameLen {
		panic("member name must be 1-32 characters")
	}
	caller := cur.Previous().Address()
	t := findTab(tabID)
	if t == nil {
		panic("tab not found")
	}
	if !t.Open {
		panic("tab is closed")
	}
	if memberIndex(t, caller) >= 0 {
		panic("already a member of this tab")
	}
	t.Members = append(t.Members, Member{Addr: caller, Name: name})
}

// AddExpense records a purchase on an open tab, split equally across
// the tab's current members. The caller must be a member. Any remainder
// from the integer split is charged to the payer, so the books always
// balance exactly. Returns the expense id.
func AddExpense(cur realm, tabID int, desc string, amount int64) int {
	desc = strings.TrimSpace(desc)
	if desc == "" || len(desc) > MaxDescLen {
		panic("expense description must be 1-120 characters")
	}
	if amount <= 0 || amount > MaxExpense {
		panic("expense amount must be between 1 and 1000000000000 ugnot")
	}
	caller := cur.Previous().Address()
	t := findTab(tabID)
	if t == nil {
		panic("tab not found")
	}
	if !t.Open {
		panic("tab is closed")
	}
	payer := memberIndex(t, caller)
	if payer < 0 {
		panic("only a tab member can add an expense")
	}
	n := int64(len(t.Members))
	base := amount / n
	rest := amount % n
	for i := range t.Members {
		t.Members[i].Share += base
	}
	t.Members[payer].Share += rest
	t.Members[payer].Paid += amount
	id := nextExpenseID
	nextExpenseID++
	t.Expenses = append(t.Expenses, Expense{
		ID:     id,
		Desc:   desc,
		Payer:  caller,
		Amount: amount,
	})
	return id
}

// CloseTab closes a tab. Only its creator can close it. Closed tabs
// keep their full history but accept no new members or expenses.
func CloseTab(cur realm, tabID int) {
	caller := cur.Previous().Address()
	t := findTab(tabID)
	if t == nil {
		panic("tab not found")
	}
	if t.Creator != caller {
		panic("only the tab creator can close it")
	}
	if !t.Open {
		panic("tab is already closed")
	}
	t.Open = false
}

// NumTabs returns how many tabs exist.
func NumTabs() int {
	return len(tabs)
}

// TabInfo returns a tab's name, creator, open state, member count and
// expense count. Panics if the tab does not exist.
func TabInfo(tabID int) (name string, creator address, open bool, members int, expenses int) {
	t := findTab(tabID)
	if t == nil {
		panic("tab not found")
	}
	return t.Name, t.Creator, t.Open, len(t.Members), len(t.Expenses)
}

// Balance returns the net balance of a member of a tab, in ugnot:
// paid minus share. Positive means the tab owes the member, negative
// means the member owes the tab. The second value is false if the
// address is not a member of the tab.
func Balance(tabID int, member address) (int64, bool) {
	t := findTab(tabID)
	if t == nil {
		panic("tab not found")
	}
	i := memberIndex(t, member)
	if i < 0 {
		return 0, false
	}
	return t.Members[i].Paid - t.Members[i].Share, true
}

// MemberName returns the display name a member chose on a tab.
func MemberName(tabID int, member address) (string, bool) {
	t := findTab(tabID)
	if t == nil {
		panic("tab not found")
	}
	i := memberIndex(t, member)
	if i < 0 {
		return "", false
	}
	return t.Members[i].Name, true
}

// NumExpenses returns how many expenses a tab has.
func NumExpenses(tabID int) int {
	t := findTab(tabID)
	if t == nil {
		panic("tab not found")
	}
	return len(t.Expenses)
}

// formatAmount renders an ugnot amount as "X.XXXXXX GNOT".
func formatAmount(amount int64) string {
	neg := amount < 0
	if neg {
		amount = -amount
	}
	whole := amount / 1000000
	frac := amount % 1000000
	fracStr := strconv.Itoa(int(frac))
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	out := strconv.Itoa(int(whole)) + "." + fracStr + " GNOT"
	if neg {
		return "-" + out
	}
	return out
}
