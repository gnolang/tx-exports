// Package shares accounts for non-transferable complete sets without holding coins.
package shares

import "gno.land/p/nt/avl/v0"

const (
	Yes = 0
	No  = 1

	Unresolved = 0
	ResYes     = 1
	ResNo      = 2
	ResInvalid = 3

	MaxSets int64 = 1_000_000_000_000
)

type Ledger struct {
	balances avl.Tree
	holders  []address
	sets     int64
	held     [2]int64
	result   int
}

func NewLedger() *Ledger { return &Ledger{} }

func (l *Ledger) Sets() int64 { return l.sets }

func (l *Ledger) MintSets(n int64) {
	if l.result != Unresolved || n < 0 || n > MaxSets-l.sets {
		panic("invalid mint")
	}
	l.sets += n
}

func (l *Ledger) BurnSets(n int64) {
	if l.result != Unresolved || n < 0 || n > l.sets ||
		l.held[Yes] > l.sets-n || l.held[No] > l.sets-n {
		panic("invalid burn")
	}
	l.sets -= n
}

func (l *Ledger) balance(a address) [2]int64 {
	value := l.balances.Get(string(a))
	if value == nil {
		return [2]int64{}
	}
	return value.([2]int64)
}

func (l *Ledger) Balance(a address) (int64, int64) {
	balance := l.balance(a)
	return balance[Yes], balance[No]
}

func (l *Ledger) EverHeld(a address) bool {
	return l.balances.Has(string(a))
}

func (l *Ledger) Holders() []address {
	return append([]address{}, l.holders...)
}

func (l *Ledger) HoldersCount() int { return len(l.holders) }

func (l *Ledger) Credit(a address, side int, n int64) {
	if l.result != Unresolved || a == "" || (side != Yes && side != No) || n < 0 || n > l.sets-l.held[side] {
		panic("invalid share credit")
	}
	if n == 0 {
		return
	}
	if !l.EverHeld(a) {
		l.holders = append(l.holders, a)
	}
	balance := l.balance(a)
	balance[side] += n
	l.balances.Set(string(a), balance)
	l.held[side] += n
}

func (l *Ledger) Debit(a address, side int, n int64) {
	if l.result != Unresolved || (side != Yes && side != No) || n < 0 {
		panic("invalid share debit")
	}
	balance := l.balance(a)
	if n > balance[side] {
		panic("insufficient shares")
	}
	if n == 0 {
		return
	}
	balance[side] -= n
	l.balances.Set(string(a), balance)
	l.held[side] -= n
}

func (l *Ledger) Conserved(poolX, poolY int64) bool {
	return poolX >= 0 && poolY >= 0 && poolX == l.sets-l.held[Yes] && poolY == l.sets-l.held[No]
}

func (l *Ledger) Resolve(result int) {
	if l.result != Unresolved || result < ResYes || result > ResInvalid {
		panic("invalid resolution")
	}
	l.result = result
}

func (l *Ledger) Payout(a address) int64 {
	if l.result == Unresolved {
		panic("market unresolved")
	}
	yes, no := l.Balance(a)
	if yes == 0 && no == 0 {
		return 0
	}
	l.balances.Set(string(a), [2]int64{})
	l.held[Yes] -= yes
	l.held[No] -= no
	switch l.result {
	case ResYes:
		return yes
	case ResNo:
		return no
	default:
		return (yes + no) / 2
	}
}
