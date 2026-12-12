package seedsquare

import (
	"chain"
	"chain/banker"
)

// ClaimPayout transfers a finalized project's direct donations plus matched grant
// using the Checks-Effects-Interactions pull-payment pattern.
func ClaimPayout(cur realm, roundID, projectID uint64) {
	r := mustGetRound(roundID)
	if r.Status != StatusFinalized && r.Status != StatusCompleted {
		panic("round is not finalized")
	}

	p := mustGetProject(projectID)
	if p.RoundID != roundID {
		panic("project does not belong to round")
	}

	caller := cur.Previous().Address()
	if caller != p.Owner && caller != p.PayoutAddress {
		panic("caller is not project owner or payout address")
	}
	if p.Claimed {
		panic("payout already claimed")
	}

	total := p.DirectTotal + p.MatchedAmount
	p.Claimed = true
	saveProject(p)
	refreshRoundCompletion(r)

	if total > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), p.PayoutAddress, chain.NewCoins(chain.NewCoin("ugnot", total)))
	}
}

// ClaimOrganizerRemainder returns any unallocated matching pool remainder after finalization.
func ClaimOrganizerRemainder(cur realm, roundID uint64) {
	r := mustGetRound(roundID)
	if r.Status != StatusFinalized && r.Status != StatusCompleted {
		panic("round is not finalized")
	}
	if cur.Previous().Address() != r.Organizer {
		panic("only round organizer can claim remainder")
	}
	if r.RemainderClaimed {
		panic("remainder already claimed")
	}

	rem := r.UnclaimedRemainder
	r.RemainderClaimed = true
	saveRound(r)
	refreshRoundCompletion(r)

	if rem > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), r.Organizer, chain.NewCoins(chain.NewCoin("ugnot", rem)))
	}
}

// CancelRound refunds the matching pool to the organizer if no contributions exist yet.
func CancelRound(cur realm, roundID uint64) {
	r := mustGetRound(roundID)
	if cur.Previous().Address() != r.Organizer {
		panic("only round organizer can cancel round")
	}
	if r.Status != StatusOpen {
		panic("round is not open")
	}
	if len(r.Contributions) > 0 {
		panic("cannot cancel round with existing contributions")
	}

	refund := r.MatchingPool
	r.Status = StatusCancelled
	r.RemainderClaimed = true
	saveRound(r)

	if refund > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), r.Organizer, chain.NewCoins(chain.NewCoin("ugnot", refund)))
	}
}

func refreshRoundCompletion(r *Round) {
	if !r.RemainderClaimed && r.UnclaimedRemainder > 0 {
		return
	}
	for _, pid := range r.ProjectIDs {
		p := mustGetProject(pid)
		if p.Approved && (p.DirectTotal+p.MatchedAmount) > 0 && !p.Claimed {
			return
		}
	}
	r.Status = StatusCompleted
	saveRound(r)
}
