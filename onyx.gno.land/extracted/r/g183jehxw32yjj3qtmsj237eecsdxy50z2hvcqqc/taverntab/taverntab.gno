// TavernTab is a guild tab ledger for Gno.land: a group ("table") records
// shared expenses on-chain, the realm splits each expense into per-member
// shares, members settle their shares, and anyone can read the resulting
// balances. Settlement is ledger-only: the realm never custodies coins, it
// records who fronted what and who has settled, so a table can close with
// every balance at zero. Amounts are int64 minor units (ugnot-sized).
//
// Identity always comes from the live crossing frame
// (cur.Previous().Address()), never from address parameters. User text is
// sanitized on write so Render output is safe to display.
package taverntab

import (
	"strconv"
	"strings"
)

const (
	maxMembers = 32
	maxNameLen = 64
	maxMemoLen = 128
)

// Share is one participant's portion of an expense.
type Share struct {
	Member  address
	Amount  int64
	Settled bool
}

// Expense is a single fronted cost split among participants.
type Expense struct {
	ID      int
	TableID int
	Payer   address
	Memo    string
	Amount  int64
	Shares  []Share
}

// Table is a group sharing a tab.
type Table struct {
	ID         int
	Name       string
	Owner      address
	Members    []address
	Closed     bool
	ExpenseIDs []int
}

var (
	tables        []*Table
	expenses      []*Expense
	nextTableID   = 1
	nextExpenseID = 1
)

// ---------- crossing functions (state-changing) ----------

// CreateTable opens a new table owned by the caller, who becomes its
// first member. Returns the table ID.
func CreateTable(cur realm, name string) int {
	return createTable(callerOf(cur), name)
}

// AddMember adds member to a table. Only the table owner may add members.
func AddMember(cur realm, tableID int, member address) {
	addMember(callerOf(cur), tableID, member)
}

// AddExpense records an expense fronted by the caller and split equally
// among all current members. Returns the expense ID.
func AddExpense(cur realm, tableID int, memo string, amount int64) int {
	caller := callerOf(cur)
	t := mustTable(tableID)
	return addExpense(caller, tableID, memo, amount, t.Members, nil)
}

// AddExpenseFor records an expense split equally among the listed
// participants (comma-separated g1 addresses, each must be a member).
// The payer is the caller and need not be a participant.
func AddExpenseFor(cur realm, tableID int, memo string, amount int64, participants string) int {
	caller := callerOf(cur)
	return addExpense(caller, tableID, memo, amount, parseParticipants(participants), nil)
}

// AddExpenseWeighted records an expense split among all current members
// proportionally to comma-separated integer weights aligned with the
// member list order (see TableInfo / Render for that order).
func AddExpenseWeighted(cur realm, tableID int, memo string, amount int64, weights string) int {
	caller := callerOf(cur)
	t := mustTable(tableID)
	return addExpense(caller, tableID, memo, amount, t.Members, parseWeights(weights, len(t.Members)))
}

// Settle marks the caller's share of an expense as settled.
func Settle(cur realm, expenseID int) {
	settle(callerOf(cur), expenseID)
}

// CloseTable closes a table once every share is settled. Owner only.
func CloseTable(cur realm, tableID int) {
	closeTable(callerOf(cur), tableID)
}

// ---------- queries (read-only) ----------

// TableCount returns how many tables exist.
func TableCount() int { return len(tables) }

// ExpenseCount returns how many expenses exist across all tables.
func ExpenseCount() int { return len(expenses) }

// Balance returns member's net position at a table: positive means the
// member should receive that amount, negative means they should pay.
// Balance = (fronted - settled-received) - unsettled shares.
func Balance(tableID int, member address) int64 {
	return balanceOf(tableID, member)
}

// TableInfo returns "id|name|owner|memberCount|closed|expenseCount".
func TableInfo(tableID int) string {
	t := mustTable(tableID)
	return strconv.Itoa(t.ID) + "|" + t.Name + "|" + string(t.Owner) + "|" +
		strconv.Itoa(len(t.Members)) + "|" + strconv.FormatBool(t.Closed) + "|" +
		strconv.Itoa(len(t.ExpenseIDs))
}

// Render serves the gnoweb page: "" lists tables, "table/<id>" shows one
// table with member balances and expense settlement status.
func Render(path string) string {
	if path == "" {
		out := "# TavernTab\n\nGuild tab ledger. Tables: " + strconv.Itoa(len(tables)) + "\n"
		for _, t := range tables {
			state := "open"
			if t.Closed {
				state = "closed"
			}
			out += "\n- Table " + strconv.Itoa(t.ID) + ": " + t.Name +
				" (" + strconv.Itoa(len(t.Members)) + " members, " + state +
				") - open path table/" + strconv.Itoa(t.ID)
		}
		if len(tables) == 0 {
			out += "\nNo tables yet. Call CreateTable to open one."
		}
		return out
	}
	if strings.HasPrefix(path, "table/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "table/"))
		if err != nil {
			return "Invalid table path."
		}
		t := findTable(id)
		if t == nil {
			return "Table not found."
		}
		out := "# Table " + strconv.Itoa(t.ID) + ": " + t.Name + "\n"
		out += "\nOwner: " + string(t.Owner)
		if t.Closed {
			out += "\nStatus: closed"
		} else {
			out += "\nStatus: open"
		}
		out += "\n\n## Balances\n"
		for _, m := range t.Members {
			out += "\n- " + string(m) + ": " + strconv.FormatInt(balanceOf(t.ID, m), 10)
		}
		out += "\n\n## Expenses\n"
		if len(t.ExpenseIDs) == 0 {
			out += "\nNone yet."
		}
		for _, eid := range t.ExpenseIDs {
			e := findExpense(eid)
			settled := 0
			for _, s := range e.Shares {
				if s.Settled {
					settled++
				}
			}
			out += "\n- Expense " + strconv.Itoa(e.ID) + ": " + e.Memo +
				" - " + strconv.FormatInt(e.Amount, 10) +
				" fronted by " + string(e.Payer) +
				" (" + strconv.Itoa(settled) + "/" + strconv.Itoa(len(e.Shares)) + " settled)"
		}
		return out
	}
	return "Unknown path. Use table/<id>."
}

// ---------- internals ----------

func callerOf(cur realm) address {
	if !cur.IsCurrent() {
		panic("taverntab: spoofed realm")
	}
	return cur.Previous().Address()
}

func createTable(caller address, name string) int {
	clean := sanitize(name, maxNameLen)
	if clean == "" {
		panic("taverntab: table name must not be empty")
	}
	t := &Table{
		ID:      nextTableID,
		Name:    clean,
		Owner:   caller,
		Members: []address{caller},
	}
	nextTableID++
	tables = append(tables, t)
	return t.ID
}

func addMember(caller address, tableID int, member address) {
	t := mustTable(tableID)
	if t.Closed {
		panic("taverntab: table is closed")
	}
	if caller != t.Owner {
		panic("taverntab: only the owner can add members")
	}
	if !member.IsValid() {
		panic("taverntab: invalid member address")
	}
	if isMember(t, member) {
		panic("taverntab: member already at table")
	}
	if len(t.Members) >= maxMembers {
		panic("taverntab: table is full")
	}
	t.Members = append(t.Members, member)
}

func addExpense(caller address, tableID int, memo string, amount int64, participants []address, weights []int64) int {
	t := mustTable(tableID)
	if t.Closed {
		panic("taverntab: table is closed")
	}
	if !isMember(t, caller) {
		panic("taverntab: payer must be a member")
	}
	if amount <= 0 {
		panic("taverntab: amount must be positive")
	}
	if len(participants) == 0 {
		panic("taverntab: expense needs at least one participant")
	}
	for i, p := range participants {
		if !isMember(t, p) {
			panic("taverntab: participant is not a member")
		}
		for j := 0; j < i; j++ {
			if participants[j] == p {
				panic("taverntab: duplicate participant")
			}
		}
	}
	var amounts []int64
	if weights == nil {
		amounts = equalShares(amount, len(participants))
	} else {
		amounts = weightedShares(amount, weights)
	}
	e := &Expense{
		ID:      nextExpenseID,
		TableID: tableID,
		Payer:   caller,
		Memo:    sanitize(memo, maxMemoLen),
		Amount:  amount,
	}
	for i, p := range participants {
		// The payer fronted the full amount, so their own share is already covered.
		e.Shares = append(e.Shares, Share{Member: p, Amount: amounts[i], Settled: p == caller})
	}
	nextExpenseID++
	expenses = append(expenses, e)
	t.ExpenseIDs = append(t.ExpenseIDs, e.ID)
	return e.ID
}

func settle(caller address, expenseID int) {
	e := findExpense(expenseID)
	if e == nil {
		panic("taverntab: expense not found")
	}
	for i := range e.Shares {
		if e.Shares[i].Member == caller {
			if e.Shares[i].Settled {
				panic("taverntab: share already settled")
			}
			e.Shares[i].Settled = true
			return
		}
	}
	panic("taverntab: caller has no share in this expense")
}

func closeTable(caller address, tableID int) {
	t := mustTable(tableID)
	if caller != t.Owner {
		panic("taverntab: only the owner can close the table")
	}
	if t.Closed {
		panic("taverntab: table already closed")
	}
	for _, eid := range t.ExpenseIDs {
		e := findExpense(eid)
		for _, s := range e.Shares {
			if !s.Settled {
				panic("taverntab: unsettled shares remain")
			}
		}
	}
	t.Closed = true
}

func balanceOf(tableID int, member address) int64 {
	var bal int64
	for _, e := range expenses {
		if e.TableID != tableID {
			continue
		}
		if e.Payer == member {
			bal += e.Amount
			for _, s := range e.Shares {
				if s.Settled {
					bal -= s.Amount
				}
			}
		}
		for _, s := range e.Shares {
			if s.Member == member && !s.Settled {
				bal -= s.Amount
			}
		}
	}
	return bal
}

func findTable(id int) *Table {
	for _, t := range tables {
		if t.ID == id {
			return t
		}
	}
	return nil
}

func mustTable(id int) *Table {
	t := findTable(id)
	if t == nil {
		panic("taverntab: table not found")
	}
	return t
}

func findExpense(id int) *Expense {
	for _, e := range expenses {
		if e.ID == id {
			return e
		}
	}
	return nil
}

func isMember(t *Table, who address) bool {
	for _, m := range t.Members {
		if m == who {
			return true
		}
	}
	return false
}

func parseParticipants(s string) []address {
	parts := strings.Split(s, ",")
	out := make([]address, 0, len(parts))
	for _, p := range parts {
		a := address(strings.TrimSpace(p))
		if !a.IsValid() {
			panic("taverntab: invalid participant address")
		}
		out = append(out, a)
	}
	return out
}

func parseWeights(s string, want int) []int64 {
	parts := strings.Split(s, ",")
	if len(parts) != want {
		panic("taverntab: weights must align with member count")
	}
	out := make([]int64, 0, want)
	for _, p := range parts {
		w, err := strconv.ParseInt(strings.TrimSpace(p), 10, 64)
		if err != nil {
			panic("taverntab: invalid weight")
		}
		out = append(out, w)
	}
	return out
}

// sanitize strips control and markdown-active characters and truncates,
// so stored text is always safe to render.
func sanitize(s string, maxLen int) string {
	out := ""
	for i := 0; i < len(s) && len(out) < maxLen; i++ {
		c := s[i]
		if c < 32 || c > 126 {
			continue
		}
		switch c {
		case '[', ']', '(', ')', '<', '>', '#', '*', '`', '|', '\\':
			continue
		}
		out += string(c)
	}
	return strings.TrimSpace(out)
}
