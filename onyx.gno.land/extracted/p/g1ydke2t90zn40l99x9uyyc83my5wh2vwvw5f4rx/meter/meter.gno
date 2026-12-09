// Package meter is a reusable prepaid metering ledger: balances, per-agent
// allowances (per-call and daily caps), replay-safe charges, provider
// earnings and an optional protocol fee. It holds no coins itself; the
// calling realm moves real funds and mirrors them here.
package meter

import (
	"errors"

	"gno.land/p/nt/avl/v0"
)

const (
	// BpsDenom is the denominator for fee basis points (10_000 = 100%).
	BpsDenom int64 = 10_000
	// SecondsPerDay is used for the daily cap window.
	SecondsPerDay int64 = 86_400
	// MaxCallIDLen bounds replay-key size (state bloat protection).
	MaxCallIDLen = 96
)

var (
	ErrBadAmount     = errors.New("meter: amount must be > 0")
	ErrInsufficient  = errors.New("meter: insufficient balance")
	ErrNotAuthorized = errors.New("meter: agent not authorized")
	ErrExceedsCall   = errors.New("meter: amount exceeds max per call")
	ErrExceedsDaily  = errors.New("meter: amount exceeds daily cap")
	ErrReplay        = errors.New("meter: callID already used")
	ErrBadCallID     = errors.New("meter: invalid callID")
	ErrBadFee        = errors.New("meter: fee bps out of range")
	ErrOverflow      = errors.New("meter: overflow")
	ErrSelfCharge    = errors.New("meter: owner cannot be provider")
)

// Account tracks one address. For providers, Balance is claimable earnings.
type Account struct {
	Balance int64
	Spent   int64 // total paid out as a consumer
	Earned  int64 // total received as a provider (net of fee)
	Calls   int64 // paid calls made as a consumer
	Served  int64 // paid calls served as a provider
}

// Allowance limits what one agent may spend for one owner.
type Allowance struct {
	MaxPerCall int64
	DailyCap   int64
	SpentToday int64
	Day        int64 // unix day of SpentToday
}

// Receipt is the on-ledger proof of a paid call (used for 402 verification).
type Receipt struct {
	CallID   string
	Owner    address
	Agent    address
	Provider address
	Amount   int64 // gross amount charged
	Fee      int64
	Time     int64
}

// Ledger is the metering state. Create with New.
type Ledger struct {
	accounts   *avl.Tree // address -> *Account
	allowances *avl.Tree // owner|agent -> *Allowance
	receipts   *avl.Tree // callID -> *Receipt
	feeBps     int64
	feePool    int64

	totalDeposited int64
	totalWithdrawn int64
}

// New returns an empty ledger with feeBps protocol fee (0..BpsDenom).
func New(feeBps int64) (*Ledger, error) {
	if feeBps < 0 || feeBps > BpsDenom {
		return nil, ErrBadFee
	}
	return &Ledger{
		accounts:   avl.NewTree(),
		allowances: avl.NewTree(),
		receipts:   avl.NewTree(),
		feeBps:     feeBps,
	}, nil
}

func (l *Ledger) acct(a address) *Account {
	if v := l.accounts.Get(string(a)); v != nil {
		return v.(*Account)
	}
	acc := &Account{}
	l.accounts.Set(string(a), acc)
	return acc
}

// Account returns a copy of the account (zero value if unknown).
func (l *Ledger) Account(a address) Account {
	if v := l.accounts.Get(string(a)); v != nil {
		return *v.(*Account)
	}
	return Account{}
}

// Balance returns the balance of a.
func (l *Ledger) Balance(a address) int64 { return l.Account(a).Balance }

func akey(owner, agent address) string { return string(owner) + "|" + string(agent) }

// Allowance returns a copy of the allowance, ok=false if none.
func (l *Ledger) Allowance(owner, agent address) (Allowance, bool) {
	if v := l.allowances.Get(akey(owner, agent)); v != nil {
		return *v.(*Allowance), true
	}
	return Allowance{}, false
}

// Receipt returns the receipt for callID, ok=false if unpaid.
func (l *Ledger) Receipt(callID string) (Receipt, bool) {
	if v := l.receipts.Get(callID); v != nil {
		return *v.(*Receipt), true
	}
	return Receipt{}, false
}

// IsPaid reports whether callID was paid to provider for at least minAmount
// (gross). This is the trustless check a provider API runs on-chain.
func (l *Ledger) IsPaid(callID string, provider address, minAmount int64) bool {
	r, ok := l.Receipt(callID)
	return ok && r.Provider == provider && r.Amount >= minAmount
}

// FeeBps returns the protocol fee in basis points.
func (l *Ledger) FeeBps() int64 { return l.feeBps }

// FeePool returns accumulated, unclaimed protocol fees.
func (l *Ledger) FeePool() int64 { return l.feePool }

// Deposit credits addr. The caller must have received real funds.
func (l *Ledger) Deposit(addr address, amt int64) error {
	if amt <= 0 {
		return ErrBadAmount
	}
	acc := l.acct(addr)
	if acc.Balance > (1<<62)-amt || l.totalDeposited > (1<<62)-amt {
		return ErrOverflow
	}
	acc.Balance += amt
	l.totalDeposited += amt
	return nil
}

// Withdraw debits addr. The caller must then send real funds.
func (l *Ledger) Withdraw(addr address, amt int64) error {
	if amt <= 0 {
		return ErrBadAmount
	}
	acc := l.acct(addr)
	if acc.Balance < amt {
		return ErrInsufficient
	}
	acc.Balance -= amt
	l.totalWithdrawn += amt
	return nil
}

// ClaimFees withdraws the whole fee pool and returns the amount.
func (l *Ledger) ClaimFees() int64 {
	n := l.feePool
	l.feePool = 0
	l.totalWithdrawn += n
	return n
}

// Authorize sets (or replaces) the allowance of agent for owner.
func (l *Ledger) Authorize(owner, agent address, maxPerCall, dailyCap int64) error {
	if maxPerCall <= 0 || dailyCap <= 0 || maxPerCall > dailyCap {
		return ErrBadAmount
	}
	l.allowances.Set(akey(owner, agent), &Allowance{MaxPerCall: maxPerCall, DailyCap: dailyCap})
	return nil
}

// Revoke removes the allowance. Returns false if none existed.
func (l *Ledger) Revoke(owner, agent address) bool {
	_, removed := l.allowances.Remove(akey(owner, agent))
	return removed
}

// Charge moves amt from owner to provider on behalf of agent. now is a unix
// timestamp (seconds). An owner may charge for themselves (agent == owner)
// without an allowance. callID must be unique forever (replay protection).
func (l *Ledger) Charge(owner, agent, provider address, amt int64, callID string, now int64) (Receipt, error) {
	if amt <= 0 {
		return Receipt{}, ErrBadAmount
	}
	if len(callID) == 0 || len(callID) > MaxCallIDLen {
		return Receipt{}, ErrBadCallID
	}
	if owner == provider {
		return Receipt{}, ErrSelfCharge
	}
	if l.receipts.Has(callID) {
		return Receipt{}, ErrReplay
	}

	var al *Allowance
	if agent != owner {
		v := l.allowances.Get(akey(owner, agent))
		if v == nil {
			return Receipt{}, ErrNotAuthorized
		}
		al = v.(*Allowance)
		if amt > al.MaxPerCall {
			return Receipt{}, ErrExceedsCall
		}
		day := now / SecondsPerDay
		spent := al.SpentToday
		if al.Day != day {
			spent = 0
		}
		if spent+amt > al.DailyCap {
			return Receipt{}, ErrExceedsDaily
		}
	}

	oacc := l.acct(owner)
	if oacc.Balance < amt {
		return Receipt{}, ErrInsufficient
	}

	fee := amt * l.feeBps / BpsDenom
	net := amt - fee

	// All checks passed: mutate.
	if al != nil {
		day := now / SecondsPerDay
		if al.Day != day {
			al.Day, al.SpentToday = day, 0
		}
		al.SpentToday += amt
	}
	oacc.Balance -= amt
	oacc.Spent += amt
	oacc.Calls++
	pacc := l.acct(provider)
	pacc.Balance += net
	pacc.Earned += net
	pacc.Served++
	l.feePool += fee

	r := &Receipt{CallID: callID, Owner: owner, Agent: agent, Provider: provider, Amount: amt, Fee: fee, Time: now}
	l.receipts.Set(callID, r)
	return *r, nil
}

// Accounts iterates all accounts in key order; stop by returning true.
func (l *Ledger) Accounts(cb func(a address, acc Account) bool) {
	l.accounts.Iterate("", "", func(k string, v any) bool {
		return cb(address(k), *v.(*Account))
	})
}

// Totals returns lifetime deposited and withdrawn amounts.
func (l *Ledger) Totals() (deposited, withdrawn int64) {
	return l.totalDeposited, l.totalWithdrawn
}

// CheckInvariant verifies: sum(balances) + feePool == deposited - withdrawn
// and that no balance is negative.
func (l *Ledger) CheckInvariant() bool {
	var sum int64
	ok := true
	l.accounts.Iterate("", "", func(_ string, v any) bool {
		b := v.(*Account).Balance
		if b < 0 {
			ok = false
			return true
		}
		sum += b
		return false
	})
	return ok && sum+l.feePool == l.totalDeposited-l.totalWithdrawn
}
