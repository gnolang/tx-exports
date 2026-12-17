// Package ledger is example code for Gage: a minimal token ledger.
package ledger

import "errors"

// MaxSupply bounds the total supply so that balances cannot overflow.
const MaxSupply int64 = 1_000_000_000_000_000

// Ledger holds balances by account name.
type Ledger struct {
	balances map[string]int64
	supply   int64
}

func New() *Ledger { return &Ledger{balances: map[string]int64{}} }

// Mint creates amount new tokens for account.
func (l *Ledger) Mint(account string, amount int64) error {
	if amount <= 0 {
		return errors.New("amount must be positive")
	}
	if amount > MaxSupply-l.supply {
		return errors.New("supply cap exceeded")
	}
	l.balances[account] += amount
	l.supply += amount
	return nil
}

// Transfer moves amount from one account to another.
func (l *Ledger) Transfer(from, to string, amount int64) error {
	if amount <= 0 {
		return errors.New("amount must be positive")
	}
	if l.balances[from] < amount {
		return errors.New("insufficient balance")
	}
	l.balances[from] -= amount
	l.balances[to] += amount
	return nil
}

func (l *Ledger) BalanceOf(account string) int64 { return l.balances[account] }
func (l *Ledger) TotalSupply() int64             { return l.supply }

// Sum adds up every balance. It should always equal TotalSupply.
func (l *Ledger) Sum() int64 {
	var s int64
	for _, b := range l.balances {
		s += b
	}
	return s
}
