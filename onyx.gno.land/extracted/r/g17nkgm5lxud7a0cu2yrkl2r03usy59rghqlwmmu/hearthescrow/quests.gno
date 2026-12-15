package hearthescrow

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/g17nkgm5lxud7a0cu2yrkl2r03usy59rghqlwmmu/escrowkit"
)

// CreateQuest locks native ugnot sent with the transaction into a multi-milestone
// escrow vault. If preassignedBuilder is empty, the quest opens for guild
// builder applications; otherwise it starts immediately in Active status.
func CreateQuest(
	cur realm,
	title string,
	summary string,
	category string,
	arbiterAddr address,
	preassignedBuilder address,
	milestoneTitlesCSV string,
	milestoneBpsCSV string,
	arbiterFeeBps int64,
	reviewWindowBlocks int64,
	durationBlocks int64,
) uint64 {
	patron, deposit := requireEOAWithDeposit(cur)

	cleanTitle := escrowkit.CleanText(title, 120)
	if len(cleanTitle) < 3 {
		panic("hearthescrow: title must be at least 3 characters")
	}
	cleanSummary := escrowkit.CleanText(summary, 400)
	cat := normalizeCategory(category)

	if !arbiterAddr.IsValid() {
		panic("hearthescrow: valid arbiter address is required")
	}
	if arbiterAddr == patron {
		panic("hearthescrow: patron cannot act as independent arbiter")
	}
	if arbiterFeeBps < 0 || arbiterFeeBps > escrowkit.MaxArbiterFeeBps {
		panic("hearthescrow: arbiterFeeBps must be 0..500")
	}

	if reviewWindowBlocks == 0 {
		reviewWindowBlocks = DefaultReviewWindowBlocks
	}
	if reviewWindowBlocks < MinReviewWindowBlocks {
		panic("hearthescrow: reviewWindowBlocks below minimum (10)")
	}
	if durationBlocks == 0 {
		durationBlocks = DefaultDurationBlocks
	}
	if durationBlocks < MinDurationBlocks {
		panic("hearthescrow: durationBlocks below minimum (20)")
	}

	status := QuestOpen
	if preassignedBuilder != "" {
		if !preassignedBuilder.IsValid() {
			panic("hearthescrow: invalid preassignedBuilder address")
		}
		if preassignedBuilder == patron || preassignedBuilder == arbiterAddr {
			panic("hearthescrow: builder must be distinct from patron and arbiter")
		}
		status = QuestActive
	}

	mTitles, err := escrowkit.ParseCSV(milestoneTitlesCSV, escrowkit.MaxMilestones)
	if err != nil {
		panic(err.Error())
	}
	mBps, err := escrowkit.ParseAndValidateBps(milestoneBpsCSV)
	if err != nil {
		panic(err.Error())
	}
	if len(mTitles) != len(mBps) {
		panic("hearthescrow: milestone titles count must match bps count")
	}

	shares, err := escrowkit.SplitByBps(deposit, mBps)
	if err != nil {
		panic(err.Error())
	}

	milestones := make([]*Milestone, len(mTitles))
	for i := range mTitles {
		mt := escrowkit.CleanText(mTitles[i], 80)
		if mt == "" {
			panic("hearthescrow: milestone title cannot be empty")
		}
		if shares[i] <= 0 {
			panic("hearthescrow: deposit too small to fund every milestone")
		}
		milestones[i] = &Milestone{
			Index:       i,
			Title:       mt,
			Bps:         mBps[i],
			EscrowUgnot: shares[i],
			Status:      MilestonePending,
		}
	}

	height := runtime.ChainHeight()
	id := questSeq.Next()
	q := &Quest{
		ID:                   uint64(id),
		Key:                  id.String(),
		Title:                cleanTitle,
		Summary:              cleanSummary,
		Category:             cat,
		Patron:               patron,
		Builder:              preassignedBuilder,
		Arbiter:              arbiterAddr,
		ArbiterFeeBps:        arbiterFeeBps,
		ReviewWindowBlocks:   reviewWindowBlocks,
		DeadlineHeight:       height + durationBlocks,
		CreatedHeight:        height,
		TotalFundedUgnot:     deposit,
		RemainingEscrowUgnot: deposit,
		Status:               status,
		Milestones:           milestones,
		Applications:         make([]*Application, 0),
		Contributors: []*Contribution{
			{
				Sponsor:     patron,
				AmountUgnot: deposit,
				Height:      height,
			},
		},
	}

	quests.Set(q.Key, q)
	totalEscrowedUgnot += deposit
	incQuestCounter(status)
	ensureArbiterProfile(arbiterAddr)

	chain.Emit(
		"QuestCreated",
		"quest_id", strconv.FormatUint(q.ID, 10),
		"patron", patron.String(),
		"arbiter", arbiterAddr.String(),
		"builder", preassignedBuilder.String(),
		"category", cat,
		"deposit_ugnot", strconv.FormatInt(deposit, 10),
		"milestones", strconv.Itoa(len(milestones)),
	)

	return q.ID
}

// TopUpQuest lets any EOA co-sponsor add ugnot to an Open or Active quest.
// Additional funds are allocated proportionally across remaining Pending or
// Submitted milestones with exact dust conservation.
func TopUpQuest(cur realm, questID uint64) {
	sponsor, extra := requireEOAWithDeposit(cur)
	q := getQuestOrPanic(questID)
	if q.Status != QuestOpen && q.Status != QuestActive {
		panic("hearthescrow: only Open or Active quests can be topped up")
	}

	weights := make([]int64, len(q.Milestones))
	eligible := 0
	for i, m := range q.Milestones {
		if m.Status == MilestonePending || m.Status == MilestoneSubmitted {
			weights[i] = m.Bps
			eligible++
		}
	}
	if eligible == 0 {
		panic("hearthescrow: no open milestones left to fund")
	}

	deltas, err := escrowkit.AllocateProportional(extra, weights)
	if err != nil {
		panic(err.Error())
	}
	for i, d := range deltas {
		if d > 0 {
			q.Milestones[i].EscrowUgnot += d
		}
	}

	q.TotalFundedUgnot += extra
	q.RemainingEscrowUgnot += extra
	totalEscrowedUgnot += extra

	// Merge into existing contributor entry if sponsor already contributed.
	merged := false
	for _, c := range q.Contributors {
		if c.Sponsor == sponsor {
			c.AmountUgnot += extra
			c.Height = runtime.ChainHeight()
			merged = true
			break
		}
	}
	if !merged {
		q.Contributors = append(q.Contributors, &Contribution{
			Sponsor:     sponsor,
			AmountUgnot: extra,
			Height:      runtime.ChainHeight(),
		})
	}

	chain.Emit(
		"QuestToppedUp",
		"quest_id", strconv.FormatUint(q.ID, 10),
		"sponsor", sponsor.String(),
		"extra_ugnot", strconv.FormatInt(extra, 10),
		"total_funded_ugnot", strconv.FormatInt(q.TotalFundedUgnot, 10),
	)
}

// ApplyForQuest submits a builder proposal on an Open quest.
func ApplyForQuest(cur realm, questID uint64, pitch string, repoURL string) {
	requireLiveRealm(cur)
	builder := cur.Previous().Address()
	q := getQuestOrPanic(questID)

	if q.Status != QuestOpen {
		panic("hearthescrow: quest is not open for applications")
	}
	if builder == q.Patron || builder == q.Arbiter {
		panic("hearthescrow: patron or arbiter cannot apply as builder")
	}
	if len(q.Applications) >= MaxApplicantsPerQuest {
		panic("hearthescrow: applicant limit reached for this quest")
	}
	for _, app := range q.Applications {
		if app.Builder == builder {
			panic("hearthescrow: builder already applied to this quest")
		}
	}

	cleanPitch := escrowkit.CleanText(pitch, 280)
	if len(cleanPitch) < 5 {
		panic("hearthescrow: pitch must be at least 5 characters")
	}
	validRepo, err := escrowkit.ValidateEvidenceURL(repoURL, true)
	if err != nil {
		panic(err.Error())
	}

	q.Applications = append(q.Applications, &Application{
		Builder:       builder,
		Pitch:         cleanPitch,
		RepoURL:       validRepo,
		AppliedHeight: runtime.ChainHeight(),
	})

	chain.Emit(
		"QuestApplied",
		"quest_id", strconv.FormatUint(q.ID, 10),
		"builder", builder.String(),
	)
}

// AssignBuilder assigns a builder to an Open quest and activates milestone delivery.
func AssignBuilder(cur realm, questID uint64, builderAddr address) {
	requireLiveRealm(cur)
	caller := cur.Previous().Address()
	q := getQuestOrPanic(questID)

	if caller != q.Patron {
		panic("hearthescrow: only patron can assign a builder")
	}
	if q.Status != QuestOpen {
		panic("hearthescrow: quest is not open")
	}
	if !builderAddr.IsValid() {
		panic("hearthescrow: invalid builder address")
	}
	if builderAddr == q.Patron || builderAddr == q.Arbiter {
		panic("hearthescrow: builder must be distinct from patron and arbiter")
	}

	q.Builder = builderAddr
	transitionQuestStatus(q, QuestActive)

	chain.Emit(
		"BuilderAssigned",
		"quest_id", strconv.FormatUint(q.ID, 10),
		"builder", builderAddr.String(),
	)
}

// CancelOpenQuest lets the patron cancel a quest before any builder is assigned,
// refunding 100% of escrowed ugnot pro-rata to every contributor.
func CancelOpenQuest(cur realm, questID uint64) {
	requireLiveRealm(cur)
	caller := cur.Previous().Address()
	q := getQuestOrPanic(questID)

	if caller != q.Patron {
		panic("hearthescrow: only patron can cancel an open quest")
	}
	if q.Status != QuestOpen {
		panic("hearthescrow: only unassigned Open quests can be cancelled")
	}

	refundAmt := q.RemainingEscrowUgnot
	height := runtime.ChainHeight()

	// Effects before Interactions (CEI)
	for _, m := range q.Milestones {
		m.PatronRefundedUgnot = m.EscrowUgnot
		m.Status = MilestoneRefunded
		m.SettledHeight = height
	}
	q.RemainingEscrowUgnot = 0
	totalEscrowedUgnot -= refundAmt
	totalRefundedUgnot += refundAmt
	transitionQuestStatus(q, QuestCancelled)

	// Interaction: pro-rata refund to all contributors
	refundContributors(cur, q, refundAmt)

	chain.Emit(
		"QuestCancelled",
		"quest_id", strconv.FormatUint(q.ID, 10),
		"refunded_ugnot", strconv.FormatInt(refundAmt, 10),
	)
}

// ReclaimExpiredQuest allows the patron or any co-sponsor to reclaim unsubmitted
// (Pending) milestones after DeadlineHeight passes. Submitted or Disputed
// milestones remain protected so delivered work cannot be confiscated.
func ReclaimExpiredQuest(cur realm, questID uint64) int64 {
	requireLiveRealm(cur)
	caller := cur.Previous().Address()
	q := getQuestOrPanic(questID)

	if q.Status != QuestOpen && q.Status != QuestActive {
		panic("hearthescrow: quest is already finalized")
	}
	if runtime.ChainHeight() <= q.DeadlineHeight {
		panic("hearthescrow: quest deadline has not yet passed")
	}

	authorized := caller == q.Patron
	if !authorized {
		for _, c := range q.Contributors {
			if c.Sponsor == caller {
				authorized = true
				break
			}
		}
	}
	if !authorized {
		panic("hearthescrow: only patron or co-sponsor can reclaim expired quest")
	}

	height := runtime.ChainHeight()
	var refundAmt int64
	hasPendingOrInFlight := false
	hasPaid := false

	for _, m := range q.Milestones {
		switch m.Status {
		case MilestonePending:
			refundAmt += m.EscrowUgnot
			m.PatronRefundedUgnot = m.EscrowUgnot
			m.Status = MilestoneRefunded
			m.SettledHeight = height
		case MilestoneSubmitted, MilestoneDisputed:
			hasPendingOrInFlight = true
		case MilestonePaid, MilestoneResolved:
			hasPaid = true
		}
	}
	if refundAmt == 0 {
		panic("hearthescrow: no pending milestones available to reclaim")
	}

	// Effects before Interactions (CEI)
	q.RemainingEscrowUgnot -= refundAmt
	totalEscrowedUgnot -= refundAmt
	totalRefundedUgnot += refundAmt
	if !hasPendingOrInFlight {
		if hasPaid {
			transitionQuestStatus(q, QuestCompleted)
		} else {
			transitionQuestStatus(q, QuestExpired)
		}
	}

	// Interaction
	refundContributors(cur, q, refundAmt)

	chain.Emit(
		"QuestReclaimed",
		"quest_id", strconv.FormatUint(q.ID, 10),
		"caller", caller.String(),
		"refunded_ugnot", strconv.FormatInt(refundAmt, 10),
	)

	return refundAmt
}
