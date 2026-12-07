// Package host provides bounded state operations for trusted consumer realms.
// A consumer must keep its State private and authorize entry points itself.
package host

import (
	"gno.land/p/g1ks9gpljncpz4v04567fj73lmghtu36vahc3wmw/covenant/policy"
	"gno.land/p/g1ks9gpljncpz4v04567fj73lmghtu36vahc3wmw/covenant/types"
)

const (
	MaxPolicies           = 4
	MaxRounds             = 4
	MaxApprovals          = 4
	MaxRecords            = 12
	MaxPendingPerStrategy = 2
	MaxBalances           = 16
	UnknownRound          = "ERR_UNKNOWN_ROUND"
	UnknownProposal       = "ERR_UNKNOWN_PROPOSAL"
	UnknownPolicy         = "ERR_UNKNOWN_POLICY"
)

type executionRecord struct {
	proposal types.Proposal
	receipt  types.ExecutionReceipt
}

type balance struct {
	recipient address
	credits   int64
}

type State struct {
	participants     [types.MaxParticipants]types.Participant
	policies         [MaxPolicies]types.Policy
	rounds           [MaxRounds]types.Round
	approvals        [MaxApprovals]types.Approval
	records          [MaxRecords]executionRecord
	balances         [MaxBalances]balance
	policyCount      int
	lastRound        int
	lastProposal     int
	approvalRevision int64
}

func (s *State) AddParticipant(p types.Participant) {
	s.requireParticipant(p)
	if s.participantIndex(p.Address) >= 0 {
		panic("ERR_ALREADY_ELIGIBLE")
	}
	for i := range s.participants {
		if s.participants[i].Address == "" {
			s.participants[i] = p
			s.invalidateRounds()
			return
		}
	}
	panic(types.Capacity)
}

func (s *State) UpdateParticipant(p types.Participant) {
	s.requireParticipant(p)
	i := s.participantIndex(p.Address)
	if i < 0 {
		panic(policy.Ineligible)
	}
	if s.participants[i] != p {
		s.participants[i] = p
		s.invalidateRounds()
	}
}

func (s *State) RemoveParticipant(who address) {
	i := s.participantIndex(who)
	if i < 0 {
		panic(policy.Ineligible)
	}
	s.participants[i] = types.Participant{}
	s.invalidateRounds()
}

func (s *State) requireParticipant(p types.Participant) {
	if !types.ValidParticipant(p) {
		panic("ERR_PARTICIPANT_BOUNDS")
	}
}

func (s *State) participantIndex(who address) int {
	for i, p := range s.participants {
		if p.Address != "" && p.Address == who {
			return i
		}
	}
	return -1
}

func (s *State) invalidateRounds() {
	for i, r := range s.rounds {
		if r.Status == types.Open {
			s.rounds[i].Revision = types.NextRevision(r.Revision)
		}
	}
}

func (s *State) CreatePolicy(p types.Policy) int {
	if s.policyCount == MaxPolicies {
		panic(types.Capacity)
	}
	p.ID, p.Revision = s.policyCount+1, 1
	if !policy.ValidPolicy(p) {
		panic(policy.PolicyBounds)
	}
	s.policies[s.policyCount] = p
	s.policyCount++
	return p.ID
}

func (s *State) UpdatePolicy(id int, replacement types.Policy) {
	current := s.GetPolicy(id)
	replacement.ID, replacement.Revision = id, current.Revision
	if !policy.ValidPolicy(replacement) {
		panic(policy.PolicyBounds)
	}
	if current != replacement {
		replacement.Revision = types.NextRevision(current.Revision)
		s.policies[id-1] = replacement
	}
}

func (s *State) GetPolicy(id int) types.Policy {
	if id < 1 || id > s.policyCount {
		panic(UnknownPolicy)
	}
	return s.policies[id-1]
}

func (s *State) CreateRound(policyID int, budget int64) int {
	s.GetPolicy(policyID)
	if budget <= 0 || budget > types.MaxCredit {
		panic(policy.PolicyBounds)
	}
	for i := range s.rounds {
		if s.rounds[i].ID == 0 {
			s.lastRound = int(types.NextRevision(int64(s.lastRound)))
			s.rounds[i] = types.Round{ID: s.lastRound, PolicyID: policyID, Revision: 1,
				Budget: budget, Remaining: budget, Status: types.Open}
			return s.lastRound
		}
	}
	panic(types.Capacity)
}

func (s *State) roundIndex(id int) int {
	for i, r := range s.rounds {
		if id > 0 && r.ID == id {
			return i
		}
	}
	panic(UnknownRound)
}

func (s *State) Snapshot(id int) types.RoundSnapshot {
	r := s.rounds[s.roundIndex(id)]
	return types.RoundSnapshot{Round: r, Policy: s.GetPolicy(r.PolicyID), Participants: s.participants}
}

func (s *State) CloseRound(id int) {
	r := &s.rounds[s.roundIndex(id)]
	if r.Status != types.Open {
		panic(types.RoundClosed)
	}
	r.Revision = types.NextRevision(r.Revision)
	r.Status = types.Cancelled
}

// Archiving releases local storage. IDs remain issued forever.
func (s *State) ArchiveRound(id int) {
	i := s.roundIndex(id)
	if s.rounds[i].Status == types.Open {
		panic("ERR_ROUND_OPEN")
	}
	for j, record := range s.records {
		if record.proposal.Transition.RoundID == id {
			s.records[j] = executionRecord{}
		}
	}
	s.rounds[i] = types.Round{}
}

func (s *State) GetBalance(who address) int64 {
	for _, b := range s.balances {
		if b.recipient == who {
			return b.credits
		}
	}
	return 0
}

func (s *State) Approval(path string) types.Approval {
	for _, approval := range s.approvals {
		if path != "" && approval.Strategy.Path == path {
			return approval
		}
	}
	return types.Approval{}
}

func (s *State) Approve(m types.StrategyMetadata) {
	if m.Status != types.Active {
		panic(types.Unregistered)
	}
	for i, current := range s.approvals {
		if current.Strategy.Path == m.Reference.Path {
			if current.Strategy != m.Reference {
				s.setApproval(i, m.Reference)
			}
			return
		}
	}
	for i, current := range s.approvals {
		if current.Revision == 0 {
			s.setApproval(i, m.Reference)
			return
		}
	}
	panic(types.Capacity)
}

func (s *State) setApproval(slot int, ref types.StrategyReference) {
	s.approvalRevision = types.NextRevision(s.approvalRevision)
	s.approvals[slot] = types.Approval{Strategy: ref, Revision: s.approvalRevision}
}

func (s *State) Revoke(path string) {
	for i, approval := range s.approvals {
		if path != "" && approval.Strategy.Path == path {
			s.approvals[i] = types.Approval{}
			return
		}
	}
	panic(types.Unapproved)
}
