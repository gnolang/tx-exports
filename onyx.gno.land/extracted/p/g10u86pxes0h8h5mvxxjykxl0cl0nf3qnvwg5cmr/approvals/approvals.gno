// Package approvals is n-of-m consent that can be taken back.
//
// It answers one question — may this execute now — and never moves anything itself. That separation
// is the point: a library that both decides and acts cannot be reused by a pattern whose action is a
// Gno transaction, a payout, or a message to another realm.
package approvals

import "strconv"

const (
	// Pending means the proposal exists and could still execute.
	Pending = "pending"
	// Approved means the threshold is met and it has not executed.
	Approved = "approved"
	// Executed means it ran, and nothing about it can change now.
	Executed = "executed"
)

// Proposal is a decision waiting for consent.
type Proposal struct {
	ID        string
	Proposer  address
	Approvers []address
	Threshold int
	approvals []address
	executed  bool
}

// NewProposal records the people whose consent counts.
//
// A proposal whose proposer is not an approver cannot self-approve: the refusal names the proposer
// rather than pretending the caller was a stranger. A threshold above the number of approvers is
// refused here rather than left to hang over every later approval.
func NewProposal(id string, proposer address, approvers []address, threshold int) Proposal {
	if id == "" {
		panic("a proposal needs an id")
	}
	if len(approvers) == 0 {
		panic("a proposal needs at least one approver")
	}
	for i := 0; i < len(approvers); i++ {
		for j := i + 1; j < len(approvers); j++ {
			if approvers[i] == approvers[j] {
				panic("the approver set names the same address twice")
			}
		}
	}
	if threshold < 1 {
		panic("a threshold below one approval is not a threshold")
	}
	if threshold > len(approvers) {
		panic("a threshold of " + strconv.Itoa(threshold) + " approvals cannot be met by " +
			strconv.Itoa(len(approvers)) + " approvers")
	}
	return Proposal{ID: id, Proposer: proposer, Approvers: approvers, Threshold: threshold}
}

// Count is how many distinct approvals are recorded.
func (p Proposal) Count() int {
	return len(p.approvals)
}

// State answers with one of Pending, Approved or Executed.
func (p Proposal) State() string {
	if p.executed {
		return Executed
	}
	if len(p.approvals) >= p.Threshold {
		return Approved
	}
	return Pending
}

// Approved reports whether the proposal could execute right now.
func (p Proposal) Approved() bool {
	return p.State() == Approved
}

// Approve records consent from one named approver.
//
// The returned proposal is a new value: approvals are copied into a fresh slice, so approving a
// copy cannot approve the original through a shared backing array. The test that proves it exists
// because that is exactly the bug a value type invites.
func (p Proposal) Approve(caller address) Proposal {
	if p.executed {
		panic("proposal was already executed")
	}
	if !p.names(caller) {
		if caller == p.Proposer {
			panic("proposer may not self-approve unless the approver set names them")
		}
		panic("caller is not an approver")
	}
	for i := 0; i < len(p.approvals); i++ {
		if p.approvals[i] == caller {
			panic("caller already approved")
		}
	}
	next := make([]address, len(p.approvals), len(p.approvals)+1)
	for i := 0; i < len(p.approvals); i++ {
		next[i] = p.approvals[i]
	}
	p.approvals = append(next, caller)
	return p
}

// Revoke takes one approval back and returns a new value.
//
// A revoked approval cannot be revoked again, and a revoke after execution is refused: at that point
// the approval already did its work, and pretending it can be undone would be a lie about what
// happened.
func (p Proposal) Revoke(caller address) Proposal {
	if p.executed {
		panic("proposal was already executed")
	}
	found := -1
	for i := 0; i < len(p.approvals); i++ {
		if p.approvals[i] == caller {
			found = i
			break
		}
	}
	if found < 0 {
		panic("caller has not approved")
	}
	next := make([]address, 0, len(p.approvals))
	for i := 0; i < len(p.approvals); i++ {
		if i != found {
			next = append(next, p.approvals[i])
		}
	}
	p.approvals = next
	return p
}

// Execute marks the proposal executed, refusing when the threshold is not met.
func (p Proposal) Execute() Proposal {
	if p.executed {
		panic("proposal was already executed")
	}
	if len(p.approvals) < p.Threshold {
		panic("need " + strconv.Itoa(p.Threshold) + " approvals, have " +
			strconv.Itoa(len(p.approvals)))
	}
	p.executed = true
	return p
}

func (p Proposal) names(who address) bool {
	for i := 0; i < len(p.Approvers); i++ {
		if p.Approvers[i] == who {
			return true
		}
	}
	return false
}
