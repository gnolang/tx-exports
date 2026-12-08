package roundtab

import (
	"chain/runtime/unsafe"
	"errors"
	"strings"
	"time"
)

var (
	errInvalidAddress = errors.New("not a g1... address")
	errNoTab          = errors.New("no tab with that id")
	errTabClosed      = errors.New("tab is closed")
	errNotMember      = errors.New("caller is not a member of this tab")
	errNotOwner       = errors.New("only the tab owner can do that")
	errEmptyName      = errors.New("tab name cannot be empty")
	errNameTooLong    = errors.New("tab name is longer than 60 characters")
	errAliasTooLong   = errors.New("display name is longer than 32 characters")
	errBadAmount      = errors.New("amount must be greater than zero")
	errBadNote        = errors.New("note is longer than 120 characters")
	errClosedNotReady = errors.New("tab still has open balances or pending settlements")
	errNotSettled     = errors.New("members still owe each other")
	errPending        = errors.New("a settlement is still waiting for confirmation")
	errSelfJoin       = errors.New("caller is already a member")
	errNoParticipants = errors.New("an expense needs at least one participant")
	errNotPayee       = errors.New("only the receiver can confirm this settlement")
	errNotSettlement  = errors.New("no settlement with that id")
	errNotPending     = errors.New("settlement is not pending")
	errOverpay        = errors.New("amount is more than the payer owes on this tab")
	errAmountTooBig   = errors.New("amount is larger than 1,000,000,000,000")
)

// CreateTab opens a new shared tab. The caller becomes its owner and its first
// member. currency is a free label ("KRW", "USD", "GNOT"); amounts are whole
// units in that currency and are never moved by the realm itself.
func CreateTab(cur realm, name, currency, displayName string) (int, error) {
	caller := unsafe.PreviousRealm().Address()
	name = strings.TrimSpace(name)
	currency = strings.TrimSpace(currency)
	displayName = strings.TrimSpace(displayName)

	if name == "" {
		return 0, errEmptyName
	}
	if len(name) > 60 {
		return 0, errNameTooLong
	}
	if currency == "" {
		currency = "KRW"
	}
	if len(currency) > 8 {
		return 0, errors.New("currency label is longer than 8 characters")
	}
	if displayName == "" {
		displayName = shortAddr(caller)
	}
	if len(displayName) > 32 {
		return 0, errAliasTooLong
	}

	now := time.Now()
	t := &Tab{
		ID:        nextTabID,
		Name:      name,
		Currency:  currency,
		Owner:     caller,
		CreatedAt: now,
	}
	t.Members = append(t.Members, &Member{
		Addr:     caller,
		Name:     displayName,
		JoinedAt: now,
	})
	nextTabID++
	tabs = append(tabs, t)

	keeperOf(caller).TabsCreated++
	return t.ID, nil
}

// JoinTab adds the caller to an open tab under a display name.
func JoinTab(cur realm, tabID int, displayName string) error {
	caller := unsafe.PreviousRealm().Address()
	t := tabByID(tabID)
	if t == nil {
		return errNoTab
	}
	if t.Closed {
		return errTabClosed
	}
	if memberOf(t, caller) != nil {
		return errSelfJoin
	}
	displayName = strings.TrimSpace(displayName)
	if displayName == "" {
		displayName = shortAddr(caller)
	}
	if len(displayName) > 32 {
		return errAliasTooLong
	}
	t.Members = append(t.Members, &Member{
		Addr:     caller,
		Name:     displayName,
		JoinedAt: time.Now(),
	})
	keeperOf(caller).TabsJoined++
	return nil
}

// AddExpense records a bill: payer paid amount for the participants, split
// evenly. Any member can write it down (the person who has the receipt usually
// does), the ledger keeps who paid and who shared it.
func AddExpense(cur realm, tabID int, payer string, participants string, amount int64, note string) error {
	caller := unsafe.PreviousRealm().Address()
	t := tabByID(tabID)
	if t == nil {
		return errNoTab
	}
	if t.Closed {
		return errTabClosed
	}
	if memberOf(t, caller) == nil {
		return errNotMember
	}
	if amount <= 0 {
		return errBadAmount
	}
	if amount > maxAmount {
		return errAmountTooBig
	}
	note = strings.TrimSpace(note)
	if len(note) > 120 {
		return errBadNote
	}

	payerAddr, err := parseAddr(payer)
	if err != nil {
		return err
	}
	payerMember := memberOf(t, payerAddr)
	if payerMember == nil {
		return errors.New("payer is not a member of this tab")
	}

	parts, err := resolveParticipants(t, participants)
	if err != nil {
		return err
	}

	// All checks are done: from here on the state changes and nothing returns.
	shares := splitEven(amount, len(parts))
	payerMember.Paid += amount
	payerMember.Net += amount
	for i, p := range parts {
		memberOf(t, p).Net -= shares[i]
	}

	exp := &Expense{
		ID:           len(t.Expenses) + 1,
		Payer:        payerAddr,
		Amount:       amount,
		Participants: parts,
		Note:         note,
		CreatedAt:    time.Now(),
	}
	t.Expenses = append(t.Expenses, exp)
	appendEntry(t, KindExpense, exp.ID, caller, payerAddr, amount, canonicalAddresses(parts), note)
	return nil
}

// CloseTab archives a fully settled tab. Only the owner can close it, and only
// when every net balance is zero and no settlement is waiting.
func CloseTab(cur realm, tabID int) error {
	caller := unsafe.PreviousRealm().Address()
	t := tabByID(tabID)
	if t == nil {
		return errNoTab
	}
	if t.Owner != caller {
		return errNotOwner
	}
	if t.Closed {
		return errTabClosed
	}
	if isSettled(t) == false {
		return errNotSettled
	}
	if pendingCount(t) > 0 {
		return errPending
	}
	t.Closed = true
	t.ClosedAt = time.Now()
	return nil
}

// resolveParticipants turns "all" or a comma separated address list into a
// de-duplicated, member-checked participant set in a stable order.
func resolveParticipants(t *Tab, raw string) ([]address, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil, errNoParticipants
	}
	if strings.EqualFold(raw, "all") {
		out := make([]address, 0, len(t.Members))
		for _, m := range t.Members {
			out = append(out, m.Addr)
		}
		return out, nil
	}
	seen := make(map[address]bool)
	out := make([]address, 0, 4)
	for _, piece := range strings.Split(raw, ",") {
		piece = strings.TrimSpace(piece)
		if piece == "" {
			continue
		}
		addr, err := parseAddr(piece)
		if err != nil {
			return nil, err
		}
		if memberOf(t, addr) == nil {
			return nil, errors.New("participant " + piece + " is not a member of this tab")
		}
		if seen[addr] {
			continue
		}
		seen[addr] = true
		out = append(out, addr)
	}
	if len(out) == 0 {
		return nil, errNoParticipants
	}
	return out, nil
}

// canonicalAddresses sorts addresses so the same participant set always hashes
// to the same string.
func canonicalAddresses(addrs []address) string {
	strs := make([]string, len(addrs))
	for i, a := range addrs {
		strs[i] = a.String()
	}
	// insertion sort: participant lists are short, and this avoids depending on
	// reflection based sorting inside the VM.
	for i := 1; i < len(strs); i++ {
		for j := i; j > 0 && strs[j] < strs[j-1]; j-- {
			strs[j], strs[j-1] = strs[j-1], strs[j]
		}
	}
	return strings.Join(strs, ",")
}
