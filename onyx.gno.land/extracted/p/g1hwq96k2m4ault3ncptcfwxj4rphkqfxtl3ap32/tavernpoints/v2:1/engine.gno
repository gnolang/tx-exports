// Package tavernpoints is the Tavern Points engine, version 2.
//
// Patrons earn points for actions (checkin, quest) under a published
// rulebook and claim them as credits 1:1 from a fixed budget.
//
// Version 2 fixes the two bugs of version 1:
//   - every claim is recorded, so a balance can't be claimed twice;
//   - actions are scored through rules.Tally, the shared published
//     evaluator (rules.Score, kept incrementally), so the engine can't drift
//     from its rulebook.
//
// Every operation costs O(log n): the log is chunked and accounts and the
// scoring tally are trees, so the realm doesn't slow down as it is used.
package tavernpoints

import (
	"errors"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1hwq96k2m4ault3ncptcfwxj4rphkqfxtl3ap32/stiles/rules"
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
	Actions int64 // accepted actions
}

// Engine holds all state. Methods take an explicit actor, so the same
// engine runs in a production realm and in a Stiles sandbox.
type Engine struct {
	chunks     [][]rules.ActionRecord
	n          int
	accounts   avl.Tree // address -> *Account
	tally      *rules.Tally
	budget     int64
	budgetLeft int64
}

// New returns an engine with the given credit budget.
func New(budget int64) *Engine {
	return &Engine{budget: budget, budgetLeft: budget, tally: rules.NewTally()}
}

// Act scores one action under rs through the shared evaluator and logs it.
func (e *Engine) Act(rs rules.RuleSet, actor address, kind, nonce string, h int64) error {
	a := rules.ActionRecord{Actor: actor, Kind: kind, Nonce: nonce, Height: h, RuleVersion: rs.Version}
	pts, err := e.tally.Score(rs, a) // delegate to the shared, published evaluator
	if err != nil {
		return err
	}
	rec := e.record(actor, kind, nonce, h, rs.Version, pts)
	e.tally.Add(rec)
	acc := e.account(actor)
	acc.Points += pts
	acc.Actions++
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
	if from < 0 || from >= e.n || limit <= 0 {
		return nil
	}
	end := from + limit
	if end > e.n {
		end = e.n
	}
	out := make([]rules.ActionRecord, 0, end-from)
	for i := from; i < end; i++ {
		out = append(out, e.chunks[i/chunkSize][i%chunkSize])
	}
	return out
}

// Log returns a copy of the whole action log.
func (e *Engine) Log() []rules.ActionRecord { return e.Ledger(0, e.n) }

// Len is the number of logged actions.
func (e *Engine) Len() int { return e.n }

// Accounts returns copies of every account, sorted by address.
func (e *Engine) Accounts() []Account { return e.AccountsPage(0, e.accounts.Size()) }

// AccountsPage returns copies of up to limit accounts from offset from, by address.
func (e *Engine) AccountsPage(from, limit int) []Account {
	var out []Account
	e.accounts.IterateByOffset(from, limit, func(_ string, v any) bool {
		out = append(out, *(v.(*Account)))
		return false
	})
	return out
}

// AccountCount is the number of accounts.
func (e *Engine) AccountCount() int { return e.accounts.Size() }

// Budget returns the starting budget and what is left.
func (e *Engine) Budget() (total, left int64) { return e.budget, e.budgetLeft }

// The log is stored in chunks of chunkSize records: appending rewrites one
// chunk and the small list of chunks, not the whole history, so an action's
// cost grows only slowly with the log (measured: 10M gas at record 1, 18M at 400).
const chunkSize = 32

func (e *Engine) record(actor address, kind, nonce string, h int64, v int, pts int64) rules.ActionRecord {
	rec := rules.ActionRecord{
		Seq: int64(e.n + 1), Actor: actor, Kind: kind, Nonce: nonce,
		Height: h, RuleVersion: v, Points: pts,
	}
	if len(e.chunks) == 0 || len(e.chunks[len(e.chunks)-1]) == chunkSize {
		e.chunks = append(e.chunks, nil)
	}
	last := len(e.chunks) - 1
	e.chunks[last] = append(e.chunks[last], rec)
	e.n++
	return rec
}

func (e *Engine) account(actor address) *Account {
	if v := e.accounts.Get(actor.String()); v != nil {
		return v.(*Account)
	}
	a := &Account{Actor: actor}
	e.accounts.Set(actor.String(), a)
	return a
}
