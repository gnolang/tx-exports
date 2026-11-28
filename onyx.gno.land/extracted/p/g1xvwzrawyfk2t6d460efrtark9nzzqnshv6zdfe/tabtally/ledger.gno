// Package tabtally is a small, dependency-free library for splitting shared
// expenses between a group and working out who should pay whom.
//
// It keeps an exact integer ledger (amounts are in the smallest coin unit,
// e.g. ugnot): every expense is split with no rounding dust, the sum of all
// balances is always zero, and Plan() proposes the fewest transfers that
// settle the group. It is a pure package, so any realm can import it.
package tabtally

import "errors"

// MaxMembers caps the group size so every operation stays cheap on-chain.
const MaxMembers = 16

// Errors returned by the ledger.
var (
	ErrTooFewMembers   = errors.New("a tab needs at least 2 members")
	ErrTooManyMembers  = errors.New("too many members")
	ErrDuplicateMember = errors.New("duplicate member")
	ErrNotMember       = errors.New("address is not a member of this tab")
	ErrBadAmount       = errors.New("amount must be greater than zero")
	ErrNoParticipants  = errors.New("an expense needs at least one participant")
	ErrBadWeights      = errors.New("weights must be positive and match the participants")
	ErrNotDebtor       = errors.New("payer does not owe anything")
	ErrNotCreditor     = errors.New("recipient is not owed anything")
	ErrOverpay         = errors.New("payment is larger than the debt or the credit")
	ErrSelfPayment     = errors.New("cannot pay yourself")
)

// Share is one member's part of an expense.
type Share struct {
	Member address
	Amount int64
}

// Transfer is a suggested payment that moves the group towards settled.
type Transfer struct {
	From   address
	To     address
	Amount int64
}

// Ledger tracks the net position of every member of a tab.
// A positive net means the member is owed money; a negative net means they owe.
type Ledger struct {
	members []address
	net     []int64
}

// New creates a ledger for the given members (2..MaxMembers, no duplicates).
func New(members []address) (*Ledger, error) {
	if len(members) < 2 {
		return nil, ErrTooFewMembers
	}
	if len(members) > MaxMembers {
		return nil, ErrTooManyMembers
	}
	for i := range members {
		for j := 0; j < i; j++ {
			if members[i] == members[j] {
				return nil, ErrDuplicateMember
			}
		}
	}
	l := &Ledger{members: make([]address, len(members)), net: make([]int64, len(members))}
	copy(l.members, members)
	return l, nil
}

// Members returns a copy of the member list, in join order.
func (l *Ledger) Members() []address {
	out := make([]address, len(l.members))
	copy(out, l.members)
	return out
}

// IsMember reports whether a is in the group.
func (l *Ledger) IsMember(a address) bool { return l.index(a) >= 0 }

func (l *Ledger) index(a address) int {
	for i, m := range l.members {
		if m == a {
			return i
		}
	}
	return -1
}

// Net returns a member's net position (positive = owed, negative = owes).
func (l *Ledger) Net(a address) int64 {
	i := l.index(a)
	if i < 0 {
		return 0
	}
	return l.net[i]
}

// IsSettled reports whether nobody owes anything.
func (l *Ledger) IsSettled() bool {
	for _, n := range l.net {
		if n != 0 {
			return false
		}
	}
	return true
}

// Check verifies the core invariant: all balances sum to zero.
func (l *Ledger) Check() error {
	var sum int64
	for _, n := range l.net {
		sum += n
	}
	if sum != 0 {
		return errors.New("ledger invariant broken: balances do not sum to zero")
	}
	return nil
}

// AddExpense records that payer paid amount for the listed participants.
// weights may be nil for an equal split. The shares always add up to amount
// exactly. The returned shares are what was charged to each participant.
func (l *Ledger) AddExpense(payer address, amount int64, participants []address, weights []int64) ([]Share, error) {
	if amount <= 0 {
		return nil, ErrBadAmount
	}
	if l.index(payer) < 0 {
		return nil, ErrNotMember
	}
	if len(participants) == 0 {
		return nil, ErrNoParticipants
	}
	for i, p := range participants {
		if l.index(p) < 0 {
			return nil, ErrNotMember
		}
		for j := 0; j < i; j++ {
			if participants[j] == p {
				return nil, ErrDuplicateMember
			}
		}
	}
	if weights == nil {
		weights = make([]int64, len(participants))
		for i := range weights {
			weights[i] = 1
		}
	}
	parts, err := Split(amount, weights)
	if err != nil || len(parts) != len(participants) {
		return nil, ErrBadWeights
	}
	shares := make([]Share, len(participants))
	l.net[l.index(payer)] += amount
	for i, p := range participants {
		l.net[l.index(p)] -= parts[i]
		shares[i] = Share{Member: p, Amount: parts[i]}
	}
	return shares, nil
}

// Revert undoes a previously recorded expense (same payer, amount and shares).
func (l *Ledger) Revert(payer address, amount int64, shares []Share) {
	if i := l.index(payer); i >= 0 {
		l.net[i] -= amount
	}
	for _, s := range shares {
		if i := l.index(s.Member); i >= 0 {
			l.net[i] += s.Amount
		}
	}
}

// AddPayment records that from paid to the given amount to settle up.
// It can only move balances towards zero: from must owe at least amount and
// to must be owed at least amount, so nobody can overpay.
func (l *Ledger) AddPayment(from, to address, amount int64) error {
	if amount <= 0 {
		return ErrBadAmount
	}
	if from == to {
		return ErrSelfPayment
	}
	fi, ti := l.index(from), l.index(to)
	if fi < 0 || ti < 0 {
		return ErrNotMember
	}
	if l.net[fi] >= 0 {
		return ErrNotDebtor
	}
	if l.net[ti] <= 0 {
		return ErrNotCreditor
	}
	if amount > -l.net[fi] || amount > l.net[ti] {
		return ErrOverpay
	}
	l.net[fi] += amount
	l.net[ti] -= amount
	return nil
}
