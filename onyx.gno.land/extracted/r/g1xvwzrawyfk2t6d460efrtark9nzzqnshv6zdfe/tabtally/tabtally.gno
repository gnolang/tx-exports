// Package tabtally is a shared-tab realm: friends open a tab, log who paid for
// what, and settle up in GNOT straight through the contract.
//
// The books are kept by the pure package gno.land/p/g1xvwzrawyfk2t6d460efrtark9nzzqnshv6zdfe/tabtally: exact
// integer splits, balances that always sum to zero, and a settlement plan that
// needs at most n-1 payments for n people. Settling is a payable call: the coins
// you send are forwarded to the person you owe in the same transaction, and
// the ledger only accepts payments that move balances towards zero, so nobody
// can overpay or pay someone who is not owed.
package tabtally

import (
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"

	tt "gno.land/p/g1xvwzrawyfk2t6d460efrtark9nzzqnshv6zdfe/tabtally"
)

const (
	maxNameLen     = 60
	maxDescLen     = 120
	maxExpenses    = 200
	maxPayments    = 400
	maxTabsPerUser = 50
)

// Expense is one logged purchase.
type Expense struct {
	ID     int
	Payer  address
	Desc   string
	Amount int64
	Shares []tt.Share
	At     time.Time
	Voided bool
}

// Payment is one settlement made through the realm.
type Payment struct {
	From   address
	To     address
	Amount int64
	At     time.Time
}

// Tab is one group's shared ledger.
type Tab struct {
	ID       int
	Name     string
	Owner    address
	Ledger   *tt.Ledger
	Expenses []*Expense
	Payments []*Payment
	Created  time.Time
}

var (
	tabs     avl.Tree // padded id -> *Tab
	byMember avl.Tree // address -> []int (tab ids)
	lastID   int

	totalSettled int64 // lifetime ugnot settled through the realm
)

// CreateTab opens a new tab. members is a comma-separated list of g1... addresses;
// the caller is added automatically. Returns the new tab's id.
func CreateTab(cur realm, name string, members string) int {
	caller := cur.Previous().Address()
	name = clean(name, maxNameLen)
	if name == "" {
		panic("tab needs a name")
	}
	list := []address{caller}
	for _, m := range splitCSV(members) {
		a := address(m)
		if !a.IsValid() {
			panic("invalid address: " + clean(m, 64))
		}
		if a != caller {
			list = append(list, a)
		}
	}
	ledger, err := tt.New(list)
	if err != nil {
		panic(err)
	}
	for _, m := range list {
		if len(memberTabs(m)) >= maxTabsPerUser {
			panic("a member is already in the maximum number of tabs")
		}
	}

	lastID++
	tab := &Tab{ID: lastID, Name: name, Owner: caller, Ledger: ledger, Created: time.Now()}
	tabs.Set(key(tab.ID), tab)
	for _, m := range list {
		byMember.Set(string(m), append(memberTabs(m), tab.ID))
	}
	return tab.ID
}

// AddExpense logs that the caller paid amount (in ugnot) for the given
// participants (comma-separated addresses; empty means everyone). weights is an
// optional comma-separated list of positive integers, one per participant, for
// unequal splits; empty means equal. Returns the expense id.
func AddExpense(cur realm, tabID int, desc string, amount int64, participants string, weights string) int {
	caller := cur.Previous().Address()
	tab := mustTab(tabID)
	if !tab.Ledger.IsMember(caller) {
		panic("only members can add expenses")
	}
	if len(tab.Expenses) >= maxExpenses {
		panic("this tab is full")
	}
	desc = clean(desc, maxDescLen)
	if desc == "" {
		panic("expense needs a description")
	}

	var parts []address
	if strings.TrimSpace(participants) == "" {
		parts = tab.Ledger.Members()
	} else {
		for _, p := range splitCSV(participants) {
			parts = append(parts, address(p))
		}
	}
	var w []int64
	if strings.TrimSpace(weights) != "" {
		for _, s := range splitCSV(weights) {
			n, err := strconv.ParseInt(s, 10, 64)
			if err != nil {
				panic("invalid weight: " + clean(s, 20))
			}
			w = append(w, n)
		}
	}

	shares, err := tab.Ledger.AddExpense(caller, amount, parts, w)
	if err != nil {
		panic(err)
	}
	e := &Expense{
		ID:     len(tab.Expenses) + 1,
		Payer:  caller,
		Desc:   desc,
		Amount: amount,
		Shares: shares,
		At:     time.Now(),
	}
	tab.Expenses = append(tab.Expenses, e)
	return e.ID
}

// VoidExpense cancels an expense. Only the person who logged it can do that,
// and only while nobody has settled anything yet on that tab.
func VoidExpense(cur realm, tabID int, expenseID int) {
	caller := cur.Previous().Address()
	tab := mustTab(tabID)
	if len(tab.Payments) > 0 {
		panic("cannot void expenses after settlement has started")
	}
	if expenseID < 1 || expenseID > len(tab.Expenses) {
		panic("no such expense")
	}
	e := tab.Expenses[expenseID-1]
	if e.Voided {
		panic("already voided")
	}
	if e.Payer != caller {
		panic("only the payer can void an expense")
	}
	tab.Ledger.Revert(e.Payer, e.Amount, e.Shares)
	e.Voided = true
}

// Settle pays what you owe. Send ugnot with the call (-send): the coins are
// forwarded to "to" immediately and the ledger is updated. You can pay at most
// what you owe, and "to" must be owed at least that much, otherwise the whole
// transaction is rejected and your coins come back.
func Settle(cur realm, tabID int, to address) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		// OriginSend only describes a real payment to this realm for direct user calls.
		panic("settle must be called directly by a user")
	}
	from := prev.Address()
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("send exactly one ugnot amount with this call")
	}
	amount := sent[0].Amount

	tab := mustTab(tabID)
	if len(tab.Payments) >= maxPayments {
		panic("this tab has reached its payment limit")
	}
	// Effects first, then the transfer.
	if err := tab.Ledger.AddPayment(from, to, amount); err != nil {
		panic(err)
	}
	tab.Payments = append(tab.Payments, &Payment{From: from, To: to, Amount: amount, At: time.Now()})
	totalSettled += amount

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, sent)
}

// ---- helpers ----

func mustTab(id int) *Tab {
	v := tabs.Get(key(id))
	if v == nil {
		panic("no such tab")
	}
	return v.(*Tab)
}

func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func memberTabs(a address) []int {
	v := byMember.Get(string(a))
	if v == nil {
		return nil
	}
	return v.([]int)
}

func splitCSV(s string) []string {
	var out []string
	for _, p := range strings.Split(s, ",") {
		p = strings.TrimSpace(p)
		if p != "" {
			out = append(out, p)
		}
	}
	return out
}

// clean makes user text safe to drop into markdown: one line, no markup
// characters that could build links, tables, html or headings.
func clean(s string, max int) string {
	s = strings.TrimSpace(strings.ReplaceAll(s, "://", " ")) // no auto-linkable URLs
	var b strings.Builder
	n := 0
	for _, r := range s {
		if n >= max {
			break
		}
		switch r {
		case '\n', '\r', '\t':
			r = ' '
		case '|', '[', ']', '<', '>', '`', '*', '_', '#', '(', ')', '!', '\\':
			r = ' '
		}
		if r < 32 {
			continue
		}
		b.WriteRune(r)
		n++
	}
	return strings.TrimSpace(b.String())
}
