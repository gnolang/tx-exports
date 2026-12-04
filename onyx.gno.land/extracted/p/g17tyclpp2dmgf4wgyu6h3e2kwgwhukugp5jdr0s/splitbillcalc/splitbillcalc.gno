// Package splitbillcalc implements the netting math behind SplitBill Tavern.
//
// Given a list of shared expenses (one payer fronting money on behalf of a
// set of participants), it computes each person's net balance and a minimal
// set of transfers that settles the whole group. It is a pure package: it
// holds no state and can be reused by any realm that needs bill splitting.
package splitbillcalc

import (
	"errors"
	"sort"
)

// Expense is a single shared expense: Payer fronted Amount (in ugnot) that
// is shared equally between every address in Participants.
type Expense struct {
	Payer        address
	Amount       int64
	Participants []address
}

// Transfer is a single settlement payment of Amount (in ugnot) from From
// to To.
type Transfer struct {
	From   address
	To     address
	Amount int64
}

// NetBalances returns the net balance of every address involved in the
// given expenses. A positive balance means the group owes that person money
// (they fronted more than their share); a negative balance means they owe
// the group. The sum of all returned balances is always zero.
//
// Shares are split equally; when an amount does not divide evenly, the
// leftover ugnot units are assigned deterministically to the first
// participants in sorted address order, so every node computes the same
// split.
func NetBalances(expenses []Expense) (map[address]int64, error) {
	balances := make(map[address]int64)
	for _, e := range expenses {
		if e.Amount <= 0 {
			return nil, errors.New("expense amount must be positive")
		}
		if len(e.Participants) == 0 {
			return nil, errors.New("expense must have at least one participant")
		}
		parts := sortedUnique(e.Participants)
		n := int64(len(parts))
		share := e.Amount / n
		remainder := e.Amount % n

		balances[e.Payer] += e.Amount
		for i, p := range parts {
			s := share
			if int64(i) < remainder {
				s++
			}
			balances[p] -= s
		}
	}
	return balances, nil
}

// balanceEntry is one non-zero balance used while settling.
type balanceEntry struct {
	addr address
	amt  int64
}

// entryList sorts entries by amount descending, then address ascending, so
// settlement order is deterministic. It implements sort.Interface.
type entryList []balanceEntry

func (l entryList) Len() int { return len(l) }

func (l entryList) Less(i, j int) bool {
	if l[i].amt != l[j].amt {
		return l[i].amt > l[j].amt
	}
	return l[i].addr < l[j].addr
}

func (l entryList) Swap(i, j int) { l[i], l[j] = l[j], l[i] }

// SettleTransfers converts net balances into a minimal list of transfers
// using the classic greedy algorithm: the largest debtor pays the largest
// creditor first. The result has at most (number of non-zero balances - 1)
// transfers.
func SettleTransfers(balances map[address]int64) []Transfer {
	var debtors, creditors entryList
	for a, b := range balances {
		switch {
		case b < 0:
			debtors = append(debtors, balanceEntry{a, -b})
		case b > 0:
			creditors = append(creditors, balanceEntry{a, b})
		}
	}
	sort.Sort(debtors)
	sort.Sort(creditors)

	var out []Transfer
	i, j := 0, 0
	for i < len(debtors) && j < len(creditors) {
		amt := debtors[i].amt
		if creditors[j].amt < amt {
			amt = creditors[j].amt
		}
		out = append(out, Transfer{From: debtors[i].addr, To: creditors[j].addr, Amount: amt})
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

// TotalDebt returns the total amount debtors owe (the sum of the absolute
// values of all negative balances). It equals the total amount creditors
// are owed.
func TotalDebt(balances map[address]int64) int64 {
	var total int64
	for _, b := range balances {
		if b < 0 {
			total += -b
		}
	}
	return total
}

// addressList sorts addresses ascending. It implements sort.Interface.
type addressList []address

func (l addressList) Len() int           { return len(l) }
func (l addressList) Less(i, j int) bool { return l[i] < l[j] }
func (l addressList) Swap(i, j int)      { l[i], l[j] = l[j], l[i] }

// sortedUnique returns the given addresses sorted, with duplicates removed.
// A participant listed twice in one expense is charged once.
func sortedUnique(in []address) []address {
	seen := make(map[address]bool, len(in))
	out := make(addressList, 0, len(in))
	for _, a := range in {
		if !seen[a] {
			seen[a] = true
			out = append(out, a)
		}
	}
	sort.Sort(out)
	return []address(out)
}
