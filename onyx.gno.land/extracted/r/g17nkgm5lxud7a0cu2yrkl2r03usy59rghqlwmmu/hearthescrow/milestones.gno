package hearthescrow

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/g17nkgm5lxud7a0cu2yrkl2r03usy59rghqlwmmu/escrowkit"
)

func getMilestoneOrPanic(q *Quest, idx int) *Milestone {
	if idx < 0 || idx >= len(q.Milestones) {
		panic("hearthescrow: invalid milestone index")
	}
	return q.Milestones[idx]
}

// SubmitMilestone records verifiable deliverable evidence (https:// or ipfs://
// proof URL + optional commit hash) for a Pending milestone.
func SubmitMilestone(cur realm, questID uint64, milestoneIdx int, proofURL string, commitHash string, notes string) {
	requireLiveRealm(cur)
	caller := cur.Previous().Address()
	q := getQuestOrPanic(questID)

	if q.Status != QuestActive {
		panic("hearthescrow: quest is not active")
	}
	if caller != q.Builder {
		panic("hearthescrow: only assigned builder can submit milestones")
	}

	m := getMilestoneOrPanic(q, milestoneIdx)
	if m.Status != MilestonePending {
		panic("hearthescrow: milestone is not in Pending state")
	}

	validProof, err := escrowkit.ValidateEvidenceURL(proofURL, false)
	if err != nil {
		panic(err.Error())
	}
	cleanCommit := escrowkit.CleanText(commitHash, 64)
	cleanNotes := escrowkit.CleanText(notes, 280)

	m.ProofURL = validProof
	m.CommitHash = cleanCommit
	m.SubmissionNotes = cleanNotes
	m.SubmittedHeight = runtime.ChainHeight()
	m.Status = MilestoneSubmitted

	chain.Emit(
		"MilestoneSubmitted",
		"quest_id", strconv.FormatUint(q.ID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"builder", caller.String(),
		"proof_url", validProof,
		"commit_hash", cleanCommit,
	)
}

// ApproveMilestone lets the patron approve a Submitted milestone and release
// 100% of its escrowed ugnot directly to the builder with zero protocol fee.
func ApproveMilestone(cur realm, questID uint64, milestoneIdx int) int64 {
	requireLiveRealm(cur)
	caller := cur.Previous().Address()
	q := getQuestOrPanic(questID)

	if q.Status != QuestActive {
		panic("hearthescrow: quest is not active")
	}
	if caller != q.Patron {
		panic("hearthescrow: only patron can approve milestones")
	}

	m := getMilestoneOrPanic(q, milestoneIdx)
	if m.Status != MilestoneSubmitted {
		panic("hearthescrow: milestone must be Submitted before approval")
	}

	payout := settleMilestonePayout(cur, q, m, "MilestoneApproved")
	return payout
}

// ClaimTimeoutPayout protects builders against unresponsive patrons.
// Once ReviewWindowBlocks have elapsed since submission without dispute,
// the builder can trustlessly claim the milestone escrow.
func ClaimTimeoutPayout(cur realm, questID uint64, milestoneIdx int) int64 {
	requireLiveRealm(cur)
	caller := cur.Previous().Address()
	q := getQuestOrPanic(questID)

	if q.Status != QuestActive {
		panic("hearthescrow: quest is not active")
	}
	if caller != q.Builder {
		panic("hearthescrow: only assigned builder can claim timeout payout")
	}

	m := getMilestoneOrPanic(q, milestoneIdx)
	if m.Status != MilestoneSubmitted {
		panic("hearthescrow: milestone must be Submitted to claim timeout")
	}
	if runtime.ChainHeight() < m.SubmittedHeight+q.ReviewWindowBlocks {
		panic("hearthescrow: review window has not elapsed yet")
	}

	payout := settleMilestonePayout(cur, q, m, "MilestoneTimeoutClaimed")
	return payout
}

func settleMilestonePayout(cur realm, q *Quest, m *Milestone, eventName string) int64 {
	payout := m.EscrowUgnot
	height := runtime.ChainHeight()

	// Effects before Interactions (CEI)
	m.Status = MilestonePaid
	m.SettledHeight = height
	m.BuilderPaidUgnot = payout
	q.RemainingEscrowUgnot -= payout
	totalEscrowedUgnot -= payout
	totalReleasedUgnot += payout

	questDone := checkAllMilestonesSettled(q)
	if questDone {
		transitionQuestStatus(q, QuestCompleted)
	}
	recordMilestoneDelivery(q, m, payout, questDone, 100)

	// Interaction
	sendFromVault(cur, q.Builder, payout)

	chain.Emit(
		eventName,
		"quest_id", strconv.FormatUint(q.ID, 10),
		"milestone_idx", strconv.Itoa(m.Index),
		"builder", q.Builder.String(),
		"payout_ugnot", strconv.FormatInt(payout, 10),
		"quest_completed", strconv.FormatBool(questDone),
	)
	return payout
}

// OpenDispute freezes a Submitted milestone (pausing timeout auto-payout) and
// places it onto the designated independent arbiter's docket.
func OpenDispute(cur realm, questID uint64, milestoneIdx int, reason string) {
	requireLiveRealm(cur)
	caller := cur.Previous().Address()
	q := getQuestOrPanic(questID)

	if q.Status != QuestActive {
		panic("hearthescrow: quest is not active")
	}
	if caller != q.Patron && caller != q.Builder {
		panic("hearthescrow: only patron or builder can open a dispute")
	}

	m := getMilestoneOrPanic(q, milestoneIdx)
	if m.Status != MilestoneSubmitted {
		panic("hearthescrow: only Submitted milestones can be disputed")
	}

	cleanReason := escrowkit.CleanText(reason, 280)
	if len(cleanReason) < 5 {
		panic("hearthescrow: dispute reason must be at least 5 characters")
	}

	m.Status = MilestoneDisputed
	m.DisputeReason = cleanReason
	m.DisputeBy = caller

	ap := ensureArbiterProfile(q.Arbiter)
	ap.ActiveDisputes++

	chain.Emit(
		"DisputeOpened",
		"quest_id", strconv.FormatUint(q.ID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"opened_by", caller.String(),
		"arbiter", q.Arbiter.String(),
	)
}

// ResolveDispute lets the designated arbiter split a disputed milestone escrow
// by builderShareBps (0..10000), deducting at most q.ArbiterFeeBps (<= 500 bps)
// and refunding the remainder pro-rata to quest contributors.
func ResolveDispute(cur realm, questID uint64, milestoneIdx int, builderShareBps int64, ruling string) (int64, int64, int64) {
	requireLiveRealm(cur)
	caller := cur.Previous().Address()
	q := getQuestOrPanic(questID)

	if caller != q.Arbiter {
		panic("hearthescrow: only designated arbiter can resolve disputes")
	}

	m := getMilestoneOrPanic(q, milestoneIdx)
	if m.Status != MilestoneDisputed {
		panic("hearthescrow: milestone is not in Disputed state")
	}

	cleanRuling := escrowkit.CleanText(ruling, 280)
	if len(cleanRuling) < 5 {
		panic("hearthescrow: arbiter ruling must be at least 5 characters")
	}

	builderAmt, patronRefund, arbiterAmt, err := escrowkit.SplitDispute(m.EscrowUgnot, builderShareBps, q.ArbiterFeeBps)
	if err != nil {
		panic(err.Error())
	}

	height := runtime.ChainHeight()

	// Effects before Interactions (CEI)
	m.Status = MilestoneResolved
	m.SettledHeight = height
	m.ArbiterRuling = cleanRuling
	m.BuilderPaidUgnot = builderAmt
	m.PatronRefundedUgnot = patronRefund
	m.ArbiterPaidUgnot = arbiterAmt

	q.RemainingEscrowUgnot -= m.EscrowUgnot
	totalEscrowedUgnot -= m.EscrowUgnot
	totalReleasedUgnot += builderAmt
	totalRefundedUgnot += patronRefund
	totalArbiterFeesUgnot += arbiterAmt

	questDone := checkAllMilestonesSettled(q)
	if questDone {
		transitionQuestStatus(q, QuestCompleted)
	}

	// Update arbiter profile
	ap := ensureArbiterProfile(q.Arbiter)
	if ap.ActiveDisputes > 0 {
		ap.ActiveDisputes--
	}
	ap.CasesResolved++
	ap.TotalFeesUgnot += arbiterAmt

	// Update builder reputation based on arbitration outcome
	bp := ensureBuilderProfile(q.Builder)
	if builderShareBps >= 7000 {
		bp.DisputesWon++
		recordMilestoneDelivery(q, m, builderAmt, questDone, 50)
	} else if builderShareBps >= 3000 {
		bp.DisputesPartial++
		recordMilestoneDelivery(q, m, builderAmt, questDone, 25)
	} else {
		bp.DisputesLost++
		bp.TotalEarnedUgnot += builderAmt
	}

	// Interactions
	sendFromVault(cur, q.Builder, builderAmt)
	sendFromVault(cur, q.Arbiter, arbiterAmt)
	refundContributors(cur, q, patronRefund)

	chain.Emit(
		"DisputeResolved",
		"quest_id", strconv.FormatUint(q.ID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"arbiter", q.Arbiter.String(),
		"builder_share_bps", strconv.FormatInt(builderShareBps, 10),
		"builder_ugnot", strconv.FormatInt(builderAmt, 10),
		"patron_refund_ugnot", strconv.FormatInt(patronRefund, 10),
		"arbiter_fee_ugnot", strconv.FormatInt(arbiterAmt, 10),
	)

	return builderAmt, patronRefund, arbiterAmt
}

func checkAllMilestonesSettled(q *Quest) bool {
	for _, m := range q.Milestones {
		if m.Status == MilestonePending || m.Status == MilestoneSubmitted || m.Status == MilestoneDisputed {
			return false
		}
	}
	return true
}
