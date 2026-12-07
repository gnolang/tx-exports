// Package recovery implements a reusable, pure M-of-N social recovery engine
// with timelock protection and owner cancellation for Gno.land realms.
//
// Any realm managing user-owned assets or permissions can embed *Policy to
// support guardian-based account recovery without re-implementing quorum logic.
package recovery

import "chain/runtime"

// Proposal represents an active ownership recovery request.
type Proposal struct {
	ProposedOwner address
	InitiatedBy   address
	InitiatedAt   int64 // block height when initiated
	QuorumMetAt   int64 // block height when approval threshold was reached (0 if not met yet)
	ExecuteAfter  int64 // block height after which execution is allowed (0 if quorum not met)
	Approvals     []address
}

// HasApproved reports whether addr has already approved this proposal.
func (p *Proposal) HasApproved(addr address) bool {
	for _, a := range p.Approvals {
		if a == addr {
			return true
		}
	}
	return false
}

// ApprovalCount returns the number of guardian approvals collected so far.
func (p *Proposal) ApprovalCount() int {
	return len(p.Approvals)
}

// IsQuorumMet reports whether the approval threshold has been reached.
func (p *Proposal) IsQuorumMet() bool {
	return p.QuorumMetAt > 0
}

// Policy holds the ownership, guardian set, quorum threshold, timelock config,
// and any currently active recovery proposal.
type Policy struct {
	owner          address
	guardians      []address
	threshold      int
	timelockBlocks int64
	active         *Proposal
	recoveryCount  int
}

// NewPolicy creates a validated M-of-N social recovery policy.
func NewPolicy(owner address, guardians []address, threshold int, timelockBlocks int64) (*Policy, error) {
	if !owner.IsValid() {
		return nil, ErrInvalidOwner
	}
	if timelockBlocks < 0 {
		return nil, ErrInvalidTimelock
	}
	if len(guardians) == 0 || threshold < 1 || threshold > len(guardians) {
		return nil, ErrInvalidThreshold
	}

	seen := make([]address, 0, len(guardians))
	for _, g := range guardians {
		if !g.IsValid() {
			return nil, ErrInvalidGuardian
		}
		if g == owner {
			return nil, ErrOwnerAsGuardian
		}
		for _, prev := range seen {
			if prev == g {
				return nil, ErrDuplicateGuardian
			}
		}
		seen = append(seen, g)
	}

	return &Policy{
		owner:          owner,
		guardians:      seen,
		threshold:      threshold,
		timelockBlocks: timelockBlocks,
	}, nil
}

// Owner returns the current owner address.
func (p *Policy) Owner() address {
	return p.owner
}

// Guardians returns a copy of the guardian address list.
func (p *Policy) Guardians() []address {
	out := make([]address, len(p.guardians))
	copy(out, p.guardians)
	return out
}

// Threshold returns the required number of guardian approvals (M in M-of-N).
func (p *Policy) Threshold() int {
	return p.threshold
}

// TimelockBlocks returns the security delay in blocks after quorum is reached.
func (p *Policy) TimelockBlocks() int64 {
	return p.timelockBlocks
}

// RecoveryCount returns how many completed recoveries this policy has performed.
func (p *Policy) RecoveryCount() int {
	return p.recoveryCount
}

// ActiveProposal returns a shallow copy of the active recovery proposal, or nil.
func (p *Policy) ActiveProposal() *Proposal {
	if p.active == nil {
		return nil
	}
	approvals := make([]address, len(p.active.Approvals))
	copy(approvals, p.active.Approvals)
	return &Proposal{
		ProposedOwner: p.active.ProposedOwner,
		InitiatedBy:   p.active.InitiatedBy,
		InitiatedAt:   p.active.InitiatedAt,
		QuorumMetAt:   p.active.QuorumMetAt,
		ExecuteAfter:  p.active.ExecuteAfter,
		Approvals:     approvals,
	}
}

// IsGuardian reports whether addr is a registered guardian.
func (p *Policy) IsGuardian(addr address) bool {
	for _, g := range p.guardians {
		if g == addr {
			return true
		}
	}
	return false
}

// AddGuardian adds a new guardian. Only callable by the current owner when no
// recovery proposal is active.
func (p *Policy) AddGuardian(caller address, guardian address) error {
	if caller != p.owner {
		return ErrUnauthorized
	}
	if p.active != nil {
		return ErrRecoveryActiveLocked
	}
	if !guardian.IsValid() {
		return ErrInvalidGuardian
	}
	if guardian == p.owner {
		return ErrOwnerAsGuardian
	}
	if p.IsGuardian(guardian) {
		return ErrDuplicateGuardian
	}
	p.guardians = append(p.guardians, guardian)
	return nil
}

// RemoveGuardian removes an existing guardian. Only callable by the current
// owner when no recovery proposal is active, provided threshold remains valid.
func (p *Policy) RemoveGuardian(caller address, guardian address) error {
	if caller != p.owner {
		return ErrUnauthorized
	}
	if p.active != nil {
		return ErrRecoveryActiveLocked
	}
	idx := -1
	for i, g := range p.guardians {
		if g == guardian {
			idx = i
			break
		}
	}
	if idx == -1 {
		return ErrInvalidGuardian
	}
	if len(p.guardians)-1 < p.threshold {
		return ErrCannotRemoveGuardian
	}
	p.guardians = append(p.guardians[:idx], p.guardians[idx+1:]...)
	return nil
}

// SetThreshold updates the quorum threshold (M). Only callable by the owner
// when no recovery is active.
func (p *Policy) SetThreshold(caller address, newThreshold int) error {
	if caller != p.owner {
		return ErrUnauthorized
	}
	if p.active != nil {
		return ErrRecoveryActiveLocked
	}
	if newThreshold < 1 || newThreshold > len(p.guardians) {
		return ErrInvalidThreshold
	}
	p.threshold = newThreshold
	return nil
}

// InitiateRecovery starts a new recovery proposal toward newOwner.
// The initiating guardian automatically casts the first approval.
func (p *Policy) InitiateRecovery(caller address, newOwner address) error {
	if !p.IsGuardian(caller) {
		return ErrNotGuardian
	}
	if p.active != nil {
		return ErrRecoveryAlreadyActive
	}
	if !newOwner.IsValid() {
		return ErrInvalidOwner
	}
	if newOwner == p.owner {
		return ErrSameOwner
	}
	if p.IsGuardian(newOwner) {
		return ErrOwnerAsGuardian
	}

	now := runtime.ChainHeight()
	prop := &Proposal{
		ProposedOwner: newOwner,
		InitiatedBy:   caller,
		InitiatedAt:   now,
		Approvals:     []address{caller},
	}

	if len(prop.Approvals) >= p.threshold {
		prop.QuorumMetAt = now
		prop.ExecuteAfter = now + p.timelockBlocks
	}

	p.active = prop
	return nil
}

// ApproveRecovery records an approval from another guardian on the active proposal.
func (p *Policy) ApproveRecovery(caller address) error {
	if !p.IsGuardian(caller) {
		return ErrNotGuardian
	}
	if p.active == nil {
		return ErrNoActiveRecovery
	}
	if p.active.HasApproved(caller) {
		return ErrAlreadyApproved
	}

	p.active.Approvals = append(p.active.Approvals, caller)
	if !p.active.IsQuorumMet() && len(p.active.Approvals) >= p.threshold {
		now := runtime.ChainHeight()
		p.active.QuorumMetAt = now
		p.active.ExecuteAfter = now + p.timelockBlocks
	}
	return nil
}

// CancelRecovery allows the current owner to veto an active recovery proposal
// (e.g. if guardians were compromised or acted maliciously during the timelock).
func (p *Policy) CancelRecovery(caller address) error {
	if caller != p.owner {
		return ErrUnauthorized
	}
	if p.active == nil {
		return ErrNoActiveRecovery
	}
	p.active = nil
	return nil
}

// CanExecute reports whether the active recovery has met quorum and passed the
// timelock window at the current block height.
func (p *Policy) CanExecute() bool {
	if p.active == nil || !p.active.IsQuorumMet() {
		return false
	}
	return runtime.ChainHeight() >= p.active.ExecuteAfter
}

// RemainingTimelockBlocks returns how many blocks remain before execution is
// allowed (0 if ready or if quorum is not yet met).
func (p *Policy) RemainingTimelockBlocks() int64 {
	if p.active == nil || !p.active.IsQuorumMet() {
		return 0
	}
	rem := p.active.ExecuteAfter - runtime.ChainHeight()
	if rem < 0 {
		return 0
	}
	return rem
}

// ExecuteRecovery finalizes ownership transfer once quorum is met and the
// timelock period has elapsed. Callable by any guardian or the proposed owner.
func (p *Policy) ExecuteRecovery(caller address) (address, error) {
	if p.active == nil {
		return "", ErrNoActiveRecovery
	}
	if !p.IsGuardian(caller) && caller != p.active.ProposedOwner {
		return "", ErrUnauthorized
	}
	if !p.active.IsQuorumMet() {
		return "", ErrThresholdNotMet
	}
	if runtime.ChainHeight() < p.active.ExecuteAfter {
		return "", ErrTimelockNotElapsed
	}

	newOwner := p.active.ProposedOwner
	p.owner = newOwner
	p.active = nil
	p.recoveryCount++
	return newOwner, nil
}
