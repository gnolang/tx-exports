package settle

import "strconv"

// Net nets each pair's debts against each other: "a owes b 10" and "b owes
// a 4" become "a owes b 6", and debts between the same two people in the
// same direction add up. Pairs that cancel out disappear. Unlike Minimal it
// never introduces a payment between people who had no debt between them.
// Output order as Minimal's. Amounts must be >= 0 (ErrNegative), IDs
// non-empty (ErrEmptyID); self-debts are dropped.
func Net(debts []Transfer) ([]Transfer, error) {
	type pair struct {
		lo, hi string
		amt    int64 // what lo owes hi (negative: hi owes lo)
	}
	idx := map[string]int{}
	pairs := []pair{}
	for _, d := range debts {
		if d.Amount < 0 {
			return nil, ErrNegative
		}
		if d.From == "" || d.To == "" {
			return nil, ErrEmptyID
		}
		if d.From == d.To || d.Amount == 0 {
			continue
		}
		lo, hi, amt := d.From, d.To, d.Amount
		if hi < lo {
			lo, hi, amt = hi, lo, -amt
		}
		// Length-prefixed, so no two different pairs share a key whatever
		// bytes the IDs hold.
		k := strconv.Itoa(len(lo)) + ":" + lo + hi
		i, ok := idx[k]
		if !ok {
			i = len(pairs)
			idx[k] = i
			pairs = append(pairs, pair{lo: lo, hi: hi})
		}
		var err error
		if pairs[i].amt, err = add(pairs[i].amt, amt); err != nil {
			return nil, err
		}
	}
	out := []Transfer{}
	for _, p := range pairs {
		switch {
		case p.amt > 0:
			out = append(out, Transfer{From: p.lo, To: p.hi, Amount: p.amt})
		case p.amt < 0:
			out = append(out, Transfer{From: p.hi, To: p.lo, Amount: -p.amt})
		}
	}
	sortTransfers(out)
	return out, nil
}

// PlanFor returns one person's part of a plan: what they pay and what they
// receive, each in the plan's order.
func PlanFor(transfers []Transfer, id string) (pay, receive []Transfer) {
	pay, receive = []Transfer{}, []Transfer{}
	for _, t := range transfers {
		if t.From == id {
			pay = append(pay, t)
		}
		if t.To == id {
			receive = append(receive, t)
		}
	}
	return pay, receive
}
