package roundtab

import (
	"strconv"
	"strings"
	"time"
)

// This file holds the ledger's rules as plain functions over state. The
// crossing functions in roundtab.gno only do the chain work: read the caller,
// read attached coins, parse arguments, then hand off to these. Keeping the
// rules realm-free means every failure path can be unit tested directly.

// createTab opens a tab with caller as its first member.
func createTab(caller address, name string, displayName string, now time.Time) int {
	name = cleanLine(name, MaxNameLen)
	if name == "" {
		panic("tab name is required")
	}
	displayName = cleanLine(displayName, MaxNameLen)
	if displayName == "" {
		displayName = ShortAddr(caller)
	}

	t := &Tab{
		ID:        len(tabs) + 1,
		Name:      name,
		Creator:   caller,
		CreatedAt: now,
	}
	t.Members = append(t.Members, Member{Addr: caller, Name: displayName, JoinedAt: now})
	tabs = append(tabs, t)
	return t.ID
}

// joinTab adds caller to an open tab under displayName.
func joinTab(t *Tab, caller address, displayName string, now time.Time) {
	requireOpen(t)
	if memberOf(t, caller) != nil {
		panic("already a member of this tab")
	}
	if len(t.Members) >= MaxMembers {
		panic("tab is full")
	}
	displayName = cleanLine(displayName, MaxNameLen)
	if displayName == "" {
		panic("display name is required")
	}
	t.Members = append(t.Members, Member{Addr: caller, Name: displayName, JoinedAt: now})
}

// setName changes caller's own display name.
func setName(t *Tab, caller address, displayName string) {
	m := requireMember(t, caller)
	displayName = cleanLine(displayName, MaxNameLen)
	if displayName == "" {
		panic("display name is required")
	}
	m.Name = displayName
}

// leaveTab removes a member who has no balance and no expenses on record.
func leaveTab(t *Tab, caller address) {
	requireOpen(t)
	requireMember(t, caller)
	if netFor(t, caller) != 0 {
		panic("settle your balance before leaving the tab")
	}
	for i := range t.Expenses {
		if isVoided(t, t.Expenses[i].ID) {
			continue
		}
		if t.Expenses[i].Payer == caller {
			panic("you have expenses on this tab; the tab keeps its history")
		}
		// A share without a payment is still history: Balances() builds its
		// rows from the current member list, so a participant who leaves takes
		// their share out of the table and the paid/owed totals stop matching
		// the tab. Refuse the leave instead of quietly breaking the ledger.
		for _, p := range t.Expenses[i].Participants {
			if p == caller {
				panic("you have a share on this tab; the tab keeps its history")
			}
		}
	}
	for i := range t.Members {
		if t.Members[i].Addr == caller {
			t.Members = append(t.Members[:i], t.Members[i+1:]...)
			return
		}
	}
}

// addExpense records a shared cost paid by payer and split equally across the
// participants named in participantsCSV. Empty means everyone on the tab.
func addExpense(t *Tab, caller address, payer address, amount int64, memo string, participantsCSV string, now time.Time) int {
	requireExpenseAllowed(t, caller, payer)
	if amount <= 0 {
		panic("invalid amount: amount must be positive")
	}
	if amount > MaxAmount {
		panic("invalid amount: amount is too large")
	}
	parts, err := splitParticipants(t, participantsCSV)
	if err != nil {
		panic(err.Error())
	}
	return recordExpense(t, payer, amount, memo, parts, equalShares(amount, len(parts)), now)
}

// addExpenseSplit records a shared cost with an explicit amount per
// participant, for the round where one person had the lobster. participantsCSV
// and amountsCSV must line up one to one and the shares must sum to the total.
func addExpenseSplit(t *Tab, caller address, payer address, memo string, participantsCSV string, amountsCSV string, now time.Time) int {
	requireExpenseAllowed(t, caller, payer)

	parts, err := splitParticipants(t, participantsCSV)
	if err != nil {
		panic(err.Error())
	}
	if strings.TrimSpace(amountsCSV) == "" {
		panic("an amount is required for every participant")
	}
	amountTexts := strings.Split(amountsCSV, ",")
	shares := make([]int64, 0, len(amountTexts))
	var total int64
	for _, text := range amountTexts {
		text = strings.TrimSpace(text)
		if text == "" {
			continue
		}
		share, err := ParseAmount(text)
		if err != nil {
			panic("invalid share amount: " + err.Error())
		}
		total += share
		if total > MaxAmount {
			panic("invalid amount: amount is too large")
		}
		shares = append(shares, share)
	}
	if len(shares) != len(parts) {
		panic("every participant needs exactly one amount")
	}
	return recordExpense(t, payer, total, memo, parts, shares, now)
}

// requireExpenseAllowed applies the checks every new expense needs.
func requireExpenseAllowed(t *Tab, caller address, payer address) {
	requireOpen(t)
	requireMember(t, caller)
	requireKnownMember(t, payer, "payer")
	if len(t.Expenses) >= MaxExpenses {
		panic("this tab has reached its expense limit")
	}
}

// recordExpense appends an expense whose shares are already resolved.
func recordExpense(t *Tab, payer address, amount int64, memo string, parts []address, shares []int64, now time.Time) int {
	memo = cleanLine(memo, MaxMemoLen)
	if memo == "" {
		memo = "shared expense"
	}
	exp := Expense{
		ID:           len(t.Expenses) + 1,
		Payer:        payer,
		Amount:       amount,
		Memo:         memo,
		Participants: parts,
		Shares:       shares,
		At:           now,
	}
	t.Expenses = append(t.Expenses, exp)
	return exp.ID
}

// checkSettlement rejects a payment that does not clear a real debt of the
// payer, or that would overpay it, before any coins move.
func checkSettlement(t *Tab, from address, to address, amount int64) {
	requireMember(t, from)
	requireKnownMember(t, to, "recipient")
	if from == to {
		panic("cannot settle with yourself")
	}
	if amount <= 0 {
		panic("send some ugnot with the call to settle")
	}
	if amount > MaxAmount {
		panic("invalid amount: amount is too large")
	}
	owed := -netFor(t, from)
	if owed <= 0 {
		panic("you do not owe anything on this tab")
	}
	if amount > owed {
		panic("amount is more than you owe; settle " + FormatAmount(owed) + " GNOT at most")
	}
}

// recordSettlement appends a settlement after the coins have moved.
func recordSettlement(t *Tab, from address, to address, amount int64, now time.Time) {
	if len(t.Settlements) >= MaxExpenses {
		panic("this tab has reached its settlement limit")
	}
	t.Settlements = append(t.Settlements, Settlement{From: from, To: to, Amount: amount, At: now})
}

// voidExpense marks an expense as void. The payer or the tab creator may void
// it, and the reason is kept with the correction. Nothing is erased: the
// expense keeps its ID, amount and split, and every balance is derived from
// the record minus its voids, so a reader can still see the mistake and who
// corrected it.
func voidExpense(t *Tab, caller address, expenseID int, reason string, now time.Time) {
	requireOpen(t)
	requireMember(t, caller)
	if expenseID < 1 || expenseID > len(t.Expenses) {
		panic("unknown expense id")
	}
	e := t.Expenses[expenseID-1]
	if caller != e.Payer && caller != t.Creator {
		panic("only the payer or the tab creator can void this expense")
	}
	if isVoided(t, expenseID) {
		panic("expense is already voided")
	}
	reason = cleanLine(reason, MaxMemoLen)
	if reason == "" {
		reason = "correction"
	}
	t.Voids = append(t.Voids, Void{ExpenseID: expenseID, By: caller, Reason: reason, At: now})
}

// isVoided reports whether an expense has been voided.
func isVoided(t *Tab, expenseID int) bool {
	for _, v := range t.Voids {
		if v.ExpenseID == expenseID {
			return true
		}
	}
	return false
}

// closeTab ends a fully settled tab at its creator's request.
func closeTab(t *Tab, caller address) {
	requireOpen(t)
	if caller != t.Creator {
		panic("only the tab creator can close it")
	}
	for _, net := range netBalances(t) {
		if net != 0 {
			panic("everyone must be settled up before the tab can close")
		}
	}
	t.Closed = true
}

// parseMemberAddress turns a bech32 string into an address the tab knows.
func parseMemberAddress(raw string, label string) address {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		panic(label + " address is required")
	}
	addr := address(raw)
	if !addr.IsValid() {
		panic("invalid " + label + " address")
	}
	return addr
}

// requireKnownMember panics unless addr joined the tab.
func requireKnownMember(t *Tab, addr address, label string) {
	if memberOf(t, addr) == nil {
		panic(label + " is not a member of this tab")
	}
}

// splitParticipants parses the participants argument. Empty means everybody
// currently on the tab; otherwise every address must be a member and no
// address may appear twice.
func splitParticipants(t *Tab, csv string) ([]address, error) {
	csv = strings.TrimSpace(csv)
	if csv == "" {
		all := make([]address, len(t.Members))
		for i := range t.Members {
			all[i] = t.Members[i].Addr
		}
		if len(all) == 0 {
			return nil, errNoParticipants
		}
		return all, nil
	}

	fields := strings.Split(csv, ",")
	out := make([]address, 0, len(fields))
	for _, f := range fields {
		f = strings.TrimSpace(f)
		if f == "" {
			continue
		}
		addr := address(f)
		if !addr.IsValid() {
			return nil, errBadParticipant
		}
		if memberOf(t, addr) == nil {
			return nil, errUnknownParticipant
		}
		for _, seen := range out {
			if seen == addr {
				return nil, errDuplicateParticipant
			}
		}
		out = append(out, addr)
	}
	if len(out) == 0 {
		return nil, errNoParticipants
	}
	return out, nil
}

// equalShares splits amount across n participants. The remainder (at most
// n-1 ugnot) is handed out one by one to the first participants, so the
// shares always sum back to amount exactly.
func equalShares(amount int64, n int) []int64 {
	if n <= 0 {
		panic("no participants")
	}
	base := amount / int64(n)
	rem := amount % int64(n)
	shares := make([]int64, n)
	for i := range shares {
		shares[i] = base
		if int64(i) < rem {
			shares[i]++
		}
	}
	return shares
}

// cleanLine trims, collapses whitespace runs, replaces pipes that would break
// a markdown table and enforces a length cap, so a name or memo always renders
// on one line.
func cleanLine(s string, max int) string {
	s = strings.ReplaceAll(s, "\t", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "<", "(")
	s = strings.ReplaceAll(s, ">", ")")
	s = strings.TrimSpace(s)
	for strings.Contains(s, "  ") {
		s = strings.ReplaceAll(s, "  ", " ")
	}
	return truncate(s, max)
}

// truncate shortens s to at most max bytes on a rune boundary.
func truncate(s string, max int) string {
	if len(s) <= max {
		return s
	}
	cut := max
	for cut > 0 && !utf8Start(s[cut]) {
		cut--
	}
	return strings.TrimSpace(s[:cut])
}

// utf8Start reports whether b begins a UTF-8 sequence (or is ASCII).
func utf8Start(b byte) bool {
	return b&0xC0 != 0x80
}

// itoa is a tiny helper so callers do not import strconv for one conversion.
func itoa(v int) string {
	return strconv.Itoa(v)
}
