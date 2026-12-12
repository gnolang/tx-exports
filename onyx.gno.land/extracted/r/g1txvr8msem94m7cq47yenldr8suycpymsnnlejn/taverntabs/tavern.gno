package taverntabs

// Tavern Tab: a shared tab kept on chain.
//
// Someone pays for the round, records it here with who it was for, and the
// realm answers the only question a group actually asks: who owes whom, and
// in how few transfers can it be cleared.
//
// Amounts are int64 minor units (cents). Members are bech32 addresses held as
// strings; the caller's own address comes from the realm, never from an
// argument, so nobody can record an expense in someone else's name.

import (
	"chain/runtime"
	"strconv"
	"strings"
)

type Expense struct {
	Payer  string
	Amount int64
	Memo   string
	For    []string
	At     int64
}

type Tab struct {
	ID       int
	Name     string
	Owner    string
	Members  []string
	Expenses []Expense
	Closed   bool
}

var (
	tabs   []*Tab
	nextID = 1
)

func caller(cur realm) string {
	return cur.Previous().Address().String()
}

func has(list []string, s string) bool {
	for _, v := range list {
		if v == s {
			return true
		}
	}
	return false
}

func find(tabID int) *Tab {
	for _, t := range tabs {
		if t.ID == tabID {
			return t
		}
	}
	return nil
}

// parseList splits a comma-separated list of addresses, dropping blanks
// and duplicates. A plain string keeps the call usable from gnokey, gnoweb
// and any client without typed slice arguments.
func parseList(s string) []string {
	out := []string{}
	for _, part := range strings.Split(s, ",") {
		part = strings.TrimSpace(part)
		if part == "" || has(out, part) {
			continue
		}
		out = append(out, part)
	}
	return out
}

// NewTab opens a tab. The caller is always a member; duplicates are dropped.
func NewTab(cur realm, name string, members string) int {
	who := caller(cur)
	name = strings.TrimSpace(name)
	if name == "" {
		panic("tab name is empty")
	}
	list := []string{who}
	for _, m := range parseList(members) {
		if has(list, m) {
			continue
		}
		list = append(list, m)
	}
	t := &Tab{ID: nextID, Name: name, Owner: who, Members: list}
	tabs = append(tabs, t)
	nextID++
	return t.ID
}

// AddExpense records that the caller paid amount for the given members.
// Empty forWhom means the whole tab. Only members of a tab may add to it.
func AddExpense(cur realm, tabID int, amount int64, memo string, forWhom string) int {
	who := caller(cur)
	t := find(tabID)
	if t == nil {
		panic("no such tab: " + strconv.Itoa(tabID))
	}
	if t.Closed {
		panic("tab is closed")
	}
	if !has(t.Members, who) {
		panic("not a member of this tab")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	split := []string{}
	for _, m := range parseList(forWhom) {
		if !has(t.Members, m) {
			panic("expense names someone outside the tab: " + m)
		}
		if !has(split, m) {
			split = append(split, m)
		}
	}
	if len(split) == 0 {
		split = append(split, t.Members...)
	}
	t.Expenses = append(t.Expenses, Expense{
		Payer:  who,
		Amount: amount,
		Memo:   strings.TrimSpace(memo),
		For:    split,
		At:     runtime.ChainHeight(),
	})
	return len(t.Expenses)
}

// CloseTab freezes a tab. Only its owner can close it.
func CloseTab(cur realm, tabID int) {
	who := caller(cur)
	t := find(tabID)
	if t == nil {
		panic("no such tab: " + strconv.Itoa(tabID))
	}
	if t.Owner != who {
		panic("only the owner can close a tab")
	}
	t.Closed = true
}

// Tabs returns every tab, for clients that read state without rendering.
func Tabs() []*Tab {
	out := make([]*Tab, 0, len(tabs))
	for _, t := range tabs {
		out = append(out, t)
	}
	return out
}

// TabAt returns one tab and whether it exists.
func TabAt(tabID int) (*Tab, bool) {
	t := find(tabID)
	if t == nil {
		return nil, false
	}
	return t, true
}

// Total is what the tab adds up to.
func Total(tabID int) int64 {
	t := find(tabID)
	if t == nil {
		return 0
	}
	var sum int64
	for _, e := range t.Expenses {
		sum += e.Amount
	}
	return sum
}

// Balances is who is up and who is down in a tab.
func Balances(tabID int) []Balance {
	t := find(tabID)
	if t == nil {
		return nil
	}
	return NetBalances(t.Expenses)
}

// Transfers is the short settlement list for a tab.
func Transfers(tabID int) []Transfer {
	return Settle(Balances(tabID))
}
