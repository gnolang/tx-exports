// Package tavernbounty implements TavernBounty: an on-chain milestone quest and
// bounty escrow realm for Gno.land guilds, DAOs, and open-source builders.
//
// Security highlights (Gno v1.8.0):
//   - Direct user-call enforcement (`cur.Previous().IsUserCall()`) on all
//     payable entrypoints reading `unsafe.OriginSend()`, preventing cross-realm
//     phantom-payment drains.
//   - Ephemeral capability discipline: `banker.NewBanker(BankerTypeRealmSend, cur)`
//     is constructed on demand and never persisted in realm state.
//   - Strict Checks-Effects-Interactions: quest and milestone state updates
//     complete before any `SendCoins` transfer.
//   - Full `p/nt/markdown/sanitize/v0` escaping on all user strings rendered to
//     gnoweb, plus URL scheme validation on deliverables.
package tavernbounty

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	steward          address = "g1s83h87n37kdfay2sl3nw29jlc22lvfvcggam7r"
	questSeq         seqid.ID
	quests           = avl.NewTree() // seqid.ID.String() -> *Quest
	profiles         = avl.NewTree() // address.String() -> *GuildProfile
	totalEscrow      int64
	totalVolumePaid  int64
	totalQuestsCount int
)

func getOrCreateProfile(addr address) *GuildProfile {
	key := addr.String()
	if raw := profiles.Get(key); raw != nil {
		return raw.(*GuildProfile)
	}
	p := &GuildProfile{
		Address:      addr,
		LastActiveAt: time.Now(),
	}
	profiles.Set(key, p)
	return p
}

func mustGetQuest(questID string) *Quest {
	id, err := seqid.FromString(strings.TrimSpace(questID))
	if err != nil {
		panic("invalid quest ID: " + questID)
	}
	raw := quests.Get(id.String())
	if raw == nil {
		panic("quest not found: " + questID)
	}
	return raw.(*Quest)
}

func requireValidSentUGNOT(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("payable action requires direct user call (maketx call)")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != DenomUGNOT || sent[0].Amount <= 0 {
		panic("must attach positive ugnot coins only")
	}
	return sent[0].Amount
}

func validateText(label, val string, maxLen int) string {
	clean := strings.TrimSpace(sanitize.StripBidiAndZeroWidth(sanitize.NormalizeBreaks(val)))
	if clean == "" {
		panic(label + " cannot be empty")
	}
	if len(clean) > maxLen {
		panic(ufmt.Sprintf("%s exceeds max length of %d bytes", label, maxLen))
	}
	return clean
}

// PostQuest creates a new ugnot-escrowed multi-milestone quest on the Tavern board.
//
// milestoneSpecs uses semicolon-separated "Title:ugnotAmount" pairs, e.g.:
//
//	"Architecture Spec:200000;Core Implementation:500000;Tests & Docs:300000"
//
// The sum of all milestone amounts must exactly equal the ugnot attached via -send.
func PostQuest(
	cur realm,
	title string,
	summary string,
	category string,
	milestoneSpecs string,
	claimTimeoutHours int64,
	arbiter address,
) string {
	amount := requireValidSentUGNOT(cur)
	patron := cur.Previous().Address()

	cleanTitle := validateText("title", title, MaxTitleLen)
	cleanSummary := validateText("summary", summary, MaxSummaryLen)
	cleanCat := strings.TrimSpace(sanitize.StripBidiAndZeroWidth(category))
	if cleanCat == "" {
		cleanCat = "Engineering"
	}
	if len(cleanCat) > 40 {
		panic("category exceeds max length of 40 bytes")
	}

	if claimTimeoutHours == 0 {
		claimTimeoutHours = 72
	}
	if claimTimeoutHours < MinTimeoutHours || claimTimeoutHours > MaxTimeoutHours {
		panic(ufmt.Sprintf("claimTimeoutHours must be between %d and %d", MinTimeoutHours, MaxTimeoutHours))
	}

	milestones, sum := parseMilestones(milestoneSpecs)
	if sum != amount {
		panic(ufmt.Sprintf("sent %dugnot does not match milestone sum %dugnot", amount, sum))
	}

	resolvedArbiter := arbiter
	if resolvedArbiter == "" {
		resolvedArbiter = steward
	}
	if !resolvedArbiter.IsValid() {
		panic("invalid arbiter address")
	}

	nextID := questSeq.Next()
	idStr := nextID.String()
	now := time.Now()

	q := &Quest{
		ID:              idStr,
		SeqNum:          uint64(nextID),
		Title:           cleanTitle,
		Summary:         cleanSummary,
		Category:        cleanCat,
		Patron:          patron,
		Arbiter:         resolvedArbiter,
		Status:          StatusOpen,
		TotalEscrow:     amount,
		RemainingEscrow: amount,
		ClaimTimeout:    time.Duration(claimTimeoutHours) * time.Hour,
		CreatedAt:       now,
		UpdatedAt:       now,
		Milestones:      milestones,
		Sponsors: []SponsorContribution{
			{
				Sponsor: patron,
				Amount:  amount,
				Note:    "Initial quest escrow",
				AddedAt: now,
			},
		},
	}

	quests.Set(idStr, q)
	totalEscrow += amount
	totalQuestsCount++

	prof := getOrCreateProfile(patron)
	prof.QuestsPosted++
	prof.TotalSponsored += amount
	prof.LastActiveAt = now

	chain.Emit(
		"QuestPosted",
		"quest_id", idStr,
		"patron", patron.String(),
		"escrow_ugnot", strconv.FormatInt(amount, 10),
		"milestones", strconv.Itoa(len(milestones)),
		"category", cleanCat,
	)

	return idStr
}

// SponsorQuest allows any community member to crowd-fund extra ugnot into an
// open or active quest. Added funds are distributed pro-rata across all unpaid
// milestones (remainder goes to the final unpaid milestone so zero ugnot is lost).
func SponsorQuest(cur realm, questID string, note string) {
	amount := requireValidSentUGNOT(cur)
	sponsor := cur.Previous().Address()
	q := mustGetQuest(questID)

	if q.Status != StatusOpen && q.Status != StatusActive {
		panic("can only sponsor OPEN or ACTIVE quests")
	}

	cleanNote := strings.TrimSpace(sanitize.StripBidiAndZeroWidth(sanitize.NormalizeBreaks(note)))
	if len(cleanNote) > MaxNoteLen {
		panic("sponsor note too long")
	}

	var unpaid []*Milestone
	var unpaidSum int64
	for _, m := range q.Milestones {
		if m.Status != MilestoneApproved {
			unpaid = append(unpaid, m)
			unpaidSum += m.Reward
		}
	}
	if len(unpaid) == 0 || unpaidSum <= 0 {
		panic("no unpaid milestones left to sponsor")
	}

	// Pro-rata distribution across unpaid milestones with exact conservation.
	var distributed int64
	for i, m := range unpaid {
		var share int64
		if i == len(unpaid)-1 {
			share = amount - distributed
		} else {
			share = (amount * m.Reward) / unpaidSum
		}
		m.Reward += share
		distributed += share
	}

	now := time.Now()
	q.TotalEscrow += amount
	q.RemainingEscrow += amount
	q.UpdatedAt = now
	q.Sponsors = append(q.Sponsors, SponsorContribution{
		Sponsor: sponsor,
		Amount:  amount,
		Note:    cleanNote,
		AddedAt: now,
	})
	totalEscrow += amount

	prof := getOrCreateProfile(sponsor)
	prof.TotalSponsored += amount
	prof.LastActiveAt = now

	chain.Emit(
		"QuestSponsored",
		"quest_id", q.ID,
		"sponsor", sponsor.String(),
		"added_ugnot", strconv.FormatInt(amount, 10),
		"new_total_ugnot", strconv.FormatInt(q.TotalEscrow, 10),
	)
}

// ClaimQuest assigns an OPEN quest to the calling builder and starts the
// anti-squatting claim deadline.
func ClaimQuest(cur realm, questID string) {
	caller := cur.Previous().Address()
	q := mustGetQuest(questID)

	if q.Status != StatusOpen {
		panic("quest is not OPEN")
	}
	if caller == q.Patron {
		panic("patron cannot claim their own quest")
	}

	now := time.Now()
	q.Adventurer = caller
	q.Status = StatusActive
	q.ClaimedAt = now
	q.UpdatedAt = now

	prof := getOrCreateProfile(caller)
	prof.LastActiveAt = now

	chain.Emit(
		"QuestClaimed",
		"quest_id", q.ID,
		"adventurer", caller.String(),
		"deadline_unix", strconv.FormatInt(q.Deadline().Unix(), 10),
	)
}

// AbandonQuest lets the active adventurer voluntarily release an unstarted
// quest back to OPEN status if no milestones have been approved or disputed.
func AbandonQuest(cur realm, questID string) {
	caller := cur.Previous().Address()
	q := mustGetQuest(questID)

	if q.Status != StatusActive {
		panic("quest is not ACTIVE")
	}
	if caller != q.Adventurer {
		panic("only the assigned adventurer can abandon this quest")
	}
	for _, m := range q.Milestones {
		if m.Status == MilestoneApproved || m.Status == MilestoneDisputed {
			panic("cannot abandon quest with approved or disputed milestones")
		}
	}

	for _, m := range q.Milestones {
		m.Status = MilestonePending
		m.DeliverableURL = ""
		m.SubmissionNote = ""
	}
	q.Adventurer = ""
	q.Status = StatusOpen
	q.ClaimedAt = time.Time{}
	q.UpdatedAt = time.Now()

	chain.Emit("QuestAbandoned", "quest_id", q.ID, "previous_adventurer", caller.String())
}

// ReclaimStaleQuest protects against bounty squatting: if an adventurer claims
// a quest and lets the claim deadline expire without any pending submission or
// approved milestone, anyone may reopen the quest for active builders.
func ReclaimStaleQuest(cur realm, questID string) {
	q := mustGetQuest(questID)
	if q.Status != StatusActive {
		panic("quest is not ACTIVE")
	}
	if time.Now().Before(q.Deadline()) {
		panic("claim deadline has not expired yet")
	}
	for _, m := range q.Milestones {
		if m.Status == MilestoneSubmitted || m.Status == MilestoneDisputed || m.Status == MilestoneApproved {
			panic("quest has active submissions or completed work; cannot reclaim as stale")
		}
	}

	prev := q.Adventurer
	q.Adventurer = ""
	q.Status = StatusOpen
	q.ClaimedAt = time.Time{}
	q.UpdatedAt = time.Now()

	chain.Emit("QuestReclaimed", "quest_id", q.ID, "evicted_adventurer", prev.String())
}

// SubmitMilestone lets the assigned adventurer submit proof of work (a validated
// https/http deliverable URL plus implementation notes) for a PENDING milestone.
func SubmitMilestone(cur realm, questID string, milestoneIdx int, deliverableURL string, notes string) {
	caller := cur.Previous().Address()
	q := mustGetQuest(questID)

	if q.Status != StatusActive {
		panic("quest is not ACTIVE")
	}
	if caller != q.Adventurer {
		panic("only the assigned adventurer can submit milestones")
	}
	if milestoneIdx < 0 || milestoneIdx >= len(q.Milestones) {
		panic("milestone index out of range")
	}

	m := q.Milestones[milestoneIdx]
	if m.Status != MilestonePending {
		panic("milestone is not PENDING")
	}

	safeURL := sanitize.URL(strings.TrimSpace(deliverableURL))
	if safeURL == "" {
		panic("deliverableURL must be a valid http(s) URL")
	}
	cleanNotes := validateText("notes", notes, MaxNoteLen)

	now := time.Now()
	m.Status = MilestoneSubmitted
	m.DeliverableURL = safeURL
	m.SubmissionNote = cleanNotes
	m.SubmittedAt = now
	q.UpdatedAt = now

	chain.Emit(
		"MilestoneSubmitted",
		"quest_id", q.ID,
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"adventurer", caller.String(),
		"deliverable", safeURL,
	)
}

func settleMilestonePayout(cur realm, q *Quest, m *Milestone, note string) {
	payout := m.Reward
	if payout <= 0 || q.RemainingEscrow < payout {
		panic("insufficient quest escrow for milestone payout")
	}

	// Checks-Effects-Interactions: mutate all state BEFORE transferring coins.
	now := time.Now()
	m.Status = MilestoneApproved
	m.ResolutionNote = note
	m.ResolvedAt = now

	q.RemainingEscrow -= payout
	q.PaidOut += payout
	q.UpdatedAt = now
	totalEscrow -= payout
	totalVolumePaid += payout

	adv := getOrCreateProfile(q.Adventurer)
	adv.MilestonesPaid++
	adv.TotalEarned += payout
	adv.XP += 25 // 25 XP per approved milestone
	adv.LastActiveAt = now

	allApproved := true
	for _, item := range q.Milestones {
		if item.Status != MilestoneApproved {
			allApproved = false
			break
		}
	}
	if allApproved {
		q.Status = StatusCompleted
		adv.QuestsCompleted++
		adv.XP += 50 // +50 completion bonus XP
	}

	// Ephemeral realm banker — never persisted across calls.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), q.Adventurer, chain.Coins{{Denom: DenomUGNOT, Amount: payout}})
}

// ApproveMilestone allows the quest patron to approve a submitted milestone and
// atomically release its escrowed ugnot to the adventurer.
func ApproveMilestone(cur realm, questID string, milestoneIdx int) {
	caller := cur.Previous().Address()
	q := mustGetQuest(questID)

	if q.Status != StatusActive {
		panic("quest is not ACTIVE")
	}
	if caller != q.Patron {
		panic("only the quest patron can approve milestones")
	}
	if milestoneIdx < 0 || milestoneIdx >= len(q.Milestones) {
		panic("milestone index out of range")
	}

	m := q.Milestones[milestoneIdx]
	if m.Status != MilestoneSubmitted {
		panic("milestone must be SUBMITTED before approval")
	}

	settleMilestonePayout(cur, q, m, "Approved by patron")

	chain.Emit(
		"MilestoneApproved",
		"quest_id", q.ID,
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"adventurer", q.Adventurer.String(),
		"payout_ugnot", strconv.FormatInt(m.Reward, 10),
		"quest_status", string(q.Status),
	)
}

// OpenDispute lets either the patron or the adventurer escalate a SUBMITTED
// milestone to the quest's designated arbiter.
func OpenDispute(cur realm, questID string, milestoneIdx int, reason string) {
	caller := cur.Previous().Address()
	q := mustGetQuest(questID)

	if q.Status != StatusActive {
		panic("quest is not ACTIVE")
	}
	if caller != q.Patron && caller != q.Adventurer {
		panic("only patron or adventurer can open a dispute")
	}
	if milestoneIdx < 0 || milestoneIdx >= len(q.Milestones) {
		panic("milestone index out of range")
	}

	m := q.Milestones[milestoneIdx]
	if m.Status != MilestoneSubmitted {
		panic("only a SUBMITTED milestone can be disputed")
	}

	m.Status = MilestoneDisputed
	m.DisputeReason = validateText("reason", reason, MaxNoteLen)
	q.UpdatedAt = time.Now()

	chain.Emit(
		"MilestoneDisputed",
		"quest_id", q.ID,
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"opened_by", caller.String(),
		"arbiter", q.Arbiter.String(),
	)
}

// ResolveDispute lets the quest's designated arbiter settle a DISPUTED milestone,
// either releasing the escrowed ugnot to the adventurer or returning the
// milestone to PENDING for revision.
func ResolveDispute(cur realm, questID string, milestoneIdx int, payAdventurer bool, resolutionNote string) {
	caller := cur.Previous().Address()
	q := mustGetQuest(questID)

	if q.Status != StatusActive {
		panic("quest is not ACTIVE")
	}
	if caller != q.Arbiter {
		panic("only the designated quest arbiter can resolve disputes")
	}
	if milestoneIdx < 0 || milestoneIdx >= len(q.Milestones) {
		panic("milestone index out of range")
	}

	m := q.Milestones[milestoneIdx]
	if m.Status != MilestoneDisputed {
		panic("milestone is not DISPUTED")
	}

	cleanNote := validateText("resolutionNote", resolutionNote, MaxNoteLen)
	if payAdventurer {
		settleMilestonePayout(cur, q, m, "Arbiter ruled in favor of adventurer: "+cleanNote)
	} else {
		m.Status = MilestonePending
		m.ResolutionNote = "Arbiter requested revision: " + cleanNote
		m.ResolvedAt = time.Now()
		q.UpdatedAt = m.ResolvedAt
	}

	chain.Emit(
		"DisputeResolved",
		"quest_id", q.ID,
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"pay_adventurer", strconv.FormatBool(payAdventurer),
		"arbiter", caller.String(),
	)
}

// CancelAndRefundQuest allows the patron to cancel an OPEN quest with zero paid
// milestones and atomically refund every contributor (patron + all crowd-sponsors)
// their exact escrowed ugnot.
func CancelAndRefundQuest(cur realm, questID string) {
	caller := cur.Previous().Address()
	q := mustGetQuest(questID)

	if q.Status != StatusOpen {
		panic("can only cancel an OPEN (unclaimed) quest")
	}
	if caller != q.Patron {
		panic("only the quest patron can cancel and refund")
	}
	if q.PaidOut != 0 {
		panic("cannot cancel quest after partial payouts")
	}

	refundTotal := q.RemainingEscrow
	if refundTotal <= 0 {
		panic("no remaining escrow to refund")
	}

	// Checks-Effects-Interactions: finalize state first.
	q.Status = StatusCancelled
	q.RemainingEscrow = 0
	q.UpdatedAt = time.Now()
	totalEscrow -= refundTotal

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pkgAddr := cur.Address()
	for _, s := range q.Sponsors {
		if s.Amount > 0 {
			b.SendCoins(pkgAddr, s.Sponsor, chain.Coins{{Denom: DenomUGNOT, Amount: s.Amount}})
		}
	}

	chain.Emit(
		"QuestRefunded",
		"quest_id", q.ID,
		"patron", q.Patron.String(),
		"refunded_ugnot", strconv.FormatInt(refundTotal, 10),
		"contributors", strconv.Itoa(len(q.Sponsors)),
	)
}

// Read-only exported accessors for cross-realm composability.
func TotalEscrowLocked() int64 { return totalEscrow }
func TotalVolumePaid() int64   { return totalVolumePaid }
func QuestCount() int          { return totalQuestsCount }
func Steward() address         { return steward }
