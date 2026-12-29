// Package council keeps an M-of-N group of signers and their proposals.
//
// It holds no funds and checks no realm identity itself: the owning realm
// passes the caller it derived from cur.Previous().Address(), decides which
// keys exist, which values are allowed and how long each change must wait.
// A Council value must stay unexported inside the realm that owns it.
package council

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
)

const (
	ErrNotSigner      = "ERR_NOT_SIGNER"
	ErrBadCouncil     = "ERR_BAD_COUNCIL"
	ErrNoProposal     = "ERR_NO_PROPOSAL"
	ErrAlreadyVoted   = "ERR_ALREADY_VOTED"
	ErrProposalClosed = "ERR_PROPOSAL_CLOSED"
	ErrNotReady       = "ERR_NOT_READY"
)

// Proposal is returned by value; callers get a copy, never the stored one.
type Proposal struct {
	ID         uint64
	Key        string
	Value      uint64
	Addr       address
	Proposer   address
	CreatedAt  int64
	Approvals  []address
	Cancels    []address
	ApprovedAt int64 // height when approvals first reached the threshold; 0 before
	Done       bool
	Cancelled  bool
}

type Council struct {
	signers     []address
	threshold   int
	proposals   avl.Tree // zero-padded id -> *Proposal
	nextID      uint64
	expiryBlock int64
	reshapedAt  int64 // height of the last signer or threshold change
}

// New refuses duplicate or empty signers and a threshold below 2 or above the
// number of signers. expiryBlocks is how long a proposal stays executable.
func New(signers []address, threshold int, expiryBlocks int64) *Council {
	if expiryBlocks <= 0 {
		panic(ErrBadCouncil)
	}
	c := &Council{expiryBlock: expiryBlocks}
	c.setSigners(signers, threshold)
	return c
}

func (c *Council) setSigners(signers []address, threshold int) {
	if threshold < 2 || threshold > len(signers) {
		panic(ErrBadCouncil)
	}
	out := make([]address, 0, len(signers))
	for _, s := range signers {
		if s == "" || !s.IsValid() || contains(out, s) {
			panic(ErrBadCouncil)
		}
		out = append(out, s)
	}
	c.signers, c.threshold = out, threshold
}

func contains(list []address, a address) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}

func (c *Council) IsSigner(a address) bool { return contains(c.signers, a) }
func (c *Council) Threshold() int         { return c.threshold }
func (c *Council) Signers() []address {
	out := make([]address, len(c.signers))
	copy(out, c.signers)
	return out
}

func (c *Council) RequireSigner(a address) {
	if !c.IsSigner(a) {
		panic(ErrNotSigner)
	}
}

func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func (c *Council) get(id uint64) *Proposal {
	v := c.proposals.Get(key(id))
	if v == nil {
		panic(ErrNoProposal)
	}
	return v.(*Proposal)
}

// count returns how many entries are signers now; removed signers stop counting.
func (c *Council) count(list []address) int {
	n := 0
	for _, a := range list {
		if c.IsSigner(a) {
			n++
		}
	}
	return n
}

func (c *Council) open(p *Proposal, now int64) bool {
	return !p.Done && !p.Cancelled && now >= p.CreatedAt && now-p.CreatedAt <= c.expiryBlock
}

func (c *Council) markApproved(p *Proposal, now int64) {
	if p.ApprovedAt == 0 && c.count(p.Approvals) >= c.threshold {
		p.ApprovedAt = now
	}
}

// Propose records a proposal; the proposer's approval counts at once.
func (c *Council) Propose(who address, k string, value uint64, addr address, now int64) uint64 {
	c.RequireSigner(who)
	if now <= 0 {
		panic(ErrBadCouncil)
	}
	c.nextID++
	p := &Proposal{ID: c.nextID, Key: k, Value: value, Addr: addr, Proposer: who, CreatedAt: now, Approvals: []address{who}}
	c.markApproved(p, now)
	c.proposals.Set(key(p.ID), p)
	return p.ID
}

func (c *Council) Approve(who address, id uint64, now int64) {
	c.RequireSigner(who)
	p := c.get(id)
	if !c.open(p, now) {
		panic(ErrProposalClosed)
	}
	if contains(p.Approvals, who) {
		panic(ErrAlreadyVoted)
	}
	// If removed signers or a higher threshold broke the quorum, the wait
	// starts again when it re-forms.
	if c.count(p.Approvals) < c.threshold {
		p.ApprovedAt = 0
	}
	p.Approvals = append(p.Approvals, who)
	c.markApproved(p, now)
}

// Cancel needs as many signers as approval does, so one key alone can
// neither push a change through nor block one.
func (c *Council) Cancel(who address, id uint64, now int64) bool {
	c.RequireSigner(who)
	p := c.get(id)
	if p.Done || p.Cancelled {
		panic(ErrProposalClosed)
	}
	if contains(p.Cancels, who) {
		panic(ErrAlreadyVoted)
	}
	p.Cancels = append(p.Cancels, who)
	if c.count(p.Cancels) >= c.threshold {
		p.Cancelled = true
	}
	return p.Cancelled
}

// Take marks a proposal done and returns it, if it has enough current
// approvals and has waited delay blocks since it first reached them, and no
// more than window blocks beyond that (a matured change does not stay armed
// for weeks). The realm passes the delay it requires now, so a change
// re-checked against today's settings cannot dodge a wait it would need.
func (c *Council) Take(id uint64, now int64, delay int64, window int64) Proposal {
	p := c.get(id)
	if !c.open(p, now) {
		panic(ErrProposalClosed)
	}
	// A change to the signers or threshold restarts every pending wait, so a
	// quorum that re-forms through a reshuffle still gives the full notice.
	start := p.ApprovedAt
	if c.reshapedAt > start && delay > 0 {
		start = c.reshapedAt
	}
	if c.count(p.Approvals) < c.threshold || p.ApprovedAt == 0 || delay < 0 || now-start < delay {
		panic(ErrNotReady)
	}
	if window >= 0 && now-start-delay > window {
		panic(ErrProposalClosed)
	}
	p.Done = true
	return snapshot(p)
}

// snapshot copies the slices too, so a returned Proposal shares no storage.
func snapshot(p *Proposal) Proposal {
	out := *p
	out.Approvals = append([]address{}, p.Approvals...)
	out.Cancels = append([]address{}, p.Cancels...)
	return out
}

func (c *Council) Get(id uint64) (Proposal, bool) {
	v := c.proposals.Get(key(id))
	if v == nil {
		return Proposal{}, false
	}
	return snapshot(v.(*Proposal)), true
}

func (c *Council) Count() uint64 { return c.nextID }

// AddSigner, RemoveSigner and SetThreshold are for the owning realm to call
// after a proposal for them has been taken.
func (c *Council) AddSigner(a address, now int64) {
	next := append(c.Signers(), a)
	c.setSigners(next, c.threshold)
	c.reshapedAt = now
}

func (c *Council) RemoveSigner(a address, now int64) {
	next := make([]address, 0, len(c.signers))
	for _, s := range c.signers {
		if s != a {
			next = append(next, s)
		}
	}
	if len(next) == len(c.signers) {
		panic(ErrBadCouncil)
	}
	c.setSigners(next, c.threshold)
	c.reshapedAt = now
}

func (c *Council) SetThreshold(n int, now int64) {
	c.setSigners(c.Signers(), n)
	c.reshapedAt = now
}
