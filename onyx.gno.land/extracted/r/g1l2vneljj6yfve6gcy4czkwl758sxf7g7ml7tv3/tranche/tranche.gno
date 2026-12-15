// Package tranche implements an on-chain programmable grant, contractor payroll,
// and milestone treasury realm for Gno.land.
//
// Security invariants enforced on every call:
//   - Strict cur.Previous() caller authentication (never vulnerable OriginCaller auth).
//   - Direct user-call (cur.Previous().IsUserCall()) checks before reading unsafe.OriginSend().
//   - Ephemeral BankerTypeRealmSend instances (never persisted in realm state).
//   - Checks-Effects-Interactions on every coin transfer.
//   - Exact conservation: totalDeposited == totalClaimed + totalRefunded + totalLocked.
package tranche

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1l2vneljj6yfve6gcy4czkwl758sxf7g7ml7tv3/tranchemath"
)

var (
	nextGrantID    uint64 = 1
	grantsByID            = make(map[uint64]*Grant)
	grantIDs       []uint64
	auditLog       []AuditEntry
	totalDeposited int64
	totalClaimed   int64
	totalRefunded  int64
)

func mustGrant(id uint64) *Grant {
	g, ok := grantsByID[id]
	if !ok || g == nil {
		panic("grant not found: " + strconv.FormatUint(id, 10))
	}
	return g
}

func appendAudit(grantID uint64, action string, actor address, amount int64, note string) {
	entry := AuditEntry{
		Height:  runtime.ChainHeight(),
		GrantID: grantID,
		Action:  action,
		Actor:   actor,
		Amount:  amount,
		Note:    sanitizeInline(note, MaxNoteLen),
	}
	auditLog = append(auditLog, entry)
	if len(auditLog) > MaxAuditEntries {
		auditLog = auditLog[len(auditLog)-MaxAuditEntries:]
	}
}

func totalLocked() int64 {
	return totalDeposited - totalClaimed - totalRefunded
}

// CreateGrant funds a new hybrid continuous-stream + milestone-gated ugnot grant.
// Attach exact ugnot equal to streamAmount + sum(milestones) via -send.
// If startHeight == 0, it defaults to the current block height.
// If cliffHeight == 0, it defaults to startHeight (no cliff delay).
func CreateGrant(
	cur realm,
	recipient address,
	arbiter address,
	title string,
	summary string,
	startHeight int64,
	cliffHeight int64,
	endHeight int64,
	streamAmount int64,
	milestonesSpec string,
) uint64 {
	// Require a direct user MsgCall so OriginSend accurately describes coins
	// credited to this realm by the caller's send envelope.
	if !cur.Previous().IsUserCall() {
		panic("CreateGrant requires a direct user call")
	}

	sponsor := cur.Previous().Address()
	if !recipient.IsValid() {
		panic("invalid recipient address")
	}
	if recipient == sponsor {
		panic("recipient cannot be the same as sponsor")
	}
	if arbiter != "" {
		if !arbiter.IsValid() {
			panic("invalid arbiter address")
		}
		if arbiter == sponsor || arbiter == recipient {
			panic("arbiter must be distinct from sponsor and recipient")
		}
	}

	cleanTitle := sanitizeInline(title, MaxTitleLen)
	if cleanTitle == "" {
		panic("grant title cannot be empty")
	}
	cleanSummary := sanitizeInline(summary, MaxSummaryLen)

	now := runtime.ChainHeight()
	if startHeight == 0 {
		startHeight = now
	}
	if cliffHeight == 0 {
		cliffHeight = startHeight
	}
	if streamAmount == 0 && endHeight == 0 {
		endHeight = startHeight
	}

	sched := tranchemath.Schedule{
		StreamAmount: streamAmount,
		StartHeight:  startHeight,
		CliffHeight:  cliffHeight,
		EndHeight:    endHeight,
	}
	if errMsg := tranchemath.ValidateSchedule(sched); errMsg != "" {
		panic(errMsg)
	}

	milestones, milestonesTotal := parseMilestonesSpec(milestonesSpec)
	expectedTotal := streamAmount + milestonesTotal
	if expectedTotal <= 0 {
		panic("grant must fund a positive stream amount or at least one milestone")
	}

	// Verify exact ugnot deposit arrived in this call and is backed by live realm balance.
	sentCoins := unsafe.OriginSend()
	if len(sentCoins) != 1 || sentCoins[0].Denom != UgnotDenom {
		panic("exact ugnot deposit required (no foreign denominations)")
	}
	sentAmt := sentCoins[0].Amount
	if sentAmt != expectedTotal {
		panic("sent ugnot (" + strconv.FormatInt(sentAmt, 10) +
			") must equal stream + milestones (" + strconv.FormatInt(expectedTotal, 10) + ")")
	}
	ro := banker.NewReadonlyBanker()
	realmBal := ro.GetCoin(cur.Address(), UgnotDenom)
	if realmBal < totalLocked()+expectedTotal {
		panic("insufficient realm balance backing deposit")
	}

	id := nextGrantID
	nextGrantID++

	g := &Grant{
		ID:              id,
		Title:           cleanTitle,
		Summary:         cleanSummary,
		Sponsor:         sponsor,
		Recipient:       recipient,
		Arbiter:         arbiter,
		Schedule:        sched,
		Milestones:      milestones,
		MilestonesTotal: milestonesTotal,
		Status:          StatusActive,
		CreatedHeight:   now,
	}
	grantsByID[id] = g
	grantIDs = append(grantIDs, id)
	totalDeposited += expectedTotal

	appendAudit(id, "CREATED", sponsor, expectedTotal, cleanTitle)
	chain.Emit(
		"GrantCreated",
		"grant_id", strconv.FormatUint(id, 10),
		"sponsor", sponsor.String(),
		"recipient", recipient.String(),
		"arbiter", arbiter.String(),
		"deposited_ugnot", strconv.FormatInt(expectedTotal, 10),
		"stream_ugnot", strconv.FormatInt(streamAmount, 10),
		"milestones_ugnot", strconv.FormatInt(milestonesTotal, 10),
	)
	return id
}

// SubmitProof lets the Recipient attach a SHA-256 deliverable commitment and note
// to a pending milestone for Sponsor or Arbiter review.
func SubmitProof(cur realm, grantID uint64, milestoneIdx int, proofHash string, note string) {
	caller := cur.Previous().Address()
	g := mustGrant(grantID)
	if caller != g.Recipient {
		panic("only grant recipient may submit milestone proof")
	}
	if g.Status != StatusActive && g.Status != StatusPaused {
		panic("cannot submit proof on grant with status " + g.Status)
	}
	if milestoneIdx < 0 || milestoneIdx >= len(g.Milestones) {
		panic("milestone index out of range")
	}
	m := g.Milestones[milestoneIdx]
	if m.Status == MilestoneApproved || m.Status == MilestoneCancelled {
		panic("milestone already finalized: " + m.Status)
	}
	hashNorm := strings.ToLower(strings.TrimSpace(proofHash))
	if !isValidHexSHA256(hashNorm) {
		panic("proofHash must be a 64-character hex SHA-256 digest")
	}
	m.ProofHash = hashNorm
	m.ProofNote = sanitizeInline(note, MaxNoteLen)
	m.SubmittedAt = runtime.ChainHeight()
	m.Status = MilestoneSubmitted

	appendAudit(grantID, "PROOF_SUBMITTED", caller, m.Amount, m.Title+" ("+hashNorm[:12]+")")
	chain.Emit(
		"ProofSubmitted",
		"grant_id", strconv.FormatUint(grantID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"proof_hash", hashNorm,
		"recipient", caller.String(),
	)
}

// ApproveMilestone allows the Sponsor (or designated Arbiter) to approve a milestone,
// unlocking its ugnot tranche immediately for Recipient claiming.
func ApproveMilestone(cur realm, grantID uint64, milestoneIdx int) {
	caller := cur.Previous().Address()
	g := mustGrant(grantID)
	isAuthorized := caller == g.Sponsor || (g.Arbiter != "" && caller == g.Arbiter)
	if !isAuthorized {
		panic("only sponsor or arbiter may approve milestones")
	}
	if g.Status != StatusActive && g.Status != StatusPaused {
		panic("cannot approve milestone on grant with status " + g.Status)
	}
	if milestoneIdx < 0 || milestoneIdx >= len(g.Milestones) {
		panic("milestone index out of range")
	}
	m := g.Milestones[milestoneIdx]
	if m.Status == MilestoneApproved {
		panic("milestone already approved")
	}
	if m.Status == MilestoneCancelled {
		panic("milestone was cancelled")
	}
	m.Status = MilestoneApproved
	m.ApprovedAt = runtime.ChainHeight()
	m.ApprovedBy = caller
	g.MilestonesApproved += m.Amount

	appendAudit(grantID, "MILESTONE_APPROVED", caller, m.Amount, m.Title)
	chain.Emit(
		"MilestoneApproved",
		"grant_id", strconv.FormatUint(grantID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"amount_ugnot", strconv.FormatInt(m.Amount, 10),
		"approver", caller.String(),
	)
}

// Claim transfers all currently vested stream ugnot + approved milestone ugnot
// owed to the Recipient in a single atomic Checks-Effects-Interactions transfer.
func Claim(cur realm, grantID uint64) int64 {
	caller := cur.Previous().Address()
	g := mustGrant(grantID)
	if caller != g.Recipient {
		panic("only grant recipient may claim funds")
	}
	if g.Status != StatusActive && g.Status != StatusPaused {
		panic("grant is not claimable in status " + g.Status)
	}

	now := runtime.ChainHeight()
	st := tranchemath.ComputeSettlement(
		g.Schedule,
		now,
		g.EffectivePausedBlocks(now),
		g.MilestonesTotal,
		g.MilestonesApproved,
		g.Claimed,
	)
	if st.ClaimableNow <= 0 {
		panic("nothing claimable at current block height")
	}
	payout := st.ClaimableNow

	// Effects before interactions: update accounting first.
	g.Claimed += payout
	totalClaimed += payout
	if g.Claimed == g.TotalDeposited() {
		g.Status = StatusCompleted
		g.Paused = false
		g.ClosedHeight = now
	}

	// Ephemeral RealmSend banker — never persisted.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), g.Recipient, chain.NewCoins(chain.NewCoin(UgnotDenom, payout)))

	appendAudit(grantID, "CLAIMED", caller, payout, g.Title)
	chain.Emit(
		"GrantClaimed",
		"grant_id", strconv.FormatUint(grantID, 10),
		"recipient", caller.String(),
		"amount_ugnot", strconv.FormatInt(payout, 10),
		"total_claimed_ugnot", strconv.FormatInt(g.Claimed, 10),
		"status", g.Status,
	)
	return payout
}

// PauseStream pauses linear block-height accrual on an active streaming grant.
// Already-vested stream funds and approved milestones remain claimable.
func PauseStream(cur realm, grantID uint64) {
	caller := cur.Previous().Address()
	g := mustGrant(grantID)
	if caller != g.Sponsor {
		panic("only sponsor may pause stream")
	}
	if g.Status != StatusActive {
		panic("grant must be ACTIVE to pause")
	}
	if g.Schedule.StreamAmount <= 0 {
		panic("grant has no continuous stream to pause")
	}
	g.Paused = true
	g.PausedAt = runtime.ChainHeight()
	g.Status = StatusPaused

	appendAudit(grantID, "PAUSED", caller, 0, g.Title)
	chain.Emit("GrantPaused", "grant_id", strconv.FormatUint(grantID, 10), "sponsor", caller.String())
}

// ResumeStream resumes a paused stream, shifting the remaining vesting schedule
// forward by the exact number of blocks spent paused.
func ResumeStream(cur realm, grantID uint64) {
	caller := cur.Previous().Address()
	g := mustGrant(grantID)
	if caller != g.Sponsor {
		panic("only sponsor may resume stream")
	}
	if g.Status != StatusPaused || !g.Paused {
		panic("grant is not paused")
	}
	now := runtime.ChainHeight()
	if now > g.PausedAt {
		g.PausedBlocks += now - g.PausedAt
	}
	g.Paused = false
	g.PausedAt = 0
	g.Status = StatusActive

	appendAudit(grantID, "RESUMED", caller, 0, g.Title)
	chain.Emit(
		"GrantResumed",
		"grant_id", strconv.FormatUint(grantID, 10),
		"paused_blocks_total", strconv.FormatInt(g.PausedBlocks, 10),
	)
}

// CancelGrant settles an active or paused grant fairly:
//   - Recipient receives 100% of accrued vested stream + approved milestones owed.
//   - Sponsor receives only the unvested stream + unapproved milestone remainder.
// Cannot be invoked while a grant is DISPUTED (arbiter has sole jurisdiction).
func CancelGrant(cur realm, grantID uint64) (int64, int64) {
	caller := cur.Previous().Address()
	g := mustGrant(grantID)
	if caller != g.Sponsor {
		panic("only sponsor may cancel grant")
	}
	if g.Status != StatusActive && g.Status != StatusPaused {
		panic("cannot cancel grant in status " + g.Status)
	}

	now := runtime.ChainHeight()
	st := tranchemath.ComputeSettlement(
		g.Schedule,
		now,
		g.EffectivePausedBlocks(now),
		g.MilestonesTotal,
		g.MilestonesApproved,
		g.Claimed,
	)
	toRecipient := st.ClaimableNow
	toSponsor := st.RefundableOnCancel

	// Effects before interactions
	if g.Paused && now > g.PausedAt {
		g.PausedBlocks += now - g.PausedAt
	}
	g.Paused = false
	g.Claimed += toRecipient
	g.Refunded += toSponsor
	totalClaimed += toRecipient
	totalRefunded += toSponsor
	g.Status = StatusCancelled
	g.ClosedHeight = now
	for _, m := range g.Milestones {
		if m.Status != MilestoneApproved {
			m.Status = MilestoneCancelled
		}
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if toRecipient > 0 {
		b.SendCoins(cur.Address(), g.Recipient, chain.NewCoins(chain.NewCoin(UgnotDenom, toRecipient)))
	}
	if toSponsor > 0 {
		b.SendCoins(cur.Address(), g.Sponsor, chain.NewCoins(chain.NewCoin(UgnotDenom, toSponsor)))
	}

	appendAudit(grantID, "CANCELLED", caller, toSponsor,
		"settled recipient="+strconv.FormatInt(toRecipient, 10)+" sponsor="+strconv.FormatInt(toSponsor, 10))
	chain.Emit(
		"GrantCancelled",
		"grant_id", strconv.FormatUint(grantID, 10),
		"recipient_settled_ugnot", strconv.FormatInt(toRecipient, 10),
		"sponsor_refunded_ugnot", strconv.FormatInt(toSponsor, 10),
	)
	return toRecipient, toSponsor
}

// OpenDispute freezes an active or paused grant that has a designated Arbiter,
// preventing unilateral cancellation or withdrawals until the Arbiter rules.
func OpenDispute(cur realm, grantID uint64, reason string) {
	caller := cur.Previous().Address()
	g := mustGrant(grantID)
	if g.Arbiter == "" {
		panic("grant has no designated arbiter")
	}
	if caller != g.Sponsor && caller != g.Recipient {
		panic("only sponsor or recipient may open a dispute")
	}
	if g.Status != StatusActive && g.Status != StatusPaused {
		panic("cannot open dispute on grant in status " + g.Status)
	}
	cleanReason := sanitizeInline(reason, MaxNoteLen)
	if cleanReason == "" {
		panic("dispute reason cannot be empty")
	}
	now := runtime.ChainHeight()
	if !g.Paused {
		g.Paused = true
		g.PausedAt = now
	}
	g.Status = StatusDisputed
	g.DisputeReason = cleanReason
	g.DisputeOpenedBy = caller

	appendAudit(grantID, "DISPUTED", caller, g.LockedBalance(), cleanReason)
	chain.Emit(
		"GrantDisputed",
		"grant_id", strconv.FormatUint(grantID, 10),
		"opened_by", caller.String(),
		"reason", cleanReason,
	)
}

// ResolveDispute lets the designated Arbiter split the remaining locked escrow
// between Recipient (recipientPayout) and Sponsor (locked - recipientPayout)
// with a permanent on-chain ruling transcript.
func ResolveDispute(cur realm, grantID uint64, recipientPayout int64, ruling string) (int64, int64) {
	caller := cur.Previous().Address()
	g := mustGrant(grantID)
	if g.Arbiter == "" || caller != g.Arbiter {
		panic("only designated arbiter may resolve dispute")
	}
	if g.Status != StatusDisputed {
		panic("grant is not in DISPUTED status")
	}
	rem := g.LockedBalance()
	if recipientPayout < 0 || recipientPayout > rem {
		panic("recipient payout must be within [0, locked_balance]")
	}
	cleanRuling := sanitizeInline(ruling, MaxNoteLen)
	if cleanRuling == "" {
		panic("arbiter ruling note cannot be empty")
	}

	sponsorRefund := rem - recipientPayout
	now := runtime.ChainHeight()

	// Effects before interactions
	g.Paused = false
	g.Claimed += recipientPayout
	g.Refunded += sponsorRefund
	totalClaimed += recipientPayout
	totalRefunded += sponsorRefund
	g.Status = StatusResolved
	g.ClosedHeight = now
	g.RulingNote = cleanRuling
	for _, m := range g.Milestones {
		if m.Status != MilestoneApproved {
			m.Status = MilestoneCancelled
		}
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if recipientPayout > 0 {
		b.SendCoins(cur.Address(), g.Recipient, chain.NewCoins(chain.NewCoin(UgnotDenom, recipientPayout)))
	}
	if sponsorRefund > 0 {
		b.SendCoins(cur.Address(), g.Sponsor, chain.NewCoins(chain.NewCoin(UgnotDenom, sponsorRefund)))
	}

	appendAudit(grantID, "RESOLVED", caller, recipientPayout, cleanRuling)
	chain.Emit(
		"DisputeResolved",
		"grant_id", strconv.FormatUint(grantID, 10),
		"arbiter", caller.String(),
		"recipient_ugnot", strconv.FormatInt(recipientPayout, 10),
		"sponsor_ugnot", strconv.FormatInt(sponsorRefund, 10),
	)
	return recipientPayout, sponsorRefund
}

// =========================================================================
// Read-Only Queries (free via ABCI vm/qeval)
// =========================================================================

// HashDeliverable returns the deterministic lowercase SHA-256 hex digest of a
// deliverable payload (URL, release tag, commit hash, or spec text).
func HashDeliverable(payload string) string {
	sum := sha256.Sum256([]byte(strings.TrimSpace(payload)))
	return hex.EncodeToString(sum[:])
}

// EstimateClaimable returns how many ugnot a grant's recipient could claim at atHeight.
// Passing atHeight <= 0 evaluates at the current chain height.
func EstimateClaimable(grantID uint64, atHeight int64) int64 {
	g := mustGrant(grantID)
	if g.Status == StatusCompleted || g.Status == StatusCancelled || g.Status == StatusResolved {
		return 0
	}
	h := atHeight
	if h <= 0 {
		h = runtime.ChainHeight()
	}
	st := tranchemath.ComputeSettlement(
		g.Schedule,
		h,
		g.EffectivePausedBlocks(h),
		g.MilestonesTotal,
		g.MilestonesApproved,
		g.Claimed,
	)
	return st.ClaimableNow
}

// VerifyConservation checks that global accounting sums exactly match individual
// grant states and that the live realm ugnot balance fully backs all locked escrows.
func VerifyConservation() bool {
	var sumDep, sumClaim, sumRef int64
	for _, id := range grantIDs {
		g := grantsByID[id]
		sumDep += g.TotalDeposited()
		sumClaim += g.Claimed
		sumRef += g.Refunded
		if g.Claimed+g.Refunded > g.TotalDeposited() {
			return false
		}
	}
	if sumDep != totalDeposited || sumClaim != totalClaimed || sumRef != totalRefunded {
		return false
	}
	locked := totalLocked()
	if locked < 0 {
		return false
	}
	pkgAddr := chain.PackageAddress("gno.land/r/g1l2vneljj6yfve6gcy4czkwl758sxf7g7ml7tv3/tranche")
	ro := banker.NewReadonlyBanker()
	return ro.GetCoin(pkgAddr, UgnotDenom) >= locked
}

// QueryStatsJSON returns protocol-wide metrics as compact JSON for web clients.
func QueryStatsJSON() string {
	active := 0
	for _, id := range grantIDs {
		st := grantsByID[id].Status
		if st == StatusActive || st == StatusPaused || st == StatusDisputed {
			active++
		}
	}
	solvent := "false"
	if VerifyConservation() {
		solvent = "true"
	}
	return `{"chain_id":` + jsonStr(runtime.ChainID()) +
		`,"height":` + strconv.FormatInt(runtime.ChainHeight(), 10) +
		`,"total_grants":` + strconv.Itoa(len(grantIDs)) +
		`,"active_grants":` + strconv.Itoa(active) +
		`,"deposited_ugnot":` + strconv.FormatInt(totalDeposited, 10) +
		`,"claimed_ugnot":` + strconv.FormatInt(totalClaimed, 10) +
		`,"refunded_ugnot":` + strconv.FormatInt(totalRefunded, 10) +
		`,"locked_ugnot":` + strconv.FormatInt(totalLocked(), 10) +
		`,"solvent":` + solvent + `}`
}

// QueryGrantJSON returns a single grant's complete live state as JSON.
func QueryGrantJSON(grantID uint64) string {
	g := mustGrant(grantID)
	now := runtime.ChainHeight()
	st := tranchemath.ComputeSettlement(
		g.Schedule,
		now,
		g.EffectivePausedBlocks(now),
		g.MilestonesTotal,
		g.MilestonesApproved,
		g.Claimed,
	)
	claimable := st.ClaimableNow
	if g.Status == StatusCompleted || g.Status == StatusCancelled || g.Status == StatusResolved {
		claimable = 0
	}

	var ms strings.Builder
	ms.WriteByte('[')
	for i, m := range g.Milestones {
		if i > 0 {
			ms.WriteByte(',')
		}
		ms.WriteString(`{"idx":` + strconv.Itoa(i) +
			`,"title":` + jsonStr(m.Title) +
			`,"amount_ugnot":` + strconv.FormatInt(m.Amount, 10) +
			`,"status":` + jsonStr(m.Status) +
			`,"proof_hash":` + jsonStr(m.ProofHash) +
			`,"proof_note":` + jsonStr(m.ProofNote) +
			`,"submitted_at":` + strconv.FormatInt(m.SubmittedAt, 10) +
			`,"approved_at":` + strconv.FormatInt(m.ApprovedAt, 10) +
			`,"approved_by":` + jsonStr(m.ApprovedBy.String()) + `}`)
	}
	ms.WriteByte(']')

	return `{"id":` + strconv.FormatUint(g.ID, 10) +
		`,"title":` + jsonStr(g.Title) +
		`,"summary":` + jsonStr(g.Summary) +
		`,"status":` + jsonStr(g.Status) +
		`,"sponsor":` + jsonStr(g.Sponsor.String()) +
		`,"recipient":` + jsonStr(g.Recipient.String()) +
		`,"arbiter":` + jsonStr(g.Arbiter.String()) +
		`,"created_height":` + strconv.FormatInt(g.CreatedHeight, 10) +
		`,"closed_height":` + strconv.FormatInt(g.ClosedHeight, 10) +
		`,"start_height":` + strconv.FormatInt(g.Schedule.StartHeight, 10) +
		`,"cliff_height":` + strconv.FormatInt(g.Schedule.CliffHeight, 10) +
		`,"end_height":` + strconv.FormatInt(g.Schedule.EndHeight, 10) +
		`,"paused_blocks":` + strconv.FormatInt(g.EffectivePausedBlocks(now), 10) +
		`,"stream_ugnot":` + strconv.FormatInt(g.Schedule.StreamAmount, 10) +
		`,"milestones_total_ugnot":` + strconv.FormatInt(g.MilestonesTotal, 10) +
		`,"milestones_approved_ugnot":` + strconv.FormatInt(g.MilestonesApproved, 10) +
		`,"deposited_ugnot":` + strconv.FormatInt(g.TotalDeposited(), 10) +
		`,"stream_vested_ugnot":` + strconv.FormatInt(st.StreamVested, 10) +
		`,"claimed_ugnot":` + strconv.FormatInt(g.Claimed, 10) +
		`,"refunded_ugnot":` + strconv.FormatInt(g.Refunded, 10) +
		`,"claimable_ugnot":` + strconv.FormatInt(claimable, 10) +
		`,"locked_ugnot":` + strconv.FormatInt(g.LockedBalance(), 10) +
		`,"dispute_reason":` + jsonStr(g.DisputeReason) +
		`,"ruling_note":` + jsonStr(g.RulingNote) +
		`,"milestones":` + ms.String() + `}`
}

// QueryGrantsJSON returns the stats object plus all grants in newest-first order.
func QueryGrantsJSON() string {
	var b strings.Builder
	b.WriteString(`{"stats":`)
	b.WriteString(QueryStatsJSON())
	b.WriteString(`,"grants":[`)
	for i := len(grantIDs) - 1; i >= 0; i-- {
		if i < len(grantIDs)-1 {
			b.WriteByte(',')
		}
		b.WriteString(QueryGrantJSON(grantIDs[i]))
	}
	b.WriteString(`]}`)
	return b.String()
}
