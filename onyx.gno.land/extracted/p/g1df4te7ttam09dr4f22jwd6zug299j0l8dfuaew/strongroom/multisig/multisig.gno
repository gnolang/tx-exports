// Package multisig is the policy engine behind Strongroom: k-of-n owners,
// proposals, approvals, a timelock and a rolling spend allowance.
//
// It never touches coins. The host realm decides what an executed proposal
// does (send GNOT, unlock an admin action, ...); this package only decides
// whether and when it may happen. That makes it embeddable: any realm can
// keep a *Safe in a package-level var and gate its own privileged code on
// it, without depending on the Strongroom realm at all.
//
// Time is always passed in (unix seconds) so every rule is deterministic
// and testable; hosts pass time.Now().Unix().
package multisig

import (
	"errors"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

const (
	MaxOwners  = 20
	MaxMemoLen = 280
)

type Kind int

const (
	KindTransfer     Kind = iota // send Amount ugnot to To
	KindAddOwner                 // add To as an owner
	KindRemoveOwner              // remove To from the owners
	KindSetThreshold             // set threshold to Value
	KindSetDelay                 // set the timelock to Value seconds
	KindSetAllowance             // set allowance to Amount ugnot per Value seconds
	KindAction                   // authorize realm Target to run Action(Arg)
)

var kindNames = []string{"transfer", "add-owner", "remove-owner", "set-threshold", "set-delay", "set-allowance", "action"}

func (k Kind) String() string {
	if int(k) < 0 || int(k) >= len(kindNames) {
		return "unknown"
	}
	return kindNames[int(k)]
}

type Status int

const (
	StatusPending Status = iota
	StatusExecuted
	StatusRejected
	StatusCancelled
)

var statusNames = []string{"pending", "executed", "rejected", "cancelled"}

// int(): the gno VM (v1.8.1) crashes when a slice is indexed by a named int type.
func (s Status) String() string { return statusNames[int(s)] }

var (
	ErrNotOwner         = errors.New("multisig: caller is not an owner")
	ErrNotFound         = errors.New("multisig: proposal not found")
	ErrNotPending       = errors.New("multisig: proposal is not pending")
	ErrAlreadyVoted     = errors.New("multisig: already voted")
	ErrNotApproved      = errors.New("multisig: not enough approvals")
	ErrTimelocked       = errors.New("multisig: timelock has not elapsed")
	ErrBadThreshold     = errors.New("multisig: threshold must be between 1 and the number of owners")
	ErrBadOwner         = errors.New("multisig: invalid owner address")
	ErrDuplicateOwner   = errors.New("multisig: duplicate owner")
	ErrTooManyOwners    = errors.New("multisig: too many owners")
	ErrBadAmount        = errors.New("multisig: amount must be positive")
	ErrBadValue         = errors.New("multisig: value out of range")
	ErrMemoTooLong      = errors.New("multisig: memo too long")
	ErrWrongKind        = errors.New("multisig: wrong proposal kind")
	ErrWrongTarget      = errors.New("multisig: proposal is for a different target or action")
	ErrNotProposer      = errors.New("multisig: only the proposer can cancel")
	ErrBadTarget        = errors.New("multisig: target and action are required")
	ErrLastOwner        = errors.New("multisig: removing this owner would break the threshold")
	ErrAlreadyAnOwner   = errors.New("multisig: already an owner")
	ErrExecutedByTarget = errors.New("multisig: action proposals are executed by their target realm")
)

type Proposal struct {
	ID       uint64
	Kind     Kind
	Proposer address
	Memo     string

	To     address // transfer recipient or owner being added/removed
	Amount int64   // ugnot (transfer, allowance)
	Value  int64   // threshold, delay seconds or allowance period seconds
	Target string  // realm path allowed to consume an action proposal
	Action string  // action name the target must present
	Arg    string  // free-form argument handed to the target

	Approvals  []address
	Rejects    []address
	Created    int64
	ApprovedAt int64 // when the threshold was (last) met; 0 while below it
	Fast       bool  // set on execution if it was paid from the allowance
	Status     Status
	Done       int64 // execution / close time
}

type Safe struct {
	owners    []address
	threshold int
	delay     int64 // seconds a non-fast proposal waits after reaching threshold

	allowance   int64 // ugnot spendable per period without the timelock; 0 = off
	period      int64 // seconds
	periodStart int64
	spent       int64

	proposals avl.Tree // zero-padded id -> *Proposal
	nextID    uint64
}

func New(owners []address, threshold int, delay int64) (*Safe, error) {
	s := &Safe{}
	for _, o := range owners {
		if err := s.addOwner(o); err != nil {
			return nil, err
		}
	}
	if threshold < 1 || threshold > len(s.owners) {
		return nil, ErrBadThreshold
	}
	if delay < 0 {
		return nil, ErrBadValue
	}
	s.threshold = threshold
	s.delay = delay
	return s, nil
}

// ---- reads ----

func (s *Safe) Owners() []address {
	out := make([]address, len(s.owners))
	copy(out, s.owners)
	return out
}
func (s *Safe) Threshold() int            { return s.threshold }
func (s *Safe) Delay() int64              { return s.delay }
func (s *Safe) Allowance() (int64, int64) { return s.allowance, s.period }
func (s *Safe) ProposalCount() uint64     { return s.nextID }

func (s *Safe) IsOwner(a address) bool { return indexOf(s.owners, a) >= 0 }

// Remaining is the allowance still spendable at time now.
func (s *Safe) Remaining(now int64) int64 {
	if s.allowance == 0 {
		return 0
	}
	if now >= s.periodStart+s.period {
		return s.allowance
	}
	return s.allowance - s.spent
}

func (s *Safe) Proposal(id uint64) (*Proposal, bool) {
	v := s.proposals.Get(key(id))
	ok := v != nil
	if !ok {
		return nil, false
	}
	return v.(*Proposal), true
}

// Proposals iterates newest first; stop by returning true.
func (s *Safe) Proposals(fn func(p *Proposal) bool) {
	s.proposals.ReverseIterate("", "", func(_ string, v any) bool { return fn(v.(*Proposal)) })
}

// ApprovalCount counts approvals from current owners only, so removing an
// owner instantly voids their pending votes.
func (s *Safe) ApprovalCount(p *Proposal) int { return s.countOwners(p.Approvals) }

// ---- proposing ----

func (s *Safe) ProposeTransfer(caller, to address, amount int64, memo string, now int64) (*Proposal, error) {
	if !to.IsValid() {
		return nil, ErrBadOwner
	}
	if amount <= 0 {
		return nil, ErrBadAmount
	}
	return s.propose(caller, &Proposal{Kind: KindTransfer, To: to, Amount: amount}, memo, now)
}

func (s *Safe) ProposeAddOwner(caller, owner address, memo string, now int64) (*Proposal, error) {
	if !owner.IsValid() {
		return nil, ErrBadOwner
	}
	if s.IsOwner(owner) {
		return nil, ErrAlreadyAnOwner
	}
	return s.propose(caller, &Proposal{Kind: KindAddOwner, To: owner}, memo, now)
}

func (s *Safe) ProposeRemoveOwner(caller, owner address, memo string, now int64) (*Proposal, error) {
	if !s.IsOwner(owner) {
		return nil, ErrBadOwner
	}
	return s.propose(caller, &Proposal{Kind: KindRemoveOwner, To: owner}, memo, now)
}

func (s *Safe) ProposeThreshold(caller address, threshold int64, memo string, now int64) (*Proposal, error) {
	if threshold < 1 || threshold > MaxOwners {
		return nil, ErrBadThreshold
	}
	return s.propose(caller, &Proposal{Kind: KindSetThreshold, Value: threshold}, memo, now)
}

func (s *Safe) ProposeDelay(caller address, seconds int64, memo string, now int64) (*Proposal, error) {
	if seconds < 0 || seconds > 365*24*3600 {
		return nil, ErrBadValue
	}
	return s.propose(caller, &Proposal{Kind: KindSetDelay, Value: seconds}, memo, now)
}

// ProposeAllowance sets a rolling allowance: up to amount ugnot per period
// seconds may be transferred without waiting for the timelock. amount 0
// turns the fast path off.
func (s *Safe) ProposeAllowance(caller address, amount, period int64, memo string, now int64) (*Proposal, error) {
	if amount < 0 || (amount > 0 && period <= 0) {
		return nil, ErrBadValue
	}
	return s.propose(caller, &Proposal{Kind: KindSetAllowance, Amount: amount, Value: period}, memo, now)
}

// ProposeAction authorizes the realm at target to perform action(arg) once,
// after approval and the timelock. The target realm redeems it by calling
// the host's consume entry point; see ConsumeAction.
func (s *Safe) ProposeAction(caller address, target, action, arg, memo string, now int64) (*Proposal, error) {
	if target == "" || action == "" || len(target) > 256 || len(action) > 64 || len(arg) > MaxMemoLen {
		return nil, ErrBadTarget
	}
	return s.propose(caller, &Proposal{Kind: KindAction, Target: target, Action: action, Arg: arg}, memo, now)
}

func (s *Safe) propose(caller address, p *Proposal, memo string, now int64) (*Proposal, error) {
	if !s.IsOwner(caller) {
		return nil, ErrNotOwner
	}
	if len(memo) > MaxMemoLen {
		return nil, ErrMemoTooLong
	}
	s.nextID++
	p.ID = s.nextID
	p.Proposer = caller
	p.Memo = memo
	p.Created = now
	p.Status = StatusPending
	s.proposals.Set(key(p.ID), p)
	// Proposing counts as approving, like Safe{Wallet}.
	p.Approvals = append(p.Approvals, caller)
	s.refreshReady(p, now)
	return p, nil
}

// ---- voting ----

func (s *Safe) Approve(caller address, id uint64, now int64) (*Proposal, error) {
	p, err := s.pendingFor(caller, id)
	if err != nil {
		return nil, err
	}
	if indexOf(p.Approvals, caller) >= 0 {
		return nil, ErrAlreadyVoted
	}
	if i := indexOf(p.Rejects, caller); i >= 0 {
		p.Rejects = remove(p.Rejects, i)
	}
	p.Approvals = append(p.Approvals, caller)
	s.refreshReady(p, now)
	return p, nil
}

// Revoke withdraws an approval. If the proposal drops below threshold its
// timelock clock is reset.
func (s *Safe) Revoke(caller address, id uint64, now int64) (*Proposal, error) {
	p, err := s.pendingFor(caller, id)
	if err != nil {
		return nil, err
	}
	i := indexOf(p.Approvals, caller)
	if i < 0 {
		return nil, ErrNotApproved
	}
	p.Approvals = remove(p.Approvals, i)
	s.refreshReady(p, now)
	return p, nil
}

// Reject records a no vote. Once enough owners reject that the threshold
// can no longer be reached, the proposal closes as rejected.
func (s *Safe) Reject(caller address, id uint64, now int64) (*Proposal, error) {
	p, err := s.pendingFor(caller, id)
	if err != nil {
		return nil, err
	}
	if indexOf(p.Rejects, caller) >= 0 {
		return nil, ErrAlreadyVoted
	}
	if i := indexOf(p.Approvals, caller); i >= 0 {
		p.Approvals = remove(p.Approvals, i)
	}
	p.Rejects = append(p.Rejects, caller)
	if len(s.owners)-s.countOwners(p.Rejects) < s.threshold {
		p.Status = StatusRejected
		p.Done = now
		return p, nil
	}
	s.refreshReady(p, now)
	return p, nil
}

func (s *Safe) Cancel(caller address, id uint64, now int64) (*Proposal, error) {
	p, err := s.pendingFor(caller, id)
	if err != nil {
		return nil, err
	}
	if p.Proposer != caller {
		return nil, ErrNotProposer
	}
	p.Status = StatusCancelled
	p.Done = now
	return p, nil
}

// ---- execution ----

// Execute finalizes an approved, unlocked proposal. Config changes are
// applied here; for transfers the caller (host realm) must move the coins
// after this returns without error. Action proposals are rejected: only
// their target may redeem them, via ConsumeAction.
func (s *Safe) Execute(caller address, id uint64, now int64) (*Proposal, error) {
	p, err := s.pendingFor(caller, id)
	if err != nil {
		return nil, err
	}
	if p.Kind == KindAction {
		return nil, ErrExecutedByTarget
	}
	if err := s.checkReady(p, now); err != nil {
		return nil, err
	}
	if err := s.apply(p, now); err != nil {
		return nil, err
	}
	p.Status = StatusExecuted
	p.Done = now
	return p, nil
}

// ConsumeAction is called by the host on behalf of target (the verified
// calling realm path). It marks the action used and returns it.
func (s *Safe) ConsumeAction(target string, id uint64, action string, now int64) (*Proposal, error) {
	p, ok := s.Proposal(id)
	if !ok {
		return nil, ErrNotFound
	}
	if p.Status != StatusPending {
		return nil, ErrNotPending
	}
	if p.Kind != KindAction {
		return nil, ErrWrongKind
	}
	if p.Target != target || p.Action != action {
		return nil, ErrWrongTarget
	}
	if err := s.checkReady(p, now); err != nil {
		return nil, err
	}
	p.Status = StatusExecuted
	p.Done = now
	return p, nil
}

// ReadyAt is the earliest time p may execute through the timelock, or 0 if
// it lacks approvals. A transfer that fits the remaining allowance may run
// sooner; see CanFastTrack.
func (s *Safe) ReadyAt(p *Proposal) int64 {
	if p.ApprovedAt == 0 || s.countOwners(p.Approvals) < s.threshold {
		return 0
	}
	return p.ApprovedAt + s.delay
}

// CanFastTrack reports whether an approved transfer fits the allowance now.
func (s *Safe) CanFastTrack(p *Proposal, now int64) bool {
	return p.Kind == KindTransfer && s.allowance > 0 && p.Amount <= s.Remaining(now)
}

func (s *Safe) checkReady(p *Proposal, now int64) error {
	// Re-derive: owners or threshold may have changed since the last vote.
	s.refreshReady(p, now)
	ready := s.ReadyAt(p)
	if ready == 0 {
		return ErrNotApproved
	}
	if now < ready && !s.CanFastTrack(p, now) {
		return ErrTimelocked
	}
	return nil
}

func (s *Safe) apply(p *Proposal, now int64) error {
	switch p.Kind {
	case KindTransfer:
		if now < s.ReadyAt(p) {
			// Early execution is only allowed via the allowance.
			s.rollPeriod(now)
			s.spent += p.Amount
			p.Fast = true
		}
	case KindAddOwner:
		return s.addOwner(p.To)
	case KindRemoveOwner:
		i := indexOf(s.owners, p.To)
		if i < 0 {
			return ErrBadOwner
		}
		if len(s.owners)-1 < s.threshold {
			return ErrLastOwner
		}
		s.owners = remove(s.owners, i)
	case KindSetThreshold:
		if p.Value < 1 || int(p.Value) > len(s.owners) {
			return ErrBadThreshold
		}
		s.threshold = int(p.Value)
	case KindSetDelay:
		s.delay = p.Value
	case KindSetAllowance:
		s.allowance = p.Amount
		s.period = p.Value
		s.periodStart = now
		s.spent = 0
	}
	return nil
}

// refreshReady starts the timelock clock the first time the threshold is
// met and stops it if approvals fall below threshold.
func (s *Safe) refreshReady(p *Proposal, now int64) {
	if s.countOwners(p.Approvals) < s.threshold {
		p.ApprovedAt = 0
	} else if p.ApprovedAt == 0 {
		p.ApprovedAt = now
	}
}

func (s *Safe) rollPeriod(now int64) {
	if now >= s.periodStart+s.period {
		s.periodStart = now
		s.spent = 0
	}
}

func (s *Safe) pendingFor(caller address, id uint64) (*Proposal, error) {
	if !s.IsOwner(caller) {
		return nil, ErrNotOwner
	}
	p, ok := s.Proposal(id)
	if !ok {
		return nil, ErrNotFound
	}
	if p.Status != StatusPending {
		return nil, ErrNotPending
	}
	return p, nil
}

func (s *Safe) addOwner(a address) error {
	if !a.IsValid() {
		return ErrBadOwner
	}
	if s.IsOwner(a) {
		return ErrDuplicateOwner
	}
	if len(s.owners) >= MaxOwners {
		return ErrTooManyOwners
	}
	s.owners = append(s.owners, a)
	return nil
}

func (s *Safe) countOwners(list []address) int {
	n := 0
	for _, a := range list {
		if s.IsOwner(a) {
			n++
		}
	}
	return n
}

func indexOf(list []address, a address) int {
	for i, x := range list {
		if x == a {
			return i
		}
	}
	return -1
}

func remove(list []address, i int) []address {
	out := make([]address, 0, len(list)-1)
	out = append(out, list[:i]...)
	return append(out, list[i+1:]...)
}

// key zero-pads ids so avl iteration order is numeric.
func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
