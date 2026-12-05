package tavernstream

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1kzl2zw5a3py0t8nv3ppmkcell5me0ru5xlt9v0/streammath"
)

// CreateBounty locks attached ugnot into a multi-milestone escrow governed by a 2-of-3 arbiter panel.
//
// Parameters:
//   - builder: contractor bech32 address
//   - arbiter1, arbiter2, arbiter3: 3 distinct neutral arbiter addresses (must not be sponsor or builder)
//   - title: bounty title
//   - milestoneTitlesCSV: comma-separated milestone titles (e.g. "Spec & Core,Tests & Audit,Mainnet Deploy")
//   - milestoneAmountsCSV: comma-separated ugnot amounts summing EXACTLY to attached ugnot
//   - deadlineSeconds: seconds from now until unclaimed/unsubmitted milestones become sponsor-reclaimable
func CreateBounty(
	cur realm,
	builder address,
	arbiter1 address,
	arbiter2 address,
	arbiter3 address,
	title string,
	milestoneTitlesCSV string,
	milestoneAmountsCSV string,
	deadlineSeconds int64,
) uint64 {
	sponsor, totalFunded := requireOriginUgnot(cur)
	if !builder.IsValid() || builder == sponsor {
		panic("tavernstream: invalid builder address")
	}
	cleanTitle := validateTitle(title)
	if deadlineSeconds <= 0 {
		panic("tavernstream: deadlineSeconds must be > 0")
	}

	arbs := [ArbiterPanelSize]address{arbiter1, arbiter2, arbiter3}
	for i := 0; i < ArbiterPanelSize; i++ {
		if !arbs[i].IsValid() {
			panic("tavernstream: invalid arbiter address")
		}
		if arbs[i] == sponsor || arbs[i] == builder {
			panic("tavernstream: arbiter cannot be sponsor or builder")
		}
		for j := i + 1; j < ArbiterPanelSize; j++ {
			if arbs[i] == arbs[j] {
				panic("tavernstream: duplicate arbiter address")
			}
		}
	}

	titles := strings.Split(milestoneTitlesCSV, ",")
	amtStrs := strings.Split(milestoneAmountsCSV, ",")
	if len(titles) == 0 || len(titles) > MaxMilestones || len(titles) != len(amtStrs) {
		panic("tavernstream: invalid milestones specification")
	}

	milestones := make([]*Milestone, len(titles))
	var sum int64
	for i := 0; i < len(titles); i++ {
		mt := strings.TrimSpace(titles[i])
		if mt == "" || len(mt) > MaxTitleLen {
			panic("tavernstream: invalid milestone title")
		}
		amt, err := strconv.ParseInt(strings.TrimSpace(amtStrs[i]), 10, 64)
		if err != nil || amt <= 0 {
			panic("tavernstream: invalid milestone ugnot amount")
		}
		sum += amt
		milestones[i] = &Milestone{
			Index:  i,
			Title:  mt,
			Amount: amt,
			Status: MilestonePending,
		}
	}
	if sum != totalFunded {
		panic("tavernstream: milestone amounts must equal attached ugnot")
	}

	now := time.Now().Unix()
	id := bountySeq.Next()
	b := &Bounty{
		ID:          uint64(id),
		Sponsor:     sponsor,
		Builder:     builder,
		Title:       cleanTitle,
		Arbiters:    arbs,
		TotalFunded: totalFunded,
		Deadline:    now + deadlineSeconds,
		CreatedAt:   now,
		Milestones:  milestones,
	}

	bounties.Set(id.String(), b)
	totalLockedUgnot += totalFunded

	chain.Emit(
		"BountyCreated",
		"id", strconv.FormatUint(b.ID, 10),
		"sponsor", sponsor.String(),
		"builder", builder.String(),
		"total", strconv.FormatInt(totalFunded, 10),
		"milestones", strconv.Itoa(len(milestones)),
	)
	return b.ID
}

// SubmitMilestone lets the builder submit a deliverable hash/URI for a pending milestone before deadline.
func SubmitMilestone(cur realm, bountyID uint64, milestoneIdx int, deliverable string) {
	if !cur.Previous().IsUserCall() {
		panic("tavernstream: only direct user calls accepted")
	}
	caller := cur.Previous().Address()
	b := mustGetBounty(bountyID)
	if caller != b.Builder {
		panic("tavernstream: only builder may submit milestone")
	}
	ms := mustGetMilestone(b, milestoneIdx)
	if ms.Status != MilestonePending {
		panic("tavernstream: milestone is not pending")
	}
	if time.Now().Unix() > b.Deadline {
		panic("tavernstream: bounty deadline passed")
	}
	clean := strings.TrimSpace(deliverable)
	if clean == "" || len(clean) > MaxDeliverableLen {
		panic("tavernstream: deliverable must be 1..256 bytes")
	}

	ms.Deliverable = clean
	ms.SubmittedAt = time.Now().Unix()
	ms.Status = MilestoneSubmitted

	chain.Emit(
		"MilestoneSubmitted",
		"bounty_id", strconv.FormatUint(b.ID, 10),
		"milestone", strconv.Itoa(milestoneIdx),
		"deliverable", clean,
	)
}

// ApproveMilestone lets the sponsor approve a pending or submitted milestone and release ugnot to builder.
func ApproveMilestone(cur realm, bountyID uint64, milestoneIdx int) int64 {
	if !cur.Previous().IsUserCall() {
		panic("tavernstream: only direct user calls accepted")
	}
	caller := cur.Previous().Address()
	b := mustGetBounty(bountyID)
	if caller != b.Sponsor {
		panic("tavernstream: only sponsor may approve milestone")
	}
	ms := mustGetMilestone(b, milestoneIdx)
	if ms.Status != MilestoneSubmitted && ms.Status != MilestonePending {
		panic("tavernstream: milestone cannot be approved in current status")
	}

	amt := ms.Amount
	ms.Status = MilestoneApproved
	ms.PaidToBuilder = amt
	b.TotalReleased += amt
	totalLockedUgnot -= amt
	totalDisbursedUgnot += amt

	sendUgnot(cur, b.Builder, amt)

	chain.Emit(
		"MilestoneApproved",
		"bounty_id", strconv.FormatUint(b.ID, 10),
		"milestone", strconv.Itoa(milestoneIdx),
		"amount", strconv.FormatInt(amt, 10),
	)
	return amt
}

// OpenDispute escalates a submitted milestone to the 2-of-3 arbiter panel.
// Callable by either sponsor or builder.
func OpenDispute(cur realm, bountyID uint64, milestoneIdx int, reason string) {
	if !cur.Previous().IsUserCall() {
		panic("tavernstream: only direct user calls accepted")
	}
	caller := cur.Previous().Address()
	b := mustGetBounty(bountyID)
	if caller != b.Sponsor && caller != b.Builder {
		panic("tavernstream: only sponsor or builder may open dispute")
	}
	ms := mustGetMilestone(b, milestoneIdx)
	if ms.Status != MilestoneSubmitted {
		panic("tavernstream: only submitted milestones can be disputed")
	}
	cleanReason := strings.TrimSpace(reason)
	if cleanReason == "" || len(cleanReason) > MaxDeliverableLen {
		panic("tavernstream: dispute reason must be 1..256 bytes")
	}

	ms.Status = MilestoneDisputed
	ms.DisputeReason = cleanReason
	ms.DisputeOpened = time.Now().Unix()

	chain.Emit(
		"DisputeOpened",
		"bounty_id", strconv.FormatUint(b.ID, 10),
		"milestone", strconv.Itoa(milestoneIdx),
		"opener", caller.String(),
	)
}

// VoteDispute records a neutral arbiter's verdict (1=ReleaseBuilder, 2=RefundSponsor, 3=Split5050).
// As soon as 2-of-3 arbiters agree on a verdict, funds settle automatically and deterministically.
func VoteDispute(cur realm, bountyID uint64, milestoneIdx int, verdictCode int) string {
	if !cur.Previous().IsUserCall() {
		panic("tavernstream: only direct user calls accepted")
	}
	caller := cur.Previous().Address()
	b := mustGetBounty(bountyID)
	ms := mustGetMilestone(b, milestoneIdx)
	if ms.Status != MilestoneDisputed {
		panic("tavernstream: milestone is not in dispute")
	}

	arbIdx := -1
	for i := 0; i < ArbiterPanelSize; i++ {
		if b.Arbiters[i] == caller {
			arbIdx = i
			break
		}
	}
	if arbIdx < 0 {
		panic("tavernstream: caller is not an appointed arbiter")
	}
	if ms.Votes[arbIdx] != streammath.VerdictNone {
		panic("tavernstream: arbiter already voted")
	}

	verdict := streammath.Verdict(verdictCode)
	if verdict != streammath.VerdictReleaseBuilder &&
		verdict != streammath.VerdictRefundSponsor &&
		verdict != streammath.VerdictSplit5050 {
		panic("tavernstream: verdictCode must be 1 (release), 2 (refund), or 3 (split5050)")
	}

	ms.Votes[arbIdx] = verdict

	var vRelease, vRefund, vSplit int
	for i := 0; i < ArbiterPanelSize; i++ {
		switch ms.Votes[i] {
		case streammath.VerdictReleaseBuilder:
			vRelease++
		case streammath.VerdictRefundSponsor:
			vRefund++
		case streammath.VerdictSplit5050:
			vSplit++
		}
	}

	finalVerdict, reached := streammath.TallyQuorum(vRelease, vRefund, vSplit, ArbiterQuorum)
	// Deadlock fallback: if all 3 arbiters voted 1-1-1 (no 2-of-3 majority), settle deterministically 50/50.
	if !reached && vRelease+vRefund+vSplit == ArbiterPanelSize {
		finalVerdict = streammath.VerdictSplit5050
		reached = true
	}

	if !reached {
		return "VOTE_RECORDED"
	}

	toBuilder, toSponsor := streammath.ComputeDisputeSplit(ms.Amount, finalVerdict)
	if toBuilder+toSponsor != ms.Amount {
		panic("tavernstream: dispute split conservation failed")
	}

	ms.Status = MilestoneResolved
	ms.FinalVerdict = finalVerdict
	ms.PaidToBuilder = toBuilder
	ms.RefundSponsor = toSponsor
	b.TotalReleased += toBuilder
	b.TotalRefunded += toSponsor
	totalLockedUgnot -= ms.Amount
	totalDisbursedUgnot += toBuilder
	totalRefundedUgnot += toSponsor
	disputesResolved++

	if toBuilder > 0 {
		sendUgnot(cur, b.Builder, toBuilder)
	}
	if toSponsor > 0 {
		sendUgnot(cur, b.Sponsor, toSponsor)
	}

	chain.Emit(
		"DisputeResolved",
		"bounty_id", strconv.FormatUint(b.ID, 10),
		"milestone", strconv.Itoa(milestoneIdx),
		"verdict", finalVerdict.String(),
		"to_builder", strconv.FormatInt(toBuilder, 10),
		"to_sponsor", strconv.FormatInt(toSponsor, 10),
	)
	return finalVerdict.String()
}

// ReclaimExpiredBounty lets the sponsor reclaim all unsubmitted (MilestonePending) milestone tranches
// after the bounty deadline has passed. Submitted or disputed milestones remain protected for fair review.
func ReclaimExpiredBounty(cur realm, bountyID uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("tavernstream: only direct user calls accepted")
	}
	caller := cur.Previous().Address()
	b := mustGetBounty(bountyID)
	if caller != b.Sponsor {
		panic("tavernstream: only sponsor may reclaim expired bounty")
	}
	if time.Now().Unix() <= b.Deadline {
		panic("tavernstream: deadline not yet passed")
	}

	var refund int64
	for _, ms := range b.Milestones {
		if ms.Status == MilestonePending {
			ms.Status = MilestoneExpiredRefunded
			ms.RefundSponsor = ms.Amount
			refund += ms.Amount
		}
	}
	if refund == 0 {
		panic("tavernstream: no pending milestones to reclaim")
	}

	b.TotalRefunded += refund
	totalLockedUgnot -= refund
	totalRefundedUgnot += refund

	sendUgnot(cur, b.Sponsor, refund)

	chain.Emit(
		"ExpiredBountyReclaimed",
		"bounty_id", strconv.FormatUint(b.ID, 10),
		"refund", strconv.FormatInt(refund, 10),
	)
	return refund
}

func mustGetBounty(bountyID uint64) *Bounty {
	if bountyID == 0 {
		panic("tavernstream: invalid bounty ID")
	}
	b, ok := bounties.Get(parseUint64ID(bountyID)).(*Bounty)
	if !ok {
		panic("tavernstream: bounty not found")
	}
	return b
}

func mustGetMilestone(b *Bounty, idx int) *Milestone {
	if idx < 0 || idx >= len(b.Milestones) {
		panic("tavernstream: invalid milestone index")
	}
	return b.Milestones[idx]
}
