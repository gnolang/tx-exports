// Package escrow is the escrow invariant pack (FR-D-03):
//
//   - escrow-locked: funds held cover the sum of open escrows;
//   - escrow-release-once: a released escrow is never released again;
//   - escrow-payout: a payout never exceeds its deposit.
//
// The realm reports escrow events with Open and Release; the pack checks
// them after the call, so a bad release reverts the whole transaction.
package escrow

import (
	"gno.land/p/g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e/antibody"
	"gno.land/p/nt/avl/v0"
)

type entry struct {
	deposit  int64
	released bool
}

// Pack tracks open escrows and violations seen during the current call.
type Pack struct {
	held     func() int64
	escrows  *avl.Tree // id -> *entry
	open     int64
	doubleID string
	overpaid string
}

// Register adds the pack's invariants to s. held reads the funds the realm
// actually holds (its banker balance).
func Register(s *antibody.Shield, held func() int64) *Pack {
	if held == nil {
		panic("escrow pack: held is required")
	}
	p := &Pack{held: held, escrows: avl.NewTree()}
	s.Invariant("escrow-release-once", func() bool {
		ok := p.doubleID == ""
		p.doubleID = ""
		return ok
	})
	s.Invariant("escrow-payout", func() bool {
		ok := p.overpaid == ""
		p.overpaid = ""
		return ok
	})
	// Event rules first: they name the precise fault when both fail.
	s.Invariant("escrow-locked", func() bool { return p.held() >= p.open })
	return p
}

// Open records a new escrow of deposit.
func (p *Pack) Open(id string, deposit int64) {
	if p.escrows.Has(id) {
		panic("escrow pack: duplicate escrow id " + id)
	}
	p.escrows.Set(id, &entry{deposit: deposit})
	p.open += deposit
}

// Release records a payout from escrow id. Violations are not panics here:
// they fail the matching invariant after the call, with its rule ID.
func (p *Pack) Release(id string, payout int64) {
	v := p.escrows.Get(id)
	if v == nil {
		p.doubleID = id
		return
	}
	e := v.(*entry)
	if e.released {
		p.doubleID = id
		return
	}
	if payout > e.deposit {
		p.overpaid = id
	}
	e.released = true
	p.open -= e.deposit
}

// OpenTotal returns the sum of open escrows.
func (p *Pack) OpenTotal() int64 { return p.open }
