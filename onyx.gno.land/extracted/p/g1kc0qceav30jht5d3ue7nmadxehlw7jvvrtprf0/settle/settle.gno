// Package settle works out who should pay whom to clear a group's debts.
//
// It knows nothing about realms, coins or tabs: you hand it net balances
// keyed by any string (usually an address) and it hands back a short list of
// transfers. That makes it usable from any realm that tracks shared costs:
// trips, DAOs paying contributors, a guild splitting server bills.
//
//	plan, err := settle.Plan(map[string]int64{"alice": 30, "bob": -10, "carol": -20})
//	// carol -> alice 20, bob -> alice 10
package settle

import "errors"

// Transfer is one payment in a settlement plan.
type Transfer struct {
	From   string
	To     string
	Amount int64
}

var (
	ErrUnbalanced = errors.New("settle: balances do not sum to zero")
	ErrOverflow   = errors.New("settle: amount too large")
)

type party struct {
	key string
	amt int64 // always positive: what they owe, or what they're owed
}

// Plan returns transfers that bring every balance to zero.
//
// A positive balance means the party is owed money, a negative one means it
// owes. Balances must sum to zero. Zero balances are ignored.
//
// Finding the true minimum number of transfers is NP-hard, so Plan does what
// people do at the table: first it pairs anyone who owes exactly what someone
// else is owed (one payment clears two people), then it repeatedly has the
// biggest debtor pay the biggest creditor. The result never has more than
// n-1 transfers and is the same for the same input, whatever the map order.
func Plan(balances map[string]int64) ([]Transfer, error) {
	var debtors, creditors []party
	var sum int64
	for k, v := range balances {
		if v > 0 {
			creditors = append(creditors, party{k, v})
		} else if v < 0 {
			if v == minInt64 {
				return nil, ErrOverflow
			}
			debtors = append(debtors, party{k, -v})
		}
		next := sum + v
		if (v > 0 && next < sum) || (v < 0 && next > sum) {
			return nil, ErrOverflow
		}
		sum = next
	}
	if sum != 0 {
		return nil, ErrUnbalanced
	}

	sortParties(debtors)
	sortParties(creditors)

	var out []Transfer

	// Pass 1: exact matches.
	for i := range debtors {
		for j := range creditors {
			if creditors[j].amt != 0 && creditors[j].amt == debtors[i].amt {
				out = append(out, Transfer{debtors[i].key, creditors[j].key, debtors[i].amt})
				debtors[i].amt, creditors[j].amt = 0, 0
				break
			}
		}
	}
	debtors = compact(debtors)
	creditors = compact(creditors)

	// Pass 2: biggest debtor pays biggest creditor until everyone is square.
	for len(debtors) > 0 && len(creditors) > 0 {
		d, c := &debtors[0], &creditors[0]
		x := d.amt
		if c.amt < x {
			x = c.amt
		}
		out = append(out, Transfer{d.key, c.key, x})
		d.amt -= x
		c.amt -= x
		debtors = compact(debtors)
		creditors = compact(creditors)
		sortParties(debtors)
		sortParties(creditors)
	}
	return out, nil
}

const minInt64 = -1 << 63

// sortParties orders by amount, largest first, then by key. Groups are small
// (a tab caps out at a few dozen people), so insertion sort is plenty.
func sortParties(ps []party) {
	for i := 1; i < len(ps); i++ {
		for j := i; j > 0 && before(ps[j], ps[j-1]); j-- {
			ps[j], ps[j-1] = ps[j-1], ps[j]
		}
	}
}

func before(a, b party) bool {
	if a.amt != b.amt {
		return a.amt > b.amt
	}
	return a.key < b.key
}

func compact(ps []party) []party {
	out := ps[:0]
	for _, p := range ps {
		if p.amt != 0 {
			out = append(out, p)
		}
	}
	return out
}
