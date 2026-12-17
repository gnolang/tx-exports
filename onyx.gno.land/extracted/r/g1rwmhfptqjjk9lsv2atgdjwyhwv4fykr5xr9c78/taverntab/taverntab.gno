package taverntab

import "errors"

// Tavern Tab — split a shared bill on-chain, in the open.
//
// A group opens a tab, members join with their own addresses, and
// anyone who pays for the group records the expense. The realm splits
// every expense equally among the members present at that moment,
// tracks each member's net balance (paid minus owed), and computes
// the smallest set of "who pays whom" transfers that settles the tab.
//
// No coins move through this realm: it is a transparent ledger, not a
// custodian. Settlement happens between members, and the realm's job
// is to make the numbers impossible to argue with.
//
// Note on errors: in Gno, returning an error does not revert state
// changes, so every function validates everything before mutating.

const (
	maxTitleLen = 80
	maxNameLen  = 32
	maxNoteLen  = 120
	maxMembers  = 50
	maxExpenses = 500
	maxTabs     = 1000
	maxAmount   = 1000000000000 // 1e12 minor units per expense
)

var (
	tabs      []*Tab
	nextTabID int
)

// CreateTab opens a new tab. The caller becomes the owner and the
// first member. Returns the new tab's id.
func CreateTab(cur realm, title string, ownerName string) (int, error) {
	if title == "" || len(title) > maxTitleLen {
		return 0, errors.New("title must be 1-80 characters")
	}
	if ownerName == "" || len(ownerName) > maxNameLen {
		return 0, errors.New("name must be 1-32 characters")
	}
	if len(tabs) >= maxTabs {
		return 0, errors.New("tab limit reached")
	}

	caller := cur.Previous().Address()
	nextTabID++
	tab := &Tab{
		id:    nextTabID,
		title: title,
		owner: caller,
		members: []Member{
			{addr: caller, name: ownerName},
		},
	}
	tabs = append(tabs, tab)
	return tab.id, nil
}

// JoinTab adds the caller to an open tab under a display name.
func JoinTab(cur realm, tabID int, name string) error {
	if name == "" || len(name) > maxNameLen {
		return errors.New("name must be 1-32 characters")
	}
	tab := findTab(tabID)
	if tab == nil {
		return errors.New("tab not found")
	}
	if tab.closed {
		return errors.New("tab is closed")
	}
	if len(tab.members) >= maxMembers {
		return errors.New("tab is full")
	}
	caller := cur.Previous().Address()
	if memberIndex(tab, caller) >= 0 {
		return errors.New("already a member")
	}

	tab.members = append(tab.members, Member{addr: caller, name: name})
	return nil
}

// AddExpense records that the caller paid `amount` minor units for
// the group. The amount is split equally among current members; the
// remainder (amount % members) is assigned one unit at a time to the
// earliest members, deterministically, so shares always sum exactly
// to the amount.
func AddExpense(cur realm, tabID int, amount int64, note string) error {
	if amount <= 0 || amount > maxAmount {
		return errors.New("amount out of range")
	}
	if len(note) > maxNoteLen {
		return errors.New("note too long")
	}
	tab := findTab(tabID)
	if tab == nil {
		return errors.New("tab not found")
	}
	if tab.closed {
		return errors.New("tab is closed")
	}
	if len(tab.expenses) >= maxExpenses {
		return errors.New("expense limit reached")
	}
	caller := cur.Previous().Address()
	if memberIndex(tab, caller) < 0 {
		return errors.New("only members can add expenses")
	}

	n := int64(len(tab.members))
	base := amount / n
	remainder := amount % n
	shares := make([]Share, 0, len(tab.members))
	for i, m := range tab.members {
		share := base
		if int64(i) < remainder {
			share++
		}
		shares = append(shares, Share{addr: m.addr, amount: share})
	}

	tab.expenses = append(tab.expenses, Expense{
		id:     len(tab.expenses) + 1,
		payer:  caller,
		amount: amount,
		note:   note,
		shares: shares,
	})
	return nil
}

// CloseTab freezes a tab: no new members, no new expenses. Balances
// and settlement suggestions stay readable forever. Owner only.
func CloseTab(cur realm, tabID int) error {
	tab := findTab(tabID)
	if tab == nil {
		return errors.New("tab not found")
	}
	if tab.closed {
		return errors.New("tab already closed")
	}
	if cur.Previous().Address() != tab.owner {
		return errors.New("only the owner can close the tab")
	}

	tab.closed = true
	return nil
}

// TabCount returns how many tabs exist.
func TabCount() int {
	return len(tabs)
}

// BalanceOf returns a member's net balance on a tab:
// total paid minus total owed. Positive means the group owes them;
// negative means they owe the group. Non-members and unknown tabs
// return 0.
func BalanceOf(tabID int, who address) int64 {
	tab := findTab(tabID)
	if tab == nil {
		return 0
	}
	return balanceOf(tab, who)
}

func findTab(tabID int) *Tab {
	for _, tab := range tabs {
		if tab.id == tabID {
			return tab
		}
	}
	return nil
}

func memberIndex(tab *Tab, who address) int {
	for i, m := range tab.members {
		if m.addr == who {
			return i
		}
	}
	return -1
}

func balanceOf(tab *Tab, who address) int64 {
	var balance int64
	for _, e := range tab.expenses {
		if e.payer == who {
			balance += e.amount
		}
		for _, s := range e.shares {
			if s.addr == who {
				balance -= s.amount
			}
		}
	}
	return balance
}

// transfer is one suggested settlement payment.
type transfer struct {
	from   address
	to     address
	amount int64
}

// settlements greedily matches debtors to creditors, producing at
// most (members - 1) transfers that zero every balance. Order is
// deterministic: members are processed in join order.
func settlements(tab *Tab) []transfer {
	type entry struct {
		addr    address
		balance int64
	}
	var debtors []entry
	var creditors []entry
	for _, m := range tab.members {
		b := balanceOf(tab, m.addr)
		if b < 0 {
			debtors = append(debtors, entry{addr: m.addr, balance: -b})
		} else if b > 0 {
			creditors = append(creditors, entry{addr: m.addr, balance: b})
		}
	}

	var out []transfer
	i, j := 0, 0
	for i < len(debtors) && j < len(creditors) {
		pay := debtors[i].balance
		if creditors[j].balance < pay {
			pay = creditors[j].balance
		}
		out = append(out, transfer{from: debtors[i].addr, to: creditors[j].addr, amount: pay})
		debtors[i].balance -= pay
		creditors[j].balance -= pay
		if debtors[i].balance == 0 {
			i++
		}
		if creditors[j].balance == 0 {
			j++
		}
	}
	return out
}
