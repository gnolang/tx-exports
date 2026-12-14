package settle

import (
	"errors"
	"sort"
)

// ErrBadUnit means the RoundPlan unit is below 1.
var ErrBadUnit = errors.New("settle: unit must be positive")

// RoundPlan turns a plan into one whose amounts are all multiples of unit
// (say 1 GNOT, or 5 euros in cents).
//
// It nets the plan into balances (FromDebts), rounds each balance to a
// multiple of unit, down or up, so the rounded balances still sum to zero
// (largest remainder: the balances with the largest leftover round up, ties
// by ID), and settles the rounded balances with Minimal.
//
// If everyone pays the returned plan, each participant ends within unit-1 of
// settled. What is left is returned as dust: the non-zero
// leftovers, sorted by ID, summing to zero, each strictly between -unit and
// unit. Settle the dust with Minimal(dust) or forgive it. With unit 1 the
// plan is Minimal's and dust is empty.
//
//	RoundPlan([c -> a: 1050, b -> a: 990], 100)
//	  == [b -> a: 1000, c -> a: 1000], dust [a +40, b +10, c -50]
//	  (a is still owed 40, b overpaid 10, c still owes 50)
func RoundPlan(transfers []Transfer, unit int64) ([]Transfer, []Balance, error) {
	if unit < 1 {
		return nil, nil, ErrBadUnit
	}
	bs, err := FromDebts(transfers)
	if err != nil {
		return nil, nil, err
	}
	// Round every balance down; count how many units the downs fall short.
	fracs := make([]Balance, len(bs))
	var short, acc int64
	for i, b := range bs {
		r := b.Amount % unit
		if r < 0 {
			r += unit
		}
		fracs[i] = Balance{ID: b.ID, Amount: r}
		if bs[i].Amount, err = add(b.Amount, -r); err != nil {
			return nil, nil, err
		}
		// acc += r modulo unit, without overflow.
		if r >= unit-acc {
			acc = r - (unit - acc)
			short++
		} else {
			acc += r
		}
	}
	// The largest leftovers round up instead.
	sort.Sort(byLeftover(fracs))
	up := map[string]bool{}
	for i := int64(0); i < short; i++ {
		up[fracs[i].ID] = true
	}
	for i, b := range bs {
		if up[b.ID] {
			if bs[i].Amount, err = add(b.Amount, unit); err != nil {
				return nil, nil, err
			}
		}
	}
	dust := []Balance{}
	for _, f := range fracs {
		d := f.Amount
		if up[f.ID] {
			d -= unit
		}
		if d != 0 {
			dust = append(dust, Balance{ID: f.ID, Amount: d})
		}
	}
	sort.Sort(byID(dust))
	plan, err := Minimal(bs)
	if err != nil {
		return nil, nil, err
	}
	return plan, dust, nil
}

// byLeftover orders largest leftover first, ties by ID.
type byLeftover []Balance

func (s byLeftover) Len() int      { return len(s) }
func (s byLeftover) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byLeftover) Less(i, j int) bool {
	if s[i].Amount != s[j].Amount {
		return s[i].Amount > s[j].Amount
	}
	return s[i].ID < s[j].ID
}
