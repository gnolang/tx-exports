// Package ledger implements a deterministic, storage-deposit-friendly GRC20
// token ledger backed by gno.land/p/nt/avl/v0.
// Zero balances and zero allowances are deleted immediately to reclaim GNOT storage deposits.
package ledger

import (
	"chain"
	"errors"
	"math"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

var (
	ErrInvalidAddress        = errors.New("ledger: invalid address")
	ErrNegativeAmount        = errors.New("ledger: amount cannot be negative")
	ErrInsufficientBalance   = errors.New("ledger: insufficient balance")
	ErrInsufficientAllowance = errors.New("ledger: insufficient allowance")
	ErrOverflow              = errors.New("ledger: int64 supply/balance overflow")
)

// Ledger manages balances, allowances, and total supply for a GRC20-compatible token.
type Ledger struct {
	name        string
	symbol      string
	decimals    int
	totalSupply int64
	balances    avl.Tree // address.String() -> int64
	allowances  avl.Tree // owner.String() + ":" + spender.String() -> int64
}

// New constructs an initialized token Ledger.
func New(name, symbol string, decimals int) *Ledger {
	if decimals < 0 || decimals > 18 {
		panic("ledger: decimals must be in [0, 18]")
	}
	return &Ledger{
		name:     name,
		symbol:   symbol,
		decimals: decimals,
	}
}

func (l *Ledger) Name() string        { return l.name }
func (l *Ledger) Symbol() string      { return l.symbol }
func (l *Ledger) Decimals() int       { return l.decimals }
func (l *Ledger) TotalSupply() int64  { return l.totalSupply }
func (l *Ledger) BalanceCount() int   { return l.balances.Size() }
func (l *Ledger) AllowanceCount() int { return l.allowances.Size() }

func allowanceKey(owner, spender address) string {
	return owner.String() + ":" + spender.String()
}

// BalanceOf returns the token balance held by owner.
func (l *Ledger) BalanceOf(owner address) int64 {
	if !owner.IsValid() {
		return 0
	}
	v := l.balances.Get(owner.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

// Allowance returns the remaining spender allowance granted by owner.
func (l *Ledger) Allowance(owner, spender address) int64 {
	if !owner.IsValid() || !spender.IsValid() {
		return 0
	}
	v := l.allowances.Get(allowanceKey(owner, spender))
	if v == nil {
		return 0
	}
	return v.(int64)
}

func (l *Ledger) setBalance(addr address, amt int64) {
	if amt == 0 {
		l.balances.Remove(addr.String())
		return
	}
	l.balances.Set(addr.String(), amt)
}

func (l *Ledger) setAllowance(owner, spender address, amt int64) {
	key := allowanceKey(owner, spender)
	if amt == 0 {
		l.allowances.Remove(key)
		return
	}
	l.allowances.Set(key, amt)
}

// Transfer moves amount from `from` to `to`.
func (l *Ledger) Transfer(from, to address, amount int64) error {
	if !from.IsValid() || !to.IsValid() {
		return ErrInvalidAddress
	}
	if amount < 0 {
		return ErrNegativeAmount
	}
	if amount == 0 {
		chain.Emit("Transfer", "from", from.String(), "to", to.String(), "value", "0")
		return nil
	}
	fromBal := l.BalanceOf(from)
	if fromBal < amount {
		return ErrInsufficientBalance
	}
	if from == to {
		chain.Emit("Transfer", "from", from.String(), "to", to.String(), "value", strconv.FormatInt(amount, 10))
		return nil
	}
	toBal := l.BalanceOf(to)
	if toBal > math.MaxInt64-amount {
		return ErrOverflow
	}
	l.setBalance(from, fromBal-amount)
	l.setBalance(to, toBal+amount)
	chain.Emit("Transfer", "from", from.String(), "to", to.String(), "value", strconv.FormatInt(amount, 10))
	return nil
}

// Approve sets spender's allowance over owner's tokens.
func (l *Ledger) Approve(owner, spender address, amount int64) error {
	if !owner.IsValid() || !spender.IsValid() {
		return ErrInvalidAddress
	}
	if amount < 0 {
		return ErrNegativeAmount
	}
	l.setAllowance(owner, spender, amount)
	chain.Emit("Approval", "owner", owner.String(), "spender", spender.String(), "value", strconv.FormatInt(amount, 10))
	return nil
}

// TransferFrom spends spender's allowance to move amount from `from` to `to`.
func (l *Ledger) TransferFrom(spender, from, to address, amount int64) error {
	if !spender.IsValid() || !from.IsValid() || !to.IsValid() {
		return ErrInvalidAddress
	}
	if amount < 0 {
		return ErrNegativeAmount
	}
	var allow int64
	if spender != from {
		allow = l.Allowance(from, spender)
		if allow < amount {
			return ErrInsufficientAllowance
		}
	}
	if err := l.Transfer(from, to, amount); err != nil {
		return err
	}
	if spender != from {
		l.setAllowance(from, spender, allow-amount)
	}
	return nil
}

// Mint creates amount new tokens credited to `to`.
func (l *Ledger) Mint(to address, amount int64) error {
	if !to.IsValid() {
		return ErrInvalidAddress
	}
	if amount < 0 {
		return ErrNegativeAmount
	}
	if amount == 0 {
		return nil
	}
	if l.totalSupply > math.MaxInt64-amount {
		return ErrOverflow
	}
	bal := l.BalanceOf(to)
	if bal > math.MaxInt64-amount {
		return ErrOverflow
	}
	l.totalSupply += amount
	l.setBalance(to, bal+amount)
	chain.Emit("Mint", "to", to.String(), "value", strconv.FormatInt(amount, 10))
	chain.Emit("Transfer", "from", "", "to", to.String(), "value", strconv.FormatInt(amount, 10))
	return nil
}

// Burn destroys amount tokens held by `from`.
func (l *Ledger) Burn(from address, amount int64) error {
	if !from.IsValid() {
		return ErrInvalidAddress
	}
	if amount < 0 {
		return ErrNegativeAmount
	}
	if amount == 0 {
		return nil
	}
	bal := l.BalanceOf(from)
	if bal < amount {
		return ErrInsufficientBalance
	}
	l.totalSupply -= amount
	l.setBalance(from, bal-amount)
	chain.Emit("Burn", "from", from.String(), "value", strconv.FormatInt(amount, 10))
	chain.Emit("Transfer", "from", from.String(), "to", "", "value", strconv.FormatInt(amount, 10))
	return nil
}
