// Package roundtab keeps a shared tab for a group of people: who paid, what
// for, and who owes whom. Every expense is recorded on chain, balances are
// derived from the record, and debts are settled with real GNOT transfers
// through the chain banker. The realm renders its own UI in gnoweb, so a tab
// link is the whole app.
package roundtab

import (
	"time"
)

const (
	// MaxMembers caps how many people can join one tab. Keeps every derived
	// balance table small enough to render and iterate in one transaction.
	MaxMembers = 50

	// MaxNameLen / MaxMemoLen keep user supplied text short enough to render
	// inside a markdown table on a single line.
	MaxNameLen = 48
	MaxMemoLen = 140

	// MaxExpenses caps the ledger of a single tab so net balance computation
	// stays bounded (members * expenses) for the lifetime of the realm.
	MaxExpenses = 500

	// MaxAmount is the largest single expense or settlement accepted, in
	// ugnot (1,000,000 GNOT). It leaves headroom for summing a full ledger
	// in int64 without overflowing.
	MaxAmount int64 = 1_000_000_000_000_000

	// Denom is the only coin this realm settles in.
	Denom = "ugnot"
)

// Member is one person on a tab. The display name is chosen by the member
// when they join and can be changed later; addresses are the identity.
type Member struct {
	Addr     address
	Name     string
	JoinedAt time.Time
}

// Expense records that Payer covered Amount for a set of participants.
// Shares holds one amount per participant and always sums to Amount, so the
// ledger never loses or invents a single ugnot to rounding.
type Expense struct {
	ID           int
	Payer        address
	Amount       int64
	Memo         string
	Participants []address
	Shares       []int64
	At           time.Time
}

// Settlement records a real coin transfer made through Settle. It is kept
// separately from expenses because it moves money, it does not describe a
// shared cost.
type Settlement struct {
	From   address
	To     address
	Amount int64
	At     time.Time
}

// Void records that an expense was voided: a mistake, a duplicate, a bill that
// was never actually paid. The expense itself stays in the record untouched and
// the void is appended next to it, so the history keeps both what was claimed
// and who corrected it, and when.
type Void struct {
	ExpenseID int
	By        address
	Reason    string
	At        time.Time
}

// Tab is the ledger for one group.
type Tab struct {
	ID          int
	Name        string
	Creator     address
	CreatedAt   time.Time
	Closed      bool
	Members     []Member
	Expenses    []Expense
	Settlements []Settlement
	Voids       []Void
}

// tabs is the realm state, indexed by position; Tab.ID is position+1.
var tabs []*Tab

// getTab returns the tab with the given 1-based ID, panicking on unknown IDs
// so every caller fails closed with one consistent message.
func getTab(id int) *Tab {
	if id < 1 || id > len(tabs) {
		panic("unknown tab id")
	}
	return tabs[id-1]
}

// memberOf returns the member entry for addr, or nil when addr is not on the tab.
func memberOf(t *Tab, addr address) *Member {
	for i := range t.Members {
		if t.Members[i].Addr == addr {
			return &t.Members[i]
		}
	}
	return nil
}

// requireMember panics unless addr joined the tab.
func requireMember(t *Tab, addr address) *Member {
	m := memberOf(t, addr)
	if m == nil {
		panic("caller is not a member of this tab")
	}
	return m
}

// requireOpen panics when the tab has been closed.
func requireOpen(t *Tab) {
	if t.Closed {
		panic("tab is closed")
	}
}
