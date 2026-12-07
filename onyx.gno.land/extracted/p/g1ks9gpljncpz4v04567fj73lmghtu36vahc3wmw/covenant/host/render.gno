package host

import (
	"strconv"
	"strings"

	"gno.land/p/g1ks9gpljncpz4v04567fj73lmghtu36vahc3wmw/covenant/types"
)

func (s *State) Render(title, path string) string {
	kind, key, _ := strings.Cut(path, "/")
	id, _ := strconv.Atoi(key)
	switch kind {
	case "":
		output := "# " + title + "\n\nCredits are non-monetary.\n\n## Approval records\n"
		for _, a := range s.approvals {
			if a.Revision != 0 {
				output += "\n- " + describeApproval(a)
			}
		}
		output += "\n\n## Rounds\n"
		for _, r := range s.rounds {
			if r.ID != 0 {
				output += "\n- " + strconv.Itoa(r.ID) + " " + r.Status
			}
		}
		output += "\n\n## Policies\n"
		for i := 0; i < s.policyCount; i++ {
			output += "\n- " + describePolicy(s.policies[i])
		}
		output += "\n\n## Proposals\n"
		for _, record := range s.records {
			if record.proposal.ID != 0 {
				output += "\n- " + strconv.Itoa(record.proposal.ID) + " " + record.proposal.Status
			}
		}
		return output
	case "round":
		return s.describeRound(id)
	case "policy":
		return describePolicy(s.GetPolicy(id))
	case "proposal":
		return describeProposal(s.GetProposal(id), s.GetReceipt(id))
	case "balance":
		who := address(key)
		if !types.ValidAddress(who) {
			return "ERR_INVALID_RECIPIENT"
		}
		return "recipient=" + key + " balance=" + number(s.GetBalance(who))
	}
	return "Use round/<id>, policy/<id>, proposal/<id>, approval/<path> or balance/<address>."
}

func (s *State) describeRound(id int) string {
	snapshot := s.Snapshot(id)
	r := snapshot.Round
	result := "round=" + strconv.Itoa(r.ID) + " status=" + r.Status + " revision=" + number(r.Revision) +
		" budget=" + number(r.Budget) + " remaining=" + number(r.Remaining) +
		" committed_proposal=" + strconv.Itoa(r.CommittedProposalID) + "\n" + describePolicy(snapshot.Policy)
	for _, p := range snapshot.Participants {
		if p.Address != "" {
			result += "\nparticipant=" + p.Address.String() + " weight=" + number(p.Weight) +
				" points=" + number(p.MilestonePoints) + " balance=" + number(s.GetBalance(p.Address))
		}
	}
	return result
}

func describePolicy(p types.Policy) string {
	return "policy=" + strconv.Itoa(p.ID) + " policy_revision=" + number(p.Revision) +
		" max_allocation=" + number(p.MaxAllocation) + " max_bps=" + number(p.MaxShareBPS) +
		" require_full=" + strconv.FormatBool(p.RequireFull)
}

// RenderApproval compares the host record with a current registry lookup.
func (s *State) RenderApproval(path string, current types.StrategyMetadata) string {
	a := s.Approval(path)
	if a.Revision == 0 {
		return "approved=false"
	}
	effective := current.Status == types.Active && current.Reference == a.Strategy
	return describeApproval(a) + " approved=" + strconv.FormatBool(effective) +
		" current_registration=" + number(current.Reference.RegistrationRevision)
}

func describeApproval(a types.Approval) string {
	return "strategy=" + a.Strategy.Path + " registration=" +
		number(a.Strategy.RegistrationRevision) + " approval_revision=" + number(a.Revision)
}

func describeProposal(p types.Proposal, r types.ExecutionReceipt) string {
	result := "proposal=" + strconv.Itoa(p.ID) + " round=" + strconv.Itoa(p.Transition.RoundID) +
		" strategy=" + p.Strategy.Path + " registration=" + number(p.Strategy.RegistrationRevision) +
		" approval_revision=" + number(p.ApprovalRevision) + " round_revision=" + number(p.Transition.RoundRevision) +
		" policy_revision=" + number(p.Transition.PolicyRevision) + " count=" + strconv.Itoa(p.Transition.Count)
	for _, a := range p.Transition.Allocations {
		if a != (types.Allocation{}) {
			result += "\nallocation=" + a.Recipient.String() + ":" + number(a.Credits)
		}
	}
	return result + "\nstatus=" + p.Status + " code=" + r.Code + " committed=" + number(r.CommittedCredits) +
		" execution_revision=" + number(r.ExecutionRevision) + " operator=" + r.Operator.String()
}

func number(value int64) string {
	return strconv.FormatInt(value, 10)
}
