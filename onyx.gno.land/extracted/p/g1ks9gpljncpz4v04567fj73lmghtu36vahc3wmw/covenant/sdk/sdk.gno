package sdk

import (
	"gno.land/p/g1ks9gpljncpz4v04567fj73lmghtu36vahc3wmw/covenant/policy"
	"gno.land/p/g1ks9gpljncpz4v04567fj73lmghtu36vahc3wmw/covenant/types"
)

const (
	Equal     = "equal"
	Weighted  = "weighted"
	Milestone = "milestone"
)

func Candidate(s types.RoundSnapshot) types.Transition {
	return types.Transition{RoundID: s.Round.ID, RoundRevision: s.Round.Revision, PolicyRevision: s.Policy.Revision}
}

// Allocate redistributes shares from capped slots, then assigns remaining
// indivisible credits by largest remainder, with snapshot order breaking ties.
func Allocate(s types.RoundSnapshot, mode string) types.Transition {
	candidate := Candidate(s)
	left := s.Round.Remaining
	limit := policy.RecipientLimitFor(s.Round.Budget, s.Policy)
	if left < 0 || left > s.Round.Budget || limit == 0 {
		return candidate
	}
	var weights, credits [types.MaxParticipants]int64
	var totalWeight int64
	for i, participant := range s.Participants {
		if !types.ValidParticipant(participant) {
			continue
		}
		switch mode {
		case Equal:
			weights[i] = 1
		case Weighted:
			weights[i] = participant.Weight
		case Milestone:
			weights[i] = participant.MilestonePoints
		default:
			panic("ERR_ALLOCATION_MODE")
		}
		totalWeight += weights[i]
	}
	for left > 0 && totalWeight > 0 {
		capped := false
		for i, weight := range weights {
			if weight > 0 && left*weight/totalWeight >= limit {
				credits[i] = limit
				left -= limit
				totalWeight -= weight
				weights[i] = 0
				capped = true
				break
			}
		}
		if !capped {
			spreadRemainder(left, weights, totalWeight, &credits)
			break
		}
	}
	for i, amount := range credits {
		if amount > 0 {
			candidate.Allocations[candidate.Count] = types.Allocation{Recipient: s.Participants[i].Address, Credits: amount}
			candidate.Count++
		}
	}
	return candidate
}

func spreadRemainder(budget int64, weights [types.MaxParticipants]int64, total int64, credits *[types.MaxParticipants]int64) {
	left := budget
	var fractions [types.MaxParticipants]int64
	for i, weight := range weights {
		if weight > 0 {
			product := budget * weight
			credits[i] = product / total
			left -= credits[i]
			fractions[i] = product % total
		}
	}
	for left > 0 {
		best := 0
		for i, fraction := range fractions {
			if fraction > fractions[best] {
				best = i
			}
		}
		credits[best]++
		fractions[best] = 0
		left--
	}
}
