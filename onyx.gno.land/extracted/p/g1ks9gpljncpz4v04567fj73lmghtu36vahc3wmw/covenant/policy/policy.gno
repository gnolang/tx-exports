package policy

import "gno.land/p/g1ks9gpljncpz4v04567fj73lmghtu36vahc3wmw/covenant/types"

const (
	PolicyBounds     = "ERR_POLICY_BOUNDS"
	WrongRound       = "ERR_WRONG_ROUND"
	StalePolicy      = "ERR_STALE_POLICY"
	StaleRevision    = "ERR_STALE_REVISION"
	Empty            = "ERR_EMPTY_PROPOSAL"
	ProposalSize     = "ERR_PROPOSAL_SIZE"
	Malformed        = "ERR_MALFORMED_TRANSITION"
	InvalidRecipient = "ERR_INVALID_RECIPIENT"
	InvalidAmount    = "ERR_INVALID_AMOUNT"
	Ineligible       = "ERR_INELIGIBLE_RECIPIENT"
	Duplicate        = "ERR_DUPLICATE_RECIPIENT"
	BudgetExceeded   = "ERR_BUDGET_EXCEEDED"
	RecipientLimit   = "ERR_RECIPIENT_LIMIT"
	Incomplete       = "ERR_INCOMPLETE_ALLOCATION"
)

func ValidPolicy(p types.Policy) bool {
	return p.MaxAllocation > 0 && p.MaxAllocation <= types.MaxCredit &&
		p.MaxShareBPS > 0 && p.MaxShareBPS <= types.BasisPoints
}

// RecipientLimitFor applies both limits. Budget and basis-point operands are
// bounded before multiplication, so the product is at most 10^13.
func RecipientLimitFor(budget int64, p types.Policy) int64 {
	if budget <= 0 || budget > types.MaxCredit || !ValidPolicy(p) {
		return 0
	}
	limit := budget * p.MaxShareBPS / types.BasisPoints
	if p.MaxAllocation < limit {
		return p.MaxAllocation
	}
	return limit
}

func Validate(s types.RoundSnapshot, p types.Policy, t types.Transition) types.ValidationResult {
	r := s.Round
	switch {
	case !ValidPolicy(p) || p.ID != r.PolicyID || r.Budget <= 0 ||
		r.Budget > types.MaxCredit || r.Remaining < 0 || r.Remaining > r.Budget:
		return failure(PolicyBounds)
	case t.RoundID <= 0 || t.RoundID != r.ID:
		return failure(WrongRound)
	case t.PolicyRevision != p.Revision:
		return failure(StalePolicy)
	case t.RoundRevision != r.Revision:
		return failure(StaleRevision)
	case t.Count == 0:
		return failure(Empty)
	case t.Count < 0 || t.Count > types.MaxAllocations:
		return failure(ProposalSize)
	}
	var result types.ValidationResult
	left := r.Remaining
	limit := RecipientLimitFor(r.Budget, p)
	for i, a := range t.Allocations {
		if i >= t.Count {
			if a != (types.Allocation{}) {
				return failure(Malformed)
			}
			continue
		}
		if !types.ValidAddress(a.Recipient) {
			return failure(InvalidRecipient)
		}
		if a.Credits <= 0 {
			return failure(InvalidAmount)
		}
		index := participantIndex(s.Participants, a.Recipient)
		if index < 0 {
			return failure(Ineligible)
		}
		switch {
		case result.Credits[index] > 0:
			return failure(Duplicate)
		case a.Credits > left:
			return failure(BudgetExceeded)
		case a.Credits > limit:
			return failure(RecipientLimit)
		}
		left -= a.Credits
		result.Credits[index] = a.Credits
	}
	if p.RequireFull && left != 0 {
		return failure(Incomplete)
	}
	result.Code = types.OK
	result.Total = r.Remaining - left
	return result
}

func participantIndex(participants [types.MaxParticipants]types.Participant, who address) int {
	for i, participant := range participants {
		if participant.Address == who {
			return i
		}
	}
	return -1
}

func failure(code string) types.ValidationResult {
	return types.ValidationResult{Code: code}
}
