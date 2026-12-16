// Package taxpolicy enforces how a creator may change their bonding tax (D10, D11):
//
//   - range 0–500 bps (0–5%);
//   - a decrease applies immediately;
//   - an increase is delayed by 24 h (announced as "pending");
//   - at most one change request per 24 h;
//   - every request and application is kept in a public history;
//   - Lock() freezes the tax forever (Q1 default (a): creator button + automatic
//     lock at graduation). Locking drops any pending increase.
//
// Time is passed in explicitly (Unix seconds) so the policy is pure and
// testable; the realm passes the block time.
package taxpolicy

import (
	"errors"

	"gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/fees/v0"
)

const (
	IncreaseDelay  = int64(24 * 60 * 60)
	ChangeCooldown = int64(24 * 60 * 60)
)

var (
	ErrLocked    = errors.New("taxpolicy: tax is locked forever")
	ErrCooldown  = errors.New("taxpolicy: only one tax change per 24h")
	ErrSame      = errors.New("taxpolicy: new tax equals current tax")
	ErrNoPending = errors.New("taxpolicy: no pending change")
	ErrTooEarly  = errors.New("taxpolicy: pending increase is not effective yet")
)

// Change is one history entry.
type Change struct {
	At        int64  // unix seconds
	Kind      string // "init" | "decrease" | "request-increase" | "apply-increase" | "lock"
	FromBps   int
	ToBps     int
	Effective int64 // when the new value applies
}

// Policy is the per-token tax state.
type Policy struct {
	bps         int
	pendingBps  int
	pendingAt   int64 // 0 = none
	lastRequest int64 // 0 = never
	locked      bool
	history     []Change
}

// New creates a policy with the launch tax.
func New(bps int, now int64) *Policy {
	if err := fees.ValidateCreatorBps(bps); err != nil {
		panic(err)
	}
	p := &Policy{bps: bps}
	p.history = append(p.history, Change{At: now, Kind: "init", FromBps: bps, ToBps: bps, Effective: now})
	return p
}

// Current returns the tax effective at time now (a due pending increase counts).
func (p *Policy) Current(now int64) int {
	if p.pendingAt != 0 && now >= p.pendingAt {
		return p.pendingBps
	}
	return p.bps
}

// Pending returns the pending increase, if any.
func (p *Policy) Pending() (bps int, effectiveAt int64, ok bool) {
	return p.pendingBps, p.pendingAt, p.pendingAt != 0
}

func (p *Policy) Locked() bool      { return p.locked }
func (p *Policy) History() []Change { return append([]Change(nil), p.history...) }

// Request asks to change the tax. Decreases apply now; increases after 24h.
func (p *Policy) Request(newBps int, now int64) error {
	if p.locked {
		return ErrLocked
	}
	if err := fees.ValidateCreatorBps(newBps); err != nil {
		return err
	}
	p.Settle(now)
	if p.lastRequest != 0 && now-p.lastRequest < ChangeCooldown {
		return ErrCooldown
	}
	oldBps := p.bps
	if newBps == oldBps && p.pendingAt == 0 {
		return ErrSame
	}
	p.lastRequest = now
	if newBps <= oldBps {
		// A decrease (or cancelling a pending increase back to <= current).
		p.pendingAt, p.pendingBps = 0, 0
		p.bps = newBps
		p.history = append(p.history, Change{At: now, Kind: "decrease", FromBps: oldBps, ToBps: newBps, Effective: now})
		return nil
	}
	p.pendingBps = newBps
	p.pendingAt = now + IncreaseDelay
	p.history = append(p.history, Change{At: now, Kind: "request-increase", FromBps: oldBps, ToBps: newBps, Effective: p.pendingAt})
	return nil
}

// Settle applies a due pending increase. Anyone may trigger it.
func (p *Policy) Settle(now int64) bool {
	if p.pendingAt == 0 || now < p.pendingAt {
		return false
	}
	from := p.bps
	p.bps = p.pendingBps
	at := p.pendingAt
	p.pendingAt, p.pendingBps = 0, 0
	p.history = append(p.history, Change{At: now, Kind: "apply-increase", FromBps: from, ToBps: p.bps, Effective: at})
	return true
}

// Apply is Settle with an error when nothing is due.
func (p *Policy) Apply(now int64) error {
	if p.pendingAt == 0 {
		return ErrNoPending
	}
	if now < p.pendingAt {
		return ErrTooEarly
	}
	p.Settle(now)
	return nil
}

// Lock freezes the tax forever at its current effective value.
func (p *Policy) Lock(now int64) {
	if p.locked {
		return
	}
	p.Settle(now)
	p.pendingAt, p.pendingBps = 0, 0
	p.locked = true
	p.history = append(p.history, Change{At: now, Kind: "lock", FromBps: p.bps, ToBps: p.bps, Effective: now})
}
