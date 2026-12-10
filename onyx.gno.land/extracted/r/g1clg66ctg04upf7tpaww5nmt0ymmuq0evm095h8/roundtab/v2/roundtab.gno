package roundtab

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"time"
)

// The crossing functions below are the realm's public API. Each one checks
// that it was reached by a direct user call, reads the caller and any attached
// coins, parses arguments, and delegates the rules to ledger.gno.

// assertUserCall rejects any call that did not come straight from a user
// account. Without it an intermediary realm could stand between the signer and
// this realm and act with its own identity, which is how cross-realm
// confusion bugs start.
func assertUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("invalid non-user call")
	}
}

// CreateTab opens a new tab and puts the caller on it as the first member.
// It returns the new tab's ID. Any user can open a tab: no registration, no
// fee, no admin.
func CreateTab(cur realm, name string, displayName string) int {
	assertUserCall(cur)
	return createTab(cur.Previous().Address(), name, displayName, time.Now())
}

// JoinTab adds the caller to an open tab under the given display name.
func JoinTab(cur realm, tabID int, displayName string) {
	assertUserCall(cur)
	joinTab(getTab(tabID), cur.Previous().Address(), displayName, time.Now())
}

// SetDisplayName changes the caller's own display name on a tab.
func SetDisplayName(cur realm, tabID int, displayName string) {
	assertUserCall(cur)
	setName(getTab(tabID), cur.Previous().Address(), displayName)
}

// LeaveTab removes the caller from a tab they have already settled up on.
func LeaveTab(cur realm, tabID int) {
	assertUserCall(cur)
	leaveTab(getTab(tabID), cur.Previous().Address())
}

// AddExpense puts a shared cost on the ledger. Any member may record an
// expense, including one somebody else paid for, which is how a group logs
// the round of drinks the person at the bar covered.
//
// amountGNOT is a decimal GNOT string such as "12.5". participantsCSV is a
// comma separated list of member addresses; empty means everyone on the tab.
// The split is equal and the remainder in ugnot goes to the first participants
// in the list, so shares always sum to the amount.
func AddExpense(cur realm, tabID int, payer string, amountGNOT string, memo string, participantsCSV string) int {
	assertUserCall(cur)

	amount, err := ParseAmount(amountGNOT)
	if err != nil {
		panic("invalid amount: " + err.Error())
	}
	payerAddr := parseMemberAddress(payer, "payer")
	return addExpense(getTab(tabID), cur.Previous().Address(), payerAddr, amount, memo, participantsCSV, time.Now())
}

// AddExpenseSplit puts a shared cost on the ledger with an explicit amount per
// participant, for costs that are not shared evenly: participantsCSV and
// amountsCSV line up one to one, and the amounts add up to the expense.
func AddExpenseSplit(cur realm, tabID int, payer string, memo string, participantsCSV string, amountsCSV string) int {
	assertUserCall(cur)

	payerAddr := parseMemberAddress(payer, "payer")
	return addExpenseSplit(getTab(tabID), cur.Previous().Address(), payerAddr, memo, participantsCSV, amountsCSV, time.Now())
}

// VoidExpense marks an expense as void without erasing it. The payer or the tab
// creator may void it, and the reason is kept with the correction. Every
// balance, the settle-up plan and the total spent are derived from the record
// minus its voids, so the ledger never has to be rewritten to fix a typo.
func VoidExpense(cur realm, tabID int, expenseID int, reason string) {
	assertUserCall(cur)
	voidExpense(getTab(tabID), cur.Previous().Address(), expenseID, reason, time.Now())
}

// Settle pays down part of the caller's debt on a tab. The coins attached to
// the call are forwarded to the creditor in the same transaction, so the realm
// never holds anybody's money for longer than the call that carried it.
// It returns the amount settled, in ugnot.
func Settle(cur realm, tabID int, to string) int64 {
	assertUserCall(cur)

	t := getTab(tabID)
	caller := cur.Previous().Address()
	toAddr := parseMemberAddress(to, "recipient")
	amount := unsafe.OriginSend().AmountOf(Denom)

	checkSettlement(t, caller, toAddr, amount)

	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		toAddr,
		chain.Coins{chain.NewCoin(Denom, amount)},
	)
	recordSettlement(t, caller, toAddr, amount, time.Now())
	return amount
}

// CloseTab ends a tab. Only the creator may close it, and only when every
// balance is exactly zero, so a closed tab is a settled tab.
func CloseTab(cur realm, tabID int) {
	assertUserCall(cur)
	closeTab(getTab(tabID), cur.Previous().Address())
}
