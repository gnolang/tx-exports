package host

import (
	"gno.land/p/g1ks9gpljncpz4v04567fj73lmghtu36vahc3wmw/covenant/policy"
	"gno.land/p/g1ks9gpljncpz4v04567fj73lmghtu36vahc3wmw/covenant/types"
)

func (s *State) Submit(identity address, m types.StrategyMetadata, candidate types.Transition) int {
	if m.Status != types.Active || m.Reference.Identity != identity {
		panic(types.Unregistered)
	}
	approval := s.Approval(m.Reference.Path)
	if approval.Revision == 0 || approval.Strategy != m.Reference {
		panic(types.Unapproved)
	}
	if s.rounds[s.roundIndex(candidate.RoundID)].Status != types.Open {
		panic(types.RoundClosed)
	}
	for _, a := range candidate.Allocations {
		if len(a.Recipient.String()) > types.AddressLength {
			panic(policy.InvalidRecipient)
		}
	}
	free, pending := -1, 0
	for i, record := range s.records {
		p := record.proposal
		if p.ID == 0 && free < 0 {
			free = i
		}
		if p.Status == types.Pending && p.Strategy.Path == m.Reference.Path &&
			p.Transition.RoundID == candidate.RoundID {
			pending++
		}
	}
	if free < 0 || pending >= MaxPendingPerStrategy {
		panic(types.Capacity)
	}
	s.lastProposal = int(types.NextRevision(int64(s.lastProposal)))
	s.records[free] = executionRecord{proposal: types.Proposal{
		ID: s.lastProposal, Strategy: m.Reference, ApprovalRevision: approval.Revision,
		Transition: candidate, Status: types.Pending,
	}}
	return s.lastProposal
}

func (s *State) recordIndex(id int) int {
	for i, record := range s.records {
		if id > 0 && record.proposal.ID == id {
			return i
		}
	}
	panic(UnknownProposal)
}

func (s *State) GetProposal(id int) types.Proposal {
	return s.records[s.recordIndex(id)].proposal
}

func (s *State) GetReceipt(id int) types.ExecutionReceipt {
	return s.records[s.recordIndex(id)].receipt
}

func (s *State) CancelProposal(id int) {
	p := &s.records[s.recordIndex(id)].proposal
	if p.Status != types.Pending {
		panic(types.Replay)
	}
	p.Status = types.Cancelled
}

func (s *State) PruneProposal(id int) {
	i := s.recordIndex(id)
	if s.records[i].proposal.Status == types.Pending {
		panic("ERR_PROPOSAL_PENDING")
	}
	s.records[i] = executionRecord{}
}

// Execute validates the stored transition and prepares the entire ledger before
// writing any persistent balance. The realm wrapper supplies the verified
// operator and a value lookup from the fixed registry dependency.
func (s *State) Execute(operator address, id, roundID int, metadata types.StrategyMetadata) string {
	record := &s.records[s.recordIndex(id)]
	p := record.proposal
	if p.Transition.RoundID != roundID {
		panic(policy.WrongRound)
	}
	if p.Status != types.Pending {
		panic(types.Replay)
	}
	r := &s.rounds[s.roundIndex(roundID)]
	code := s.executionCheck(p, *r, metadata)
	if code != types.OK {
		return s.finish(record, operator, types.Rejected, code, 0, 0)
	}
	snapshot := s.Snapshot(roundID)
	result := policy.Validate(snapshot, snapshot.Policy, p.Transition)
	if result.Code != types.OK {
		return s.finish(record, operator, types.Rejected, result.Code, 0, 0)
	}
	next, code := prepareBalances(s.balances, snapshot.Participants, result.Credits)
	if code != types.OK {
		return s.finish(record, operator, types.Rejected, code, 0, 0)
	}
	revision := types.NextRevision(r.Revision)
	for i, entry := range next {
		if entry != s.balances[i] {
			s.balances[i] = entry
		}
	}
	r.Remaining -= result.Total
	r.Status, r.Revision, r.CommittedProposalID = types.Committed, revision, p.ID
	return s.finish(record, operator, types.Committed, types.OK, result.Total, revision)
}

func (s *State) executionCheck(p types.Proposal, round types.Round, metadata types.StrategyMetadata) string {
	approval := s.Approval(p.Strategy.Path)
	switch {
	case round.Status != types.Open:
		return types.RoundClosed
	case approval.Revision == 0 || metadata.Status != types.Active:
		return types.Revoked
	case metadata.Reference != p.Strategy || approval.Strategy != p.Strategy:
		return types.StaleRegistration
	case approval.Revision != p.ApprovalRevision:
		return types.StaleApproval
	default:
		return types.OK
	}
}

func prepareBalances(next [MaxBalances]balance, people [types.MaxParticipants]types.Participant,
	amounts [types.MaxParticipants]int64) ([MaxBalances]balance, string) {
	var zero [MaxBalances]balance
	for i, amount := range amounts {
		if amount == 0 {
			continue
		}
		who := people[i].Address
		slot := balanceSlot(next, who)
		if slot < 0 {
			return zero, types.Capacity
		}
		if amount < 0 || next[slot].credits > (1<<63-1)-amount {
			return zero, types.Overflow
		}
		next[slot].recipient = who
		next[slot].credits += amount
	}
	return next, types.OK
}

func balanceSlot(entries [MaxBalances]balance, who address) int {
	free := -1
	for i, entry := range entries {
		if entry.recipient == who {
			return i
		}
		if free < 0 && entry.recipient == "" {
			free = i
		}
	}
	return free
}

func (s *State) finish(record *executionRecord, operator address, status, code string, amount, revision int64) string {
	p := &record.proposal
	p.Status = status
	record.receipt = types.ExecutionReceipt{ProposalID: p.ID, RoundID: p.Transition.RoundID,
		Strategy: p.Strategy, Operator: operator, Status: status, Code: code,
		CommittedCredits: amount, ExecutionRevision: revision}
	return code
}
