// Package tabkeeper is a group expense ledger that lives entirely in one
// Gno realm.
//
// A group opens a "tab", members join it, and anyone in the group records
// expenses they paid for. The realm keeps every member's net balance and
// computes the smallest practical set of settlement payments that zeroes
// the tab out (greedy netting: biggest debtor pays biggest creditor).
//
// Tabkeeper is accounting only: it never custodies coins. A settlement is
// recorded after the two members pay each other however they like (bank
// transfer, GNOT transfer, cash), and the realm marks the debt as paid.
// That honesty is deliberate — the value is a shared, tamper-evident ledger
// nobody in the group can quietly edit, not another escrow contract.
//
// Amounts are integer minor units of whatever unit the tab declares at
// creation (for example "USD cents" or "ugnot"), so splits are exact and
// the remainder of an uneven split is distributed deterministically.
package tabkeeper

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	maxMembersPerTab  = 50
	maxExpensesPerTab = 500
	maxAmount         = 1000000000000000 // 1e15 minor units
	maxNameLen        = 64
	maxTitleLen       = 96
	maxUnitLen        = 24
)

type Member struct {
	Addr    address
	Name    string
	Balance int64 // >0: group owes them; <0: they owe the group
}

type Expense struct {
	ID        int
	Title     string
	Amount    int64
	Payer     address
	SplitWith []address
	CreatedAt int64
}

type Settlement struct {
	From      address
	To        address
	Amount    int64
	CreatedAt int64
}

type Tab struct {
	ID          int
	Name        string
	Unit        string
	Creator     address
	Members     []*Member
	Expenses    []*Expense
	Settlements []*Settlement
	Closed      bool
	CreatedAt   int64
}

var (
	tabs    []*Tab
	nextID  = 1
	version = "1.0.0"
)

// Version returns the realm version string.
func Version() string { return version }

// TabCount returns how many tabs exist.
func TabCount() int { return len(tabs) }

// CreateTab opens a new tab. The caller becomes its first member.
// unit labels the minor unit amounts are counted in, e.g. "USD cents".
func CreateTab(cur realm, name string, creatorName string, unit string) int {
	caller := unsafe.OriginCaller()
	name = clean(name, maxNameLen, "tab name")
	creatorName = clean(creatorName, maxNameLen, "creator name")
	unit = clean(unit, maxUnitLen, "unit")
	tab := &Tab{
		ID:        nextID,
		Name:      name,
		Unit:      unit,
		Creator:   caller,
		CreatedAt: time.Now().Unix(),
	}
	tab.Members = append(tab.Members, &Member{Addr: caller, Name: creatorName})
	tabs = append(tabs, tab)
	nextID++
	return tab.ID
}

// JoinTab adds the caller to an open tab under a display name.
func JoinTab(cur realm, tabID int, displayName string) {
	caller := unsafe.OriginCaller()
	tab := mustTab(tabID)
	mustOpen(tab)
	displayName = clean(displayName, maxNameLen, "display name")
	if tab.member(caller) != nil {
		panic("already a member of this tab")
	}
	if len(tab.Members) >= maxMembersPerTab {
		panic("tab is full")
	}
	tab.Members = append(tab.Members, &Member{Addr: caller, Name: displayName})
}

// AddMember lets the tab creator add another address (for members who have
// not joined themselves yet). The added member can act once they call from
// that address.
func AddMember(cur realm, tabID int, member address, displayName string) {
	caller := unsafe.OriginCaller()
	tab := mustTab(tabID)
	mustOpen(tab)
	if caller != tab.Creator {
		panic("only the tab creator can add members")
	}
	if !validAddress(member) {
		panic("invalid member address")
	}
	displayName = clean(displayName, maxNameLen, "display name")
	if tab.member(member) != nil {
		panic("already a member of this tab")
	}
	if len(tab.Members) >= maxMembersPerTab {
		panic("tab is full")
	}
	tab.Members = append(tab.Members, &Member{Addr: member, Name: displayName})
}

// AddExpense records an expense the caller paid for the group. splitWith is
// a comma-separated list of member addresses sharing the cost; pass an
// empty string to split equally among all current members. The payer's
// balance rises by amount, each share falls by its part. An uneven split
// gives the first members in the list one extra minor unit, deterministically.
func AddExpense(cur realm, tabID int, title string, amount int64, splitWith string) int {
	caller := unsafe.OriginCaller()
	tab := mustTab(tabID)
	mustOpen(tab)
	payer := tab.member(caller)
	if payer == nil {
		panic("caller is not a member of this tab")
	}
	title = clean(title, maxTitleLen, "expense title")
	if amount <= 0 || amount > maxAmount {
		panic("amount out of range")
	}
	if len(tab.Expenses) >= maxExpensesPerTab {
		panic("expense limit reached for this tab")
	}
	shares := tab.resolveSplit(splitWith)
	n := int64(len(shares))
	base := amount / n
	rem := amount % n
	for i, m := range shares {
		share := base
		if int64(i) < rem {
			share++
		}
		m.Balance -= share
	}
	payer.Balance += amount
	exp := &Expense{
		ID:        len(tab.Expenses) + 1,
		Title:     title,
		Amount:    amount,
		Payer:     caller,
		CreatedAt: time.Now().Unix(),
	}
	for _, m := range shares {
		exp.SplitWith = append(exp.SplitWith, m.Addr)
	}
	tab.Expenses = append(tab.Expenses, exp)
	return exp.ID
}

// RecordSettlement marks amount as paid by the caller to another member.
// Call it after paying outside the realm; it only updates the ledger.
// Overpaying beyond what the caller owes that member's side of the tab is
// rejected so balances can always settle to exactly zero.
func RecordSettlement(cur realm, tabID int, to address, amount int64) {
	caller := unsafe.OriginCaller()
	tab := mustTab(tabID)
	mustOpen(tab)
	from := tab.member(caller)
	creditor := tab.member(to)
	if from == nil {
		panic("caller is not a member of this tab")
	}
	if creditor == nil {
		panic("recipient is not a member of this tab")
	}
	if caller == to {
		panic("cannot settle with yourself")
	}
	if amount <= 0 || amount > maxAmount {
		panic("amount out of range")
	}
	if from.Balance >= 0 {
		panic("caller does not owe anything on this tab")
	}
	if creditor.Balance <= 0 {
		panic("recipient is not owed anything on this tab")
	}
	if amount > -from.Balance || amount > creditor.Balance {
		panic("settlement exceeds the outstanding balance")
	}
	from.Balance += amount
	creditor.Balance -= amount
	tab.Settlements = append(tab.Settlements, &Settlement{
		From: caller, To: to, Amount: amount, CreatedAt: time.Now().Unix(),
	})
}

// CloseTab closes a tab to new expenses and settlements. Creator only, and
// only once every balance is zero, so a tab can never be closed with debts
// still on it.
func CloseTab(cur realm, tabID int) {
	caller := unsafe.OriginCaller()
	tab := mustTab(tabID)
	if caller != tab.Creator {
		panic("only the tab creator can close it")
	}
	if tab.Closed {
		panic("tab is already closed")
	}
	for _, m := range tab.Members {
		if m.Balance != 0 {
			panic("tab still has outstanding balances")
		}
	}
	tab.Closed = true
}

// BalanceOf returns one member's net balance on a tab (0 for non-members).
func BalanceOf(tabID int, member address) int64 {
	tab := findTab(tabID)
	if tab == nil {
		return 0
	}
	if m := tab.member(member); m != nil {
		return m.Balance
	}
	return 0
}

// IsSettled reports whether every balance on the tab is zero.
func IsSettled(tabID int) bool {
	tab := findTab(tabID)
	if tab == nil {
		return false
	}
	for _, m := range tab.Members {
		if m.Balance != 0 {
			return false
		}
	}
	return true
}

// SettlementPlan returns the greedy netting plan as lines of
// "from -> to : amount", or "settled" when nothing is owed. Executing the
// plan through RecordSettlement always zeroes the tab.
func SettlementPlan(tabID int) string {
	tab := findTab(tabID)
	if tab == nil {
		return "no such tab"
	}
	plan := tab.plan()
	if len(plan) == 0 {
		return "settled"
	}
	var b strings.Builder
	for i, p := range plan {
		if i > 0 {
			b.WriteString("\n")
		}
		b.WriteString(string(p.From))
		b.WriteString(" -> ")
		b.WriteString(string(p.To))
		b.WriteString(" : ")
		b.WriteString(strconv.FormatInt(p.Amount, 10))
	}
	return b.String()
}

type payment struct {
	From   address
	To     address
	Amount int64
}

// plan computes greedy netting on a copy of the balances.
func (tab *Tab) plan() []payment {
	type side struct {
		addr address
		amt  int64 // positive magnitude
	}
	var debtors, creditors []side
	for _, m := range tab.Members {
		if m.Balance < 0 {
			debtors = append(debtors, side{m.Addr, -m.Balance})
		} else if m.Balance > 0 {
			creditors = append(creditors, side{m.Addr, m.Balance})
		}
	}
	sortSides := func(s []side) {
		for i := 0; i < len(s); i++ {
			for j := i + 1; j < len(s); j++ {
				if s[j].amt > s[i].amt ||
					(s[j].amt == s[i].amt && string(s[j].addr) < string(s[i].addr)) {
					s[i], s[j] = s[j], s[i]
				}
			}
		}
	}
	sortSides(debtors)
	sortSides(creditors)
	var out []payment
	i, j := 0, 0
	for i < len(debtors) && j < len(creditors) {
		amt := debtors[i].amt
		if creditors[j].amt < amt {
			amt = creditors[j].amt
		}
		out = append(out, payment{debtors[i].addr, creditors[j].addr, amt})
		debtors[i].amt -= amt
		creditors[j].amt -= amt
		if debtors[i].amt == 0 {
			i++
		}
		if creditors[j].amt == 0 {
			j++
		}
	}
	return out
}

func (tab *Tab) member(addr address) *Member {
	for _, m := range tab.Members {
		if m.Addr == addr {
			return m
		}
	}
	return nil
}

func (tab *Tab) resolveSplit(splitWith string) []*Member {
	splitWith = strings.TrimSpace(splitWith)
	if splitWith == "" {
		out := make([]*Member, len(tab.Members))
		copy(out, tab.Members)
		return out
	}
	var out []*Member
	for _, part := range strings.Split(splitWith, ",") {
		addr := address(strings.TrimSpace(part))
		m := tab.member(addr)
		if m == nil {
			panic("split address is not a member of this tab: " + string(addr))
		}
		for _, seen := range out {
			if seen.Addr == addr {
				panic("duplicate address in split list")
			}
		}
		out = append(out, m)
	}
	if len(out) == 0 {
		panic("split list is empty")
	}
	return out
}

func findTab(tabID int) *Tab {
	for _, t := range tabs {
		if t.ID == tabID {
			return t
		}
	}
	return nil
}

func mustTab(tabID int) *Tab {
	tab := findTab(tabID)
	if tab == nil {
		panic("no such tab")
	}
	return tab
}

func mustOpen(tab *Tab) {
	if tab.Closed {
		panic("tab is closed")
	}
}

func clean(s string, maxLen int, what string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		panic(what + " must not be empty")
	}
	if len(s) > maxLen {
		panic(what + " is too long")
	}
	if strings.ContainsAny(s, "\n\r|") {
		panic(what + " contains forbidden characters")
	}
	return s
}

func validAddress(addr address) bool {
	s := string(addr)
	if len(s) != 40 || !strings.HasPrefix(s, "g1") {
		return false
	}
	for _, c := range s[2:] {
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z')
		if !ok {
			return false
		}
	}
	return true
}
