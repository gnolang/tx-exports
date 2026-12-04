package tallypact

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	DenomUgnot        = "ugnot"
	MaxMilestones     = 12
	MaxArbiters       = 9
	MinDeadlineBlocks = int64(10)
)

var (
	nextPactID      uint64 = 1
	pacts           []*Pact
	totalLocked     int64
	totalReleased   int64
	totalRefunded   int64
	disputesOpened  int64
	disputesSettled int64
)

// CreatePact locks an exact ugnot deposit inside the realm for a multi-milestone escrow agreement.
// Callers must attach exact ugnot equal to the sum of comma-separated milestoneAmounts via -send.
// Requires a direct EOA user call (cur.Previous().IsUserCall()) and master-key authorization.
func CreatePact(
	cur realm,
	contractor address,
	title string,
	specSummary string,
	milestoneTitlesCSV string,
	milestoneAmountsCSV string,
	arbitersCSV string,
	quorum int,
	deadlineBlocks int64,
	sessionApproveCapUgnot int64,
) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("tallypact: CreatePact requires a direct user call (maketx call)")
	}
	_, _, _, isSession := runtime.GetSessionInfo()
	if isSession {
		panic("tallypact: CreatePact requires master-key authorization (session keys disallowed)")
	}

	client := cur.Previous().Address()
	if !contractor.IsValid() {
		panic("tallypact: invalid contractor address")
	}
	if contractor == client {
		panic("tallypact: client and contractor must be distinct addresses")
	}

	cleanTitle := strings.TrimSpace(title)
	if len(cleanTitle) < 3 || len(cleanTitle) > 120 {
		panic("tallypact: title must be 3..120 characters")
	}
	cleanSpec := strings.TrimSpace(specSummary)
	if len(cleanSpec) > 500 {
		panic("tallypact: specSummary exceeds 500 characters")
	}
	if deadlineBlocks < MinDeadlineBlocks {
		panic("tallypact: deadlineBlocks must be at least 10")
	}
	if sessionApproveCapUgnot < 0 {
		panic("tallypact: sessionApproveCapUgnot cannot be negative")
	}

	titles := splitTrimmed(milestoneTitlesCSV)
	amtParts := splitTrimmed(milestoneAmountsCSV)
	if len(titles) == 0 || len(titles) != len(amtParts) {
		panic("tallypact: milestone titles and amounts must be non-empty and equal length")
	}
	if len(titles) > MaxMilestones {
		panic("tallypact: too many milestones (max 12)")
	}

	milestones := make([]Milestone, len(titles))
	var expectedTotal int64
	for i := range titles {
		if len(titles[i]) == 0 || len(titles[i]) > 80 {
			panic("tallypact: each milestone title must be 1..80 characters")
		}
		amt, err := strconv.ParseInt(amtParts[i], 10, 64)
		if err != nil || amt <= 0 {
			panic("tallypact: every milestone amount must be a positive integer in ugnot")
		}
		if expectedTotal > (1<<62)-amt {
			panic("tallypact: milestone sum overflow")
		}
		expectedTotal += amt
		milestones[i] = Milestone{
			Index:       i,
			Title:       titles[i],
			AmountUgnot: amt,
			Status:      StatusPending,
		}
	}

	arbiters := parseArbiters(arbitersCSV, client, contractor)
	if len(arbiters) == 0 {
		if quorum != 0 {
			panic("tallypact: quorum must be 0 when no arbiters are configured")
		}
	} else {
		if quorum < 1 || quorum > len(arbiters) {
			panic("tallypact: quorum must be between 1 and arbiter count")
		}
	}

	// Verify exact ugnot deposit landed with this call and realm holds sufficient backing.
	sent := unsafe.OriginSend()
	sentUgnot := sent.AmountOf(DenomUgnot)
	if sentUgnot != expectedTotal {
		panic("tallypact: exact ugnot deposit mismatch (sent " + strconv.FormatInt(sentUgnot, 10) + ", expected " + strconv.FormatInt(expectedTotal, 10) + ")")
	}
	if len(sent) != 1 {
		panic("tallypact: only ugnot coin denomination is accepted")
	}

	realmAddr := cur.Address()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(realmAddr, DenomUgnot) < totalLocked+expectedTotal {
		panic("tallypact: vault balance invariant failed")
	}

	nowHeight := runtime.ChainHeight()
	id := nextPactID
	nextPactID++

	p := &Pact{
		ID:                id,
		Title:             cleanTitle,
		SpecSummary:       cleanSpec,
		Client:            client,
		Contractor:        contractor,
		Arbiters:          arbiters,
		Quorum:            quorum,
		TotalDepositUgnot: expectedTotal,
		SessionApproveCap: sessionApproveCapUgnot,
		CreatedHeight:     nowHeight,
		DeadlineHeight:    nowHeight + deadlineBlocks,
		Milestones:        milestones,
	}
	pacts = append(pacts, p)
	totalLocked += expectedTotal

	chain.Emit(
		"PactCreated",
		"pact_id", strconv.FormatUint(id, 10),
		"client", client.String(),
		"contractor", contractor.String(),
		"deposit_ugnot", strconv.FormatInt(expectedTotal, 10),
		"milestones", strconv.Itoa(len(milestones)),
		"quorum", strconv.Itoa(quorum),
		"deadline_height", strconv.FormatInt(p.DeadlineHeight, 10),
	)
	return id
}

// SubmitDeliverable commits an immutable SHA-256 digest and artifact URI for a pending milestone.
// Scoped session keys ARE permitted for routine contractor submissions (recorded in audit trail).
func SubmitDeliverable(
	cur realm,
	pactID uint64,
	milestoneIdx int,
	artifactURI string,
	sha256Hex string,
	notes string,
) {
	if !cur.Previous().IsUserCall() {
		panic("tallypact: direct user call required")
	}
	p, m := mustGetPactMilestone(pactID, milestoneIdx)
	caller := cur.Previous().Address()
	if caller != p.Contractor {
		panic("tallypact: only the designated contractor can submit deliverables")
	}
	if m.Status != StatusPending && m.Status != StatusSubmitted {
		panic("tallypact: milestone is no longer accepting deliverables")
	}

	uri := strings.TrimSpace(artifactURI)
	if len(uri) < 4 || len(uri) > 240 {
		panic("tallypact: artifactURI must be 4..240 characters")
	}
	hashClean := strings.ToLower(strings.TrimSpace(sha256Hex))
	if !isValidSHA256Hex(hashClean) {
		panic("tallypact: sha256Hex must be a valid 64-character hex SHA-256 digest")
	}
	cleanNotes := strings.TrimSpace(notes)
	if len(cleanNotes) > 300 {
		panic("tallypact: notes exceed 300 characters")
	}

	sessionAddr, _, _, isSession := runtime.GetSessionInfo()
	authLabel := "master"
	if isSession {
		authLabel = "session:" + sessionAddr.String()
	}

	m.Status = StatusSubmitted
	m.DeliverableURI = uri
	m.DeliverableHash = hashClean
	m.SubmitNotes = cleanNotes
	m.SubmittedHeight = runtime.ChainHeight()
	m.SubmittedByKey = authLabel

	chain.Emit(
		"DeliverableSubmitted",
		"pact_id", strconv.FormatUint(pactID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"sha256", hashClean,
		"auth", authLabel,
	)
}

// ApproveMilestone atomically releases a milestone's locked ugnot tranche to the contractor.
// Enforces native Gno v1.8.1 session-key guardrails: if signed by a scoped session key,
// milestone amount MUST be <= Pact.SessionApproveCap (and > 0 cap configured).
func ApproveMilestone(cur realm, pactID uint64, milestoneIdx int) {
	if !cur.Previous().IsUserCall() {
		panic("tallypact: direct user call required")
	}
	p, m := mustGetPactMilestone(pactID, milestoneIdx)
	caller := cur.Previous().Address()
	if caller != p.Client {
		panic("tallypact: only the pact client can approve milestones")
	}
	if m.Status != StatusSubmitted {
		panic("tallypact: milestone must be SUBMITTED before approval")
	}

	sessionAddr, _, _, isSession := runtime.GetSessionInfo()
	authLabel := "master"
	if isSession {
		if p.SessionApproveCap == 0 || m.AmountUgnot > p.SessionApproveCap {
			panic("tallypact: milestone amount exceeds pact session-key approval cap; master key required")
		}
		authLabel = "session:" + sessionAddr.String()
	}

	// Checks-Effects-Interactions: update state BEFORE sending coins.
	amt := m.AmountUgnot
	m.Status = StatusApproved
	m.SettledHeight = runtime.ChainHeight()
	m.SettlementNote = "Approved by client (" + authLabel + ")"
	p.ReleasedUgnot += amt
	totalLocked -= amt
	totalReleased += amt

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), p.Contractor, chain.NewCoins(chain.NewCoin(DenomUgnot, amt)))

	chain.Emit(
		"MilestoneApproved",
		"pact_id", strconv.FormatUint(pactID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"amount_ugnot", strconv.FormatInt(amt, 10),
		"recipient", p.Contractor.String(),
		"auth", authLabel,
	)
}

// OpenDispute freezes a submitted milestone for M-of-N arbiter quorum adjudication.
// Requires master-key authorization from either Client or Contractor.
func OpenDispute(cur realm, pactID uint64, milestoneIdx int, reason string) {
	if !cur.Previous().IsUserCall() {
		panic("tallypact: direct user call required")
	}
	_, _, _, isSession := runtime.GetSessionInfo()
	if isSession {
		panic("tallypact: OpenDispute requires master-key authorization")
	}

	p, m := mustGetPactMilestone(pactID, milestoneIdx)
	caller := cur.Previous().Address()
	if caller != p.Client && caller != p.Contractor {
		panic("tallypact: only client or contractor can open a dispute")
	}
	if len(p.Arbiters) == 0 || p.Quorum < 1 {
		panic("tallypact: pact has no arbiters configured")
	}
	if m.Status != StatusSubmitted {
		panic("tallypact: only SUBMITTED milestones can enter dispute")
	}
	cleanReason := strings.TrimSpace(reason)
	if len(cleanReason) < 5 || len(cleanReason) > 300 {
		panic("tallypact: dispute reason must be 5..300 characters")
	}

	m.Status = StatusDisputed
	m.DisputeReason = cleanReason
	m.DisputeOpener = caller
	disputesOpened++

	chain.Emit(
		"DisputeOpened",
		"pact_id", strconv.FormatUint(pactID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"opener", caller.String(),
	)
}

// CastArbiterVote records an arbiter's signed verdict on a disputed milestone.
// The moment releaseVotes >= Quorum or refundVotes >= Quorum, funds settle atomically on-chain.
// Strictly requires master-key authorization (session keys disallowed).
func CastArbiterVote(
	cur realm,
	pactID uint64,
	milestoneIdx int,
	releaseToContractor bool,
	rationale string,
) string {
	if !cur.Previous().IsUserCall() {
		panic("tallypact: direct user call required")
	}
	_, _, _, isSession := runtime.GetSessionInfo()
	if isSession {
		panic("tallypact: CastArbiterVote requires master-key authorization")
	}

	p, m := mustGetPactMilestone(pactID, milestoneIdx)
	caller := cur.Previous().Address()
	if !isArbiter(p, caller) {
		panic("tallypact: caller is not an appointed arbiter for this pact")
	}
	if m.Status != StatusDisputed {
		panic("tallypact: milestone is not in DISPUTED state")
	}
	for _, v := range m.Votes {
		if v.Arbiter == caller {
			panic("tallypact: arbiter has already voted on this milestone")
		}
	}

	cleanRat := strings.TrimSpace(rationale)
	if len(cleanRat) < 4 || len(cleanRat) > 240 {
		panic("tallypact: rationale must be 4..240 characters")
	}

	nowHeight := runtime.ChainHeight()
	m.Votes = append(m.Votes, ArbiterVote{
		Arbiter:             caller,
		ReleaseToContractor: releaseToContractor,
		Rationale:           cleanRat,
		Height:              nowHeight,
	})

	releaseCount := 0
	refundCount := 0
	for _, v := range m.Votes {
		if v.ReleaseToContractor {
			releaseCount++
		} else {
			refundCount++
		}
	}

	chain.Emit(
		"ArbiterVoteCast",
		"pact_id", strconv.FormatUint(pactID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"arbiter", caller.String(),
		"release", strconv.FormatBool(releaseToContractor),
		"release_tally", strconv.Itoa(releaseCount),
		"refund_tally", strconv.Itoa(refundCount),
	)

	amt := m.AmountUgnot
	if releaseCount >= p.Quorum {
		m.Status = StatusResolvedRelease
		m.SettledHeight = nowHeight
		m.SettlementNote = "Quorum verdict (" + strconv.Itoa(releaseCount) + "/" + strconv.Itoa(p.Quorum) + "): released to contractor"
		p.ReleasedUgnot += amt
		totalLocked -= amt
		totalReleased += amt
		disputesSettled++

		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), p.Contractor, chain.NewCoins(chain.NewCoin(DenomUgnot, amt)))

		chain.Emit(
			"DisputeSettled",
			"pact_id", strconv.FormatUint(pactID, 10),
			"milestone_idx", strconv.Itoa(milestoneIdx),
			"outcome", "RELEASE_TO_CONTRACTOR",
			"amount_ugnot", strconv.FormatInt(amt, 10),
		)
		return "RESOLVED_RELEASE"
	}

	if refundCount >= p.Quorum {
		m.Status = StatusResolvedRefund
		m.SettledHeight = nowHeight
		m.SettlementNote = "Quorum verdict (" + strconv.Itoa(refundCount) + "/" + strconv.Itoa(p.Quorum) + "): refunded to client"
		p.RefundedUgnot += amt
		totalLocked -= amt
		totalRefunded += amt
		disputesSettled++

		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), p.Client, chain.NewCoins(chain.NewCoin(DenomUgnot, amt)))

		chain.Emit(
			"DisputeSettled",
			"pact_id", strconv.FormatUint(pactID, 10),
			"milestone_idx", strconv.Itoa(milestoneIdx),
			"outcome", "REFUND_TO_CLIENT",
			"amount_ugnot", strconv.FormatInt(amt, 10),
		)
		return "RESOLVED_REFUND"
	}

	return "PENDING_QUORUM"
}

// ClaimExpiredRefund lets the client reclaim locked ugnot for any PENDING (unsubmitted)
// milestones once runtime.ChainHeight() >= Pact.DeadlineHeight. Submitted or disputed
// milestones remain protected from unilateral expiry clawback.
func ClaimExpiredRefund(cur realm, pactID uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("tallypact: direct user call required")
	}
	_, _, _, isSession := runtime.GetSessionInfo()
	if isSession {
		panic("tallypact: ClaimExpiredRefund requires master-key authorization")
	}

	p := mustGetPact(pactID)
	caller := cur.Previous().Address()
	if caller != p.Client {
		panic("tallypact: only the pact client can claim expired refunds")
	}
	nowHeight := runtime.ChainHeight()
	if nowHeight < p.DeadlineHeight {
		panic("tallypact: pact deadline height has not been reached yet")
	}

	var refundTotal int64
	for i := range p.Milestones {
		if p.Milestones[i].Status == StatusPending {
			amt := p.Milestones[i].AmountUgnot
			p.Milestones[i].Status = StatusExpiredRefunded
			p.Milestones[i].SettledHeight = nowHeight
			p.Milestones[i].SettlementNote = "Expired without deliverable at block " + strconv.FormatInt(nowHeight, 10)
			refundTotal += amt
		}
	}
	if refundTotal == 0 {
		panic("tallypact: no expired PENDING milestones available to refund")
	}

	p.RefundedUgnot += refundTotal
	totalLocked -= refundTotal
	totalRefunded += refundTotal

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), p.Client, chain.NewCoins(chain.NewCoin(DenomUgnot, refundTotal)))

	chain.Emit(
		"ExpiredRefundClaimed",
		"pact_id", strconv.FormatUint(pactID, 10),
		"client", p.Client.String(),
		"refund_ugnot", strconv.FormatInt(refundTotal, 10),
	)
	return refundTotal
}

// GetPactCount returns the total number of created pacts.
func GetPactCount() int {
	return len(pacts)
}

func mustGetPact(pactID uint64) *Pact {
	if pactID == 0 || int(pactID) > len(pacts) {
		panic("tallypact: pact not found")
	}
	return pacts[pactID-1]
}

func mustGetPactMilestone(pactID uint64, idx int) (*Pact, *Milestone) {
	p := mustGetPact(pactID)
	if idx < 0 || idx >= len(p.Milestones) {
		panic("tallypact: milestone index out of bounds")
	}
	return p, &p.Milestones[idx]
}

func isArbiter(p *Pact, addr address) bool {
	for _, a := range p.Arbiters {
		if a == addr {
			return true
		}
	}
	return false
}

func splitTrimmed(csv string) []string {
	raw := strings.TrimSpace(csv)
	if raw == "" {
		return nil
	}
	parts := strings.Split(raw, ",")
	out := make([]string, 0, len(parts))
	for _, s := range parts {
		out = append(out, strings.TrimSpace(s))
	}
	return out
}

func parseArbiters(csv string, client, contractor address) []address {
	parts := splitTrimmed(csv)
	if len(parts) == 0 {
		return nil
	}
	if len(parts) > MaxArbiters {
		panic("tallypact: too many arbiters (max 9)")
	}
	seen := make(map[address]bool, len(parts))
	out := make([]address, 0, len(parts))
	for _, raw := range parts {
		addr := address(raw)
		if !addr.IsValid() {
			panic("tallypact: invalid arbiter address: " + raw)
		}
		if addr == client || addr == contractor {
			panic("tallypact: arbiter cannot be client or contractor")
		}
		if seen[addr] {
			panic("tallypact: duplicate arbiter address: " + raw)
		}
		seen[addr] = true
		out = append(out, addr)
	}
	return out
}

func isValidSHA256Hex(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < 64; i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}
