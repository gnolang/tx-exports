// Package tavernpoints is the Tavern Points engine, version 2.
//
// Patrons earn points for actions (checkin, quest) under a published
// rulebook and claim them as credits 1:1 from a fixed budget.
//
// Version 2 fixes the two bugs of version 1:
//   - every claim is recorded, so a balance can't be claimed twice;
//   - actions are scored through rules.Score, the shared published
//     evaluator, so the engine can't drift from its rulebook.
package tavernpoints

import (
	"errors"

	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/rules"
)

// DefaultBudget is the credit pool patrons claim from.
const DefaultBudget int64 = 10_000

var (
	ErrAmount  = errors.New("amount must be positive")
	ErrExceeds = errors.New("amount exceeds unclaimed points")
	ErrBudget  = errors.New("budget exhausted")
)

// Account is one patron's balances.
type Account struct {
	Actor   address
	Points  int64 // earned
	Credits int64 // paid out
	Claimed int64 // points marked as claimed
}

// Engine holds all state. Methods take an explicit actor, so the same
// engine runs in a production realm and in a Stiles sandbox.
type Engine struct {
	log        []rules.ActionRecord
	accounts   []*Account
	budget     int64
	budgetLeft int64
}

// New returns an engine with the given credit budget.
func New(budget int64) *Engine {
	return &Engine{budget: budget, budgetLeft: budget}
}

// Act scores one action under rs through rules.Score and logs it.
func (e *Engine) Act(rs rules.RuleSet, actor address, kind, nonce string, h int64) error {
	a := rules.ActionRecord{Actor: actor, Kind: kind, Nonce: nonce, Height: h, RuleVersion: rs.Version}
	pts, err := rules.Score(rs, e.log, a) // delegate to the shared, published evaluator
	if err != nil {
		return err
	}
	e.record(actor, kind, nonce, h, rs.Version, pts)
	e.account(actor).Points += pts
	return nil
}

// Claim pays out amount credits against the actor's unclaimed points.
func (e *Engine) Claim(actor address, amount int64) error {
	if amount <= 0 {
		return ErrAmount
	}
	a := e.account(actor)
	remaining := a.Points - a.Claimed
	if amount > remaining {
		return ErrExceeds
	}
	if amount > e.budgetLeft {
		return ErrBudget
	}
	a.Credits += amount
	e.budgetLeft -= amount
	a.Claimed += amount // always
	return nil
}

// Ledger returns a copy of up to limit records starting at from (0-based).
func (e *Engine) Ledger(from, limit int) []rules.ActionRecord {
	if from < 0 || from >= len(e.log) || limit <= 0 {
		return nil
	}
	end := from + limit
	if end > len(e.log) {
		end = len(e.log)
	}
	out := make([]rules.ActionRecord, end-from)
	copy(out, e.log[from:end])
	return out
}

// Log returns a copy of the whole action log.
func (e *Engine) Log() []rules.ActionRecord { return e.Ledger(0, len(e.log)) }

// Accounts returns copies of every account, in first-seen order.
func (e *Engine) Accounts() []Account {
	out := make([]Account, len(e.accounts))
	for i, a := range e.accounts {
		out[i] = *a
	}
	return out
}

// Budget returns the starting budget and what is left.
func (e *Engine) Budget() (total, left int64) { return e.budget, e.budgetLeft }

func (e *Engine) record(actor address, kind, nonce string, h int64, v int, pts int64) {
	e.log = append(e.log, rules.ActionRecord{
		Seq: int64(len(e.log) + 1), Actor: actor, Kind: kind, Nonce: nonce,
		Height: h, RuleVersion: v, Points: pts,
	})
}

func (e *Engine) account(actor address) *Account {
	for _, a := range e.accounts {
		if a.Actor == actor {
			return a
		}
	}
	a := &Account{Actor: actor}
	e.accounts = append(e.accounts, a)
	return a
}
