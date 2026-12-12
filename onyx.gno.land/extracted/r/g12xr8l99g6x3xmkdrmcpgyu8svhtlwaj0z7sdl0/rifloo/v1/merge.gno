package rifloo

import (
	"chain"
	"strings"

	"gno.land/p/g12xr8l99g6x3xmkdrmcpgyu8svhtlwaj0z7sdl0/rifloo/rules/v1"
)

// ProposeMerge asks for a passage to become the canon head of its Root.
// Humans only. One open proposal per passage.
func ProposeMerge(cur realm, passageID uint64, message string) uint64 {
	assertNotPaused()
	caller := cur.Previous().Address()
	if everAgent(caller) {
		panic(ErrAgentsUseRequests)
	}
	message = strings.TrimSpace(message)
	if !rules.ValidMessage(message) {
		panic(ErrInvalidMessage)
	}
	p := mustPassage(passageID)
	if p.Hidden {
		panic(ErrHiddenPassage)
	}
	if p.Canon {
		panic(ErrAlreadyCanon)
	}
	if p.OpenProposal != 0 {
		panic(ErrProposalExists)
	}
	r := mustRoot(p.RootID)

	id := uint64(proposalSeq.Next())
	pr := &Proposal{
		ID:        id,
		RootID:    r.ID,
		PassageID: passageID,
		Proposer:  caller,
		Message:   message,
		Status:    StatusOpen,
		Height:    height(),
	}
	proposals.Set(key(id), pr)
	proposalsByRoot.Set(key(r.ID)+"/"+key(id), id)
	openProposals.Set(key(r.ID)+"/"+key(id), id)
	p.OpenProposal = id
	touchRoot(r)

	chain.Emit("MergeProposed", "rootId", u64(r.ID), "proposalId", u64(id), "passageId", u64(passageID),
		"proposer", caller.String())
	record("merge_proposed", r.ID, passageID, caller)
	return id
}

// AcceptMerge makes the proposed passage the new canon head. Canon becomes
// the path from the opening passage to that passage. Passages that leave
// canon are marked FormerCanon; nothing is deleted.
func AcceptMerge(cur realm, proposalID uint64) {
	assertNotPaused()
	caller := cur.Previous().Address()
	pr := mustProposal(proposalID)
	if pr.Status != StatusOpen {
		panic(ErrProposalClosed)
	}
	r := mustRoot(pr.RootID)
	if !r.isMaintainer(caller) {
		panic(ErrNotMaintainer)
	}
	target := mustPassage(pr.PassageID)
	// A proposal goes stale when its passage became canon as part of a later
	// merge. Accepting it would silently roll canon back, so refuse; the
	// owner can still close it with RejectMerge.
	if target.Canon {
		panic(ErrAlreadyCanon)
	}

	newPath := pathTo(target.ID)
	inNew := map[uint64]bool{}
	for _, id := range newPath {
		// Hidden passages (the target or any ancestor) never become canon.
		if mustPassage(id).Hidden {
			panic(ErrHiddenPassage)
		}
		inNew[id] = true
	}

	// Leave canon: old canon passages that are not on the new path.
	for _, id := range pathTo(r.CanonHead) {
		if !inNew[id] {
			old := mustPassage(id)
			old.Canon = false
			old.FormerCanon = true
		}
	}
	// Join canon: credit authors of passages that newly become canon.
	for _, id := range newPath {
		p := mustPassage(id)
		if !p.Canon {
			p.Canon = true
			p.FormerCanon = false
			userStats(p.Author).Merged++
			if p.AuthorType == AuthorAgent {
				if ag := getAgent(p.Author); ag != nil {
					ag.Merged++
				}
			}
		}
	}

	from := r.CanonHead
	r.CanonHead = target.ID
	r.Merges++
	touchRoot(r)

	pr.Status = StatusAccepted
	openProposals.Remove(key(r.ID) + "/" + key(pr.ID))
	pr.DecidedBy = caller
	pr.DecidedAt = height()
	target.OpenProposal = 0

	merges.Set(key(r.ID)+"/"+key(pr.ID), &MergeRecord{
		ProposalID: pr.ID,
		RootID:     r.ID,
		FromHead:   from,
		ToHead:     target.ID,
		By:         caller,
		Height:     height(),
	})

	chain.Emit("MergeAccepted", "rootId", u64(r.ID), "proposalId", u64(pr.ID), "fromHead", u64(from),
		"toHead", u64(target.ID), "by", caller.String())
	record("merge_accepted", r.ID, target.ID, caller)
}

// RejectMerge closes a proposal with a reason.
func RejectMerge(cur realm, proposalID uint64, reason string) {
	assertNotPaused()
	caller := cur.Previous().Address()
	pr := mustProposal(proposalID)
	if pr.Status != StatusOpen {
		panic(ErrProposalClosed)
	}
	r := mustRoot(pr.RootID)
	if !r.isMaintainer(caller) {
		panic(ErrNotMaintainer)
	}
	reason = strings.TrimSpace(reason)
	if reason == "" {
		panic(ErrReasonRequired)
	}
	if !rules.ValidMessage(reason) {
		panic(ErrInvalidMessage)
	}
	pr.Status = StatusRejected
	openProposals.Remove(key(r.ID) + "/" + key(pr.ID))
	pr.DecidedBy = caller
	pr.Reason = reason
	pr.DecidedAt = height()
	mustPassage(pr.PassageID).OpenProposal = 0

	chain.Emit("MergeRejected", "rootId", u64(r.ID), "proposalId", u64(pr.ID), "passageId", u64(pr.PassageID),
		"by", caller.String(), "reason", reason)
	record("merge_rejected", r.ID, pr.PassageID, caller)
}

// pathTo returns passage ids from the opening passage down to id.
func pathTo(id uint64) []uint64 {
	rev := []uint64{}
	node := id
	for node != 0 {
		rev = append(rev, node)
		node = mustPassage(node).ParentID
	}
	out := make([]uint64, len(rev))
	for i := range rev {
		out[i] = rev[len(rev)-1-i]
	}
	return out
}
