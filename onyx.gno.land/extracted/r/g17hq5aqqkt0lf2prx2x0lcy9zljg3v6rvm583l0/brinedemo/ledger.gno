package brinedemo

import "errors"

// Ledger is a tiny token ledger. It ships with a planted bug (see
// TransferBuggy) that Brine finds and shrinks in a fraction of a second.
type Ledger struct {
	bal    map[address]int
	Supply int
}

// NewLedger mints the whole supply to owner.
func NewLedger(owner address, supply int) *Ledger {
	return &Ledger{bal: map[address]int{owner: supply}, Supply: supply}
}

func (l *Ledger) BalanceOf(a address) int { return l.bal[a] }

// Total is the sum of all balances. It must always equal Supply.
func (l *Ledger) Total() int {
	t := 0
	for _, v := range l.bal {
		t += v
	}
	return t
}

func (l *Ledger) check(from address, amt int) error {
	if amt <= 0 {
		return errors.New("amount must be positive")
	}
	if l.bal[from] < amt {
		return errors.New("insufficient balance")
	}
	return nil
}

// TransferBuggy reads both balances first and writes both afterwards.
// Looks fine, except when from == to: the second write wins and amt tokens
// appear out of thin air.
func (l *Ledger) TransferBuggy(from, to address, amt int) error {
	if err := l.check(from, amt); err != nil {
		return err
	}
	fb, tb := l.bal[from], l.bal[to]
	l.bal[from] = fb - amt
	l.bal[to] = tb + amt
	return nil
}

// Transfer is the fixed version: debit, then credit, each read fresh.
func (l *Ledger) Transfer(from, to address, amt int) error {
	if err := l.check(from, amt); err != nil {
		return err
	}
	l.bal[from] -= amt
	l.bal[to] += amt
	return nil
}
