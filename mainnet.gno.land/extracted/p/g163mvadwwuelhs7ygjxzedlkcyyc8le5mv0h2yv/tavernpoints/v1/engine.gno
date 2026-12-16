// Package tavernpoints is the Tavern Points engine, version 1.
//
// Patrons earn points for actions (checkin, quest) under a published
// rulebook and claim them as credits 1:1 from a fixed budget.
//
// THIS VERSION HAS TWO DELIBERATE BUGS, for the Stiles demo:
//   - Bug A (accounting): claiming exactly your remaining balance is never
//     recorded as claimed, so you can claim it again.
//   - Bug B (rule integrity): UniqueNonce is never checked, so a quest
//     nonce can be replayed for points.
//
// Version 2 (gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/tavernpoints/v2) fixes both.
package tavernpoints

import (
	"errors"

	"gno.land/p/nt/avl/v0"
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
	Actions int64 // accepted actions
}

// Engine holds all state. Methods take an explicit actor, so the same
// engine runs in a production realm and in a Stiles sandbox.
type Engine struct {
	chunks     [][]rules.ActionRecord
	n          int
	accounts   avl.Tree // address -> *Account
	last       avl.Tree // actor|kind -> height of the last such action
	budget     int64
	budgetLeft int64
}

// New returns an engine with the given credit budget.
func New(budget int64) *Engine {
	return &Engine{budget: budget, budgetLeft: budget}
}

// Act scores one action under rs and logs it.
func (e *Engine) Act(rs rules.RuleSet, actor address, kind, nonce string, h int64) error {
	r, ok := rs.Find(kind)
	if !ok {
		return rules.ErrUnknownKind
	}
	key := actor.String() + "|" + kind
	if v := e.last.Get(key); v != nil && r.Cooldown > 0 && h-v.(int64) < r.Cooldown {
		return rules.ErrCooldown
	}
	acc := e.account(actor)
	pts := clampCap(r.Points, acc.Points, rs.UserCap)
	// BUG B (rule integrity): r.UniqueNonce is never checked, so a quest nonce can be replayed.
	e.record(actor, kind, nonce, h, rs.Version, pts)
	e.last.Set(key, h)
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
	if amount < remaining { // BUG A: claiming the full balance is never recorded
		a.Claimed += amount
	}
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

func clampCap(pts, earned, userCap int64) int64 {
	if userCap <= 0 {
		return pts
	}
	left := userCap - earned
	if left < 0 {
		left = 0
	}
	if pts > left {
		return left
	}
	return pts
}
