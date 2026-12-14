// Package settle turns a group's debts into the fewest possible payments.
//
// Give it net balances (who is owed money, who owes money) and it returns a
// list of transfers that brings everyone back to zero. All amounts are int64
// in the smallest unit of whatever you count in (ugnot, cents, points). There
// are no floats, and every sum is checked for overflow.
//
// # Two algorithms
//
// Greedy repeatedly matches the participant who owes the most with the one
// who is owed the most and moves the smaller amount. Every step clears at
// least one participant, so n people with a non-zero balance never need more
// than n-1 transfers. It is fast (O(n²)) and is what most settle-up apps use.
//
// Minimal finds the true minimum. A set of transfers always splits the
// participants into groups that settle among themselves, and a group of k
// people needs at least k-1 transfers; so the fewest transfers is
// n - (the largest number of disjoint groups whose balances sum to zero).
// Minimal finds that partition exactly with a dynamic program over subsets
// (O(2^n · n)), then settles each group with Greedy. Above ExactLimit
// non-zero participants it falls back to Greedy, so the cost stays bounded.
// It also falls back when the positive balances sum past the int64 range.
//
//	a +8, e +9, b -2, c -7, d -8
//	Greedy:  d -> e: 8, c -> a: 7, b -> a: 1, b -> e: 1   (4 transfers)
//	Minimal: d -> a: 8, c -> e: 7, b -> e: 2              (3 transfers)
//
// Both are deterministic: ties are broken by ID, and the same input in any
// order gives the same list.
//
// # Usage
//
//	// 1. You already know the net balances.
//	transfers, err := settle.Minimal([]settle.Balance{
//		{ID: "alice", Amount: 30},  // alice is owed 30
//		{ID: "bob", Amount: -10},   // bob owes 10
//		{ID: "carol", Amount: -20}, // carol owes 20
//	})
//
//	// 2. You record who owes whom and let the Ledger net it out.
//	l := settle.NewLedger()
//	l.Owe("bob", "alice", 10)   // bob owes alice 10
//	l.Owe("carol", "alice", 20) // carol owes alice 20
//	l.Paid("bob", "alice", 4)   // bob paid 4 back
//	transfers, err := l.Transfers() // carol -> alice: 20, bob -> alice: 6
//
//	// 3. Split a bill exactly.
//	parts, _ := settle.SplitEqual(10, 3)                     // [4 3 3]
//	parts, _ = settle.SplitWeighted(100, []int64{2, 1, 1})   // [50 25 25]
//
// IDs are plain strings: addresses, usernames, anything unique.
//
// Check verifies any plan against its balances. Groups shows the
// independent sub-groups Minimal settles, RoundPlan makes a cash-friendly
// plan in multiples of a unit, FromDebts and Net turn a who-owes-whom list
// into balances or netted pairs, PlanFor picks one person's part of a plan,
// and SplitPercent splits by basis points.
package settle

import (
	"errors"
	"sort"
	"strconv"
)

var (
	// ErrUnbalanced means the balances do not sum to zero.
	ErrUnbalanced = errors.New("settle: balances do not sum to zero")
	// ErrOverflow means a sum or product would not fit in an int64.
	ErrOverflow = errors.New("settle: amount overflow")
	// ErrEmptyID means a participant ID is "".
	ErrEmptyID = errors.New("settle: empty participant id")
	// ErrDuplicate means two balances share an ID.
	ErrDuplicate = errors.New("settle: duplicate participant id")
	// ErrNegative means an amount or total that must be >= 0 is negative.
	ErrNegative = errors.New("settle: amount must not be negative")
	// ErrNoParts means a split was asked for zero parts.
	ErrNoParts = errors.New("settle: need at least one part")
	// ErrBadWeight means a SplitWeighted weight is below 1.
	ErrBadWeight = errors.New("settle: weights must be positive")
	// ErrWeightTooLarge means a SplitWeighted weight is above MaxWeight.
	ErrWeightTooLarge = errors.New("settle: weight above MaxWeight")
	// ErrPlanMismatch means the transfers given to Check do not settle the
	// balances, name an unknown participant, pay oneself, or move a
	// non-positive amount.
	ErrPlanMismatch = errors.New("settle: transfers do not settle the balances")
)

const (
	maxInt64 = int64(^uint64(0) >> 1)
	minInt64 = -maxInt64 - 1
)

// ExactLimit is the largest number of non-zero participants Minimal solves
// exactly; beyond it Minimal returns Greedy's answer, which is still at most
// n-1. The exact search costs O(2^n · n) time and 2^n memory, so each extra
// participant roughly doubles it: one call measured about 7M gas at 8
// people, 27M at 10, 114M at 12 and 2.2B at 16. A limit of 12 is fine for
// read-only queries; inside a transaction, use MinimalN with a smaller limit.
const ExactLimit = 12

// MaxExactLimit caps the limit MinimalN accepts. Larger limits are clamped
// to it, so a caller can never trigger a 2^n allocation beyond 2^16 entries.
const MaxExactLimit = 16

// Balance is one participant's net position.
// Positive Amount: the participant is owed money (a creditor).
// Negative Amount: the participant owes money (a debtor).
type Balance struct {
	ID     string
	Amount int64
}

// Transfer says From pays Amount to To. Amount is always > 0.
type Transfer struct {
	From   string
	To     string
	Amount int64
}

// String renders a transfer as "from -> to: amount".
func (t Transfer) String() string {
	return t.From + " -> " + t.To + ": " + strconv.FormatInt(t.Amount, 10)
}

// Minimal returns the fewest transfers that settle the balances: exact for up
// to ExactLimit non-zero participants whose positive balances sum within
// int64, Greedy otherwise. The balances must sum
// to zero and IDs must be unique and non-empty. Zero balances are ignored.
// Transfers are ordered largest amount first, then by From, then by To.
func Minimal(balances []Balance) ([]Transfer, error) {
	return MinimalN(balances, ExactLimit)
}

// MinimalN is Minimal with a custom exact-search limit. A limit <= 0 means
// always Greedy; a limit above MaxExactLimit is clamped to MaxExactLimit.
func MinimalN(balances []Balance, limit int) ([]Transfer, error) {
	nz, err := prepare(balances)
	if err != nil {
		return nil, err
	}
	ts := []Transfer{}
	for _, g := range groups(nz, limit) {
		ts = append(ts, greedy(g)...)
	}
	sortTransfers(ts)
	return ts, nil
}

// Greedy settles the balances by repeatedly matching the largest debtor with
// the largest creditor, ties broken by ID. It returns at most n-1 transfers,
// in the order they were chosen. Input rules are the same as Minimal's.
func Greedy(balances []Balance) ([]Transfer, error) {
	nz, err := prepare(balances)
	if err != nil {
		return nil, err
	}
	return greedy(nz), nil
}

// prepare validates the input and returns the non-zero balances sorted by ID.
func prepare(balances []Balance) ([]Balance, error) {
	var sum int64
	seen := make(map[string]bool, len(balances))
	nz := []Balance{}
	for _, b := range balances {
		if b.ID == "" {
			return nil, ErrEmptyID
		}
		if seen[b.ID] {
			return nil, ErrDuplicate
		}
		seen[b.ID] = true
		if b.Amount == minInt64 { // greedy negates debts
			return nil, ErrOverflow
		}
		var err error
		if sum, err = add(sum, b.Amount); err != nil {
			return nil, err
		}
		if b.Amount != 0 {
			nz = append(nz, b)
		}
	}
	if sum != 0 {
		return nil, ErrUnbalanced
	}
	sort.Sort(byID(nz))
	return nz, nil
}

// greedy settles non-zero, zero-sum balances (already validated).
func greedy(nz []Balance) []Transfer {
	debtors := []*Balance{}
	creditors := []*Balance{}
	for _, b := range nz {
		if b.Amount < 0 {
			debtors = append(debtors, &Balance{ID: b.ID, Amount: -b.Amount})
		} else {
			creditors = append(creditors, &Balance{ID: b.ID, Amount: b.Amount})
		}
	}
	transfers := []Transfer{}
	for {
		d := pickLargest(debtors)
		c := pickLargest(creditors)
		if d == nil || c == nil {
			// The sum is zero, so both sides run out together.
			break
		}
		amt := d.Amount
		if c.Amount < amt {
			amt = c.Amount
		}
		transfers = append(transfers, Transfer{From: d.ID, To: c.ID, Amount: amt})
		d.Amount -= amt
		c.Amount -= amt
	}
	return transfers
}

// pickLargest returns the entry with the largest remaining amount, breaking
// ties by the smallest ID. It returns nil when every amount is zero.
func pickLargest(list []*Balance) *Balance {
	var best *Balance
	for _, b := range list {
		if b.Amount == 0 {
			continue
		}
		if best == nil || b.Amount > best.Amount || (b.Amount == best.Amount && b.ID < best.ID) {
			best = b
		}
	}
	return best
}

// posSumFits reports whether the sum of the positive amounts fits in an
// int64. The balances sum to zero, so every subset sum then lies in
// [-posSum, posSum] and no subset sum can overflow.
func posSumFits(nz []Balance) bool {
	var s int64
	for _, b := range nz {
		if b.Amount <= 0 {
			continue
		}
		var err error
		if s, err = add(s, b.Amount); err != nil {
			return false
		}
	}
	return true
}

// Check returns nil if transfers, applied in order, leave every balance at
// zero. It returns ErrPlanMismatch for a non-positive amount, a self-transfer,
// an unknown ID or a non-zero end balance, ErrEmptyID or ErrDuplicate for a
// bad balance ID, and ErrOverflow on overflow. Use it to verify a plan you did
// not compute yourself.
func Check(balances []Balance, transfers []Transfer) error {
	net := make(map[string]int64, len(balances))
	for _, b := range balances {
		if b.ID == "" {
			return ErrEmptyID
		}
		if _, ok := net[b.ID]; ok {
			return ErrDuplicate
		}
		net[b.ID] = b.Amount
	}
	for _, t := range transfers {
		from, okf := net[t.From]
		to, okt := net[t.To]
		if t.Amount <= 0 || t.From == t.To || !okf || !okt {
			return ErrPlanMismatch
		}
		var err error
		if net[t.From], err = add(from, t.Amount); err != nil {
			return err
		}
		if net[t.To], err = add(to, -t.Amount); err != nil {
			return err
		}
	}
	for _, v := range net {
		if v != 0 {
			return ErrPlanMismatch
		}
	}
	return nil
}

func sortTransfers(ts []Transfer) { sort.Sort(byAmount(ts)) }

type byID []Balance

func (s byID) Len() int           { return len(s) }
func (s byID) Less(i, j int) bool { return s[i].ID < s[j].ID }
func (s byID) Swap(i, j int)      { s[i], s[j] = s[j], s[i] }

// byAmount orders transfers largest first, then by From, then by To.
type byAmount []Transfer

func (s byAmount) Len() int      { return len(s) }
func (s byAmount) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byAmount) Less(i, j int) bool {
	a, b := s[i], s[j]
	if a.Amount != b.Amount {
		return a.Amount > b.Amount
	}
	if a.From != b.From {
		return a.From < b.From
	}
	return a.To < b.To
}

// add returns a+b, or ErrOverflow if the result does not fit in an int64.
func add(a, b int64) (int64, error) {
	if (b > 0 && a > maxInt64-b) || (b < 0 && a < minInt64-b) {
		return 0, ErrOverflow
	}
	return a + b, nil
}
