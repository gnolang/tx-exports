// Package hearthacct is the pure accounting core of Hearth: principal and
// yield are separate ledgers, yield is shared with a reward-per-share
// accumulator, and payouts are planned without ever touching principal
// unless the order explicitly allows capital. No chain calls live here.
package hearthacct

import "errors"

// Scale is the fixed-point scale of the per-share accumulator.
const Scale uint64 = 1_000_000_000

var (
	ErrNegative = errors.New("negative amount")
	ErrFunds    = errors.New("insufficient balance")
	ErrOverflow = errors.New("overflow")
)

// mulDiv returns floor(a*b/c) using a 128-bit intermediate. It uses no
// standard-library maths so it behaves identically in Gno and in Go.
func mulDiv(a, b, c uint64) (uint64, error) {
	if c == 0 {
		return 0, ErrOverflow
	}
	const m32 = 0xffffffff
	a0, a1 := a&m32, a>>32
	b0, b1 := b&m32, b>>32
	p00, p01, p10, p11 := a0*b0, a0*b1, a1*b0, a1*b1
	mid := (p00 >> 32) + (p01 & m32) + (p10 & m32)
	lo := (p00 & m32) | (mid << 32)
	hi := p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32)
	if hi >= c {
		return 0, ErrOverflow
	}
	// long division of the 128-bit value (hi, lo) by c, with hi < c
	var q uint64
	r := hi
	for i := 63; i >= 0; i-- {
		carry := r >> 63
		r = (r << 1) | ((lo >> uint(i)) & 1)
		q <<= 1
		if carry == 1 || r >= c {
			r -= c
			q |= 1
		}
	}
	return q, nil
}

// Pool is the global state: total stake and the per-token accumulators.
type Pool struct {
	TotalStaked int64
	Acc         map[string]uint64 // yield per staked unit, scaled by Scale
	TotalYield  map[string]int64  // everything ever added, per token
	Unallocated map[string]int64  // yield that arrived while nobody was staked
}

func NewPool() *Pool {
	return &Pool{
		Acc:         map[string]uint64{},
		TotalYield:  map[string]int64{},
		Unallocated: map[string]int64{},
	}
}

// Owner holds one depositor's ledgers.
type Owner struct {
	Staked   int64             // principal that earns
	Reserve  int64             // liquid principal, does not earn
	Debt     map[string]uint64 // accumulator checkpoint per token
	Credited map[string]int64  // claimable yield per token
}

func NewOwner() *Owner {
	return &Owner{Debt: map[string]uint64{}, Credited: map[string]int64{}}
}

// AddYield records newly harvested yield. With no stakers it is held
// unallocated, never lost and never handed to a later joiner.
func (p *Pool) AddYield(token string, amount int64) error {
	if amount < 0 {
		return ErrNegative
	}
	if amount == 0 {
		return nil
	}
	p.TotalYield[token] += amount
	if p.TotalStaked == 0 {
		p.Unallocated[token] += amount
		return nil
	}
	inc, err := mulDiv(uint64(amount), Scale, uint64(p.TotalStaked))
	if err != nil {
		return err
	}
	p.Acc[token] += inc
	return nil
}

// Settle credits the owner with yield earned since their checkpoint.
func (p *Pool) Settle(o *Owner, token string) error {
	acc := p.Acc[token]
	debt := o.Debt[token]
	if acc > debt && o.Staked > 0 {
		pending, err := mulDiv(uint64(o.Staked), acc-debt, Scale)
		if err != nil {
			return err
		}
		o.Credited[token] += int64(pending)
	}
	o.Debt[token] = acc
	return nil
}

func (p *Pool) settleAll(o *Owner) error {
	for t := range p.Acc {
		if err := p.Settle(o, t); err != nil {
			return err
		}
	}
	return nil
}

// Stake moves amount from the owner's reserve into earning stake.
func (p *Pool) Stake(o *Owner, amount int64) error {
	if amount < 0 {
		return ErrNegative
	}
	if amount > o.Reserve {
		return ErrFunds
	}
	if err := p.settleAll(o); err != nil {
		return err
	}
	o.Reserve -= amount
	o.Staked += amount
	p.TotalStaked += amount
	return nil
}

// Unstake removes amount from earning stake (it stops earning at once).
func (p *Pool) Unstake(o *Owner, amount int64) error {
	if amount < 0 {
		return ErrNegative
	}
	if amount > o.Staked {
		return ErrFunds
	}
	if err := p.settleAll(o); err != nil {
		return err
	}
	o.Staked -= amount
	p.TotalStaked -= amount
	return nil
}

// Spend takes amount of already-credited yield out of the owner's ledger.
func (o *Owner) Spend(token string, amount int64) error {
	if amount < 0 {
		return ErrNegative
	}
	if amount > o.Credited[token] {
		return ErrFunds
	}
	o.Credited[token] -= amount
	return nil
}

// Funding says where a payout may draw money from.
type Funding int

const (
	YieldOnly Funding = iota
	YieldThenCapital
)

// Reasons a payout is short.
const (
	ReasonNone              = ""
	ReasonInsufficientYield = "INSUFFICIENT_YIELD"
	ReasonCapitalNotAllowed = "CAPITAL_NOT_ALLOWED"
	ReasonCapitalCap        = "CAPITAL_CAP_REACHED"
	ReasonReserveEmpty      = "RESERVE_EMPTY"
)

// Plan is the outcome of one payout decision: how much to pay from each
// source and what is still owed. Pure function, no state changed.
type Plan struct {
	FromYield   int64
	FromCapital int64
	Arrears     int64 // still owed after this payment
	Reason      string
}

// PlanPayout decides a payout of owed (including past arrears).
// yieldAvail is the owner's credited yield in the payout token.
// capital applies only to payouts in the principal token.
func PlanPayout(owed, yieldAvail int64, f Funding, capCap, reserveAvail, reserveFloor int64) Plan {
	if owed <= 0 {
		return Plan{}
	}
	var pl Plan
	if yieldAvail < 0 {
		yieldAvail = 0
	}
	pl.FromYield = min64(owed, yieldAvail)
	short := owed - pl.FromYield
	if short == 0 {
		return pl
	}
	if f != YieldThenCapital {
		pl.Arrears, pl.Reason = short, ReasonInsufficientYield
		return pl
	}
	usable := reserveAvail - reserveFloor
	if usable <= 0 {
		pl.Arrears, pl.Reason = short, ReasonReserveEmpty
		return pl
	}
	draw := min64(short, min64(capCap, usable))
	if draw < 0 {
		draw = 0
	}
	pl.FromCapital = draw
	pl.Arrears = short - draw
	if pl.Arrears > 0 {
		if draw == capCap {
			pl.Reason = ReasonCapitalCap
		} else {
			pl.Reason = ReasonReserveEmpty
		}
	}
	return pl
}

// DueAt reports whether a payout with the given next-due time is due.
func DueAt(nextDue, now int64) bool { return now >= nextDue }

// NextDue advances a due time by whole periods past now, so a long-offline
// keeper never triggers a burst of back payments.
func NextDue(nextDue, period, now int64) int64 {
	if period <= 0 {
		return nextDue
	}
	if now < nextDue {
		return nextDue
	}
	steps := (now-nextDue)/period + 1
	return nextDue + steps*period
}

// PercentOfYield returns bps/10000 of newly accrued yield.
func PercentOfYield(newYield, bps int64) (int64, error) {
	if newYield < 0 || bps < 0 || bps > 10000 {
		return 0, ErrNegative
	}
	v, err := mulDiv(uint64(newYield), uint64(bps), 10000)
	return int64(v), err
}

func min64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}
