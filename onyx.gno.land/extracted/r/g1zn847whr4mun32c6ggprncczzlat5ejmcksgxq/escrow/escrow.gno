// Package escrow implements the PactForge milestone escrow, verifiable
// proof-of-delivery ledger, arbiter jury dispute engine, and on-chain builder
// reputation protocol for Gno.land.
package escrow

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g1zn847whr4mun32c6ggprncczzlat5ejmcksgxq/pactmath"
)

const (
	ugnotDenom        = "ugnot"
	maxTitleLen       = 140
	maxSpecHashLen    = 128
	maxProofLen       = 256
	maxReasonLen      = 280
	maxDeadlineBlocks = int64(10_000_000)
)

var (
	realmAddr  address
	nextPactID uint64
	pacts      *avl.Tree // key: padded pactID -> *Pact
	builders   *avl.Tree // key: builder address string -> *BuilderProfile
	arbiters   *avl.Tree // key: arbiter address string -> *ArbiterProfile
	stats      ProtocolStats
)

func init(cur realm) {
	realmAddr = cur.Address()
	resetState()
}

func resetState() {
	nextPactID = 0
	pacts = avl.NewTree()
	builders = avl.NewTree()
	arbiters = avl.NewTree()
	stats = ProtocolStats{}
}

// CreatePact locks attached ugnot into an immutable milestone escrow schedule
// between the caller (client) and builder, guarded by an odd-sized independent
// arbiter jury and an on-chain block-height deadline.
func CreatePact(
	cur realm,
	builder address,
	title string,
	specHash string,
	milestoneTitlesCSV string,
	milestoneBpsCSV string,
	arbitersCSV string,
	deadlineBlocks int64,
) uint64 {
	// Prevent cross-realm MITM coin interception.
	runtime.AssertOriginCall()

	return createPactInternal(
		cur.Previous().Address(),
		unsafe.OriginSend(),
		builder,
		title,
		specHash,
		milestoneTitlesCSV,
		milestoneBpsCSV,
		arbitersCSV,
		deadlineBlocks,
	)
}

func createPactInternal(
	client address,
	sent chain.Coins,
	builder address,
	title string,
	specHash string,
	milestoneTitlesCSV string,
	milestoneBpsCSV string,
	arbitersCSV string,
	deadlineBlocks int64,
) uint64 {
	require(client.IsValid(), "escrow: invalid client address")
	require(builder.IsValid(), "escrow: invalid builder address")
	require(builder != client, "escrow: client and builder must be distinct")

	title = strings.TrimSpace(title)
	specHash = strings.TrimSpace(specHash)
	require(title != "" && len(title) <= maxTitleLen, "escrow: invalid pact title")
	require(specHash != "" && len(specHash) <= maxSpecHashLen, "escrow: invalid spec hash")
	require(deadlineBlocks > 0 && deadlineBlocks <= maxDeadlineBlocks, "escrow: invalid deadline blocks")

	// Strictly require native ugnot funding and reject stray token denominations.
	require(len(sent) == 1 && sent[0].Denom == ugnotDenom && sent[0].Amount > 0,
		"escrow: must attach positive ugnot deposit only")
	totalAmount := sent[0].Amount

	// Parse & validate milestone titles and basis-point shares.
	titles := parseCSVStrings(milestoneTitlesCSV)
	bps, err := pactmath.ParseBPSCSV(milestoneBpsCSV)
	if err != nil {
		panic("escrow: " + err.Error())
	}
	require(len(titles) == len(bps), "escrow: milestone titles and bps count mismatch")
	for _, mt := range titles {
		require(mt != "" && len(mt) <= maxTitleLen, "escrow: empty or overly long milestone title")
	}

	payouts, err := pactmath.ComputeMilestonePayouts(totalAmount, bps)
	if err != nil {
		panic("escrow: " + err.Error())
	}

	// Parse & validate independent odd-sized arbiter jury.
	jury := parseArbiterJury(arbitersCSV, client, builder)

	// Build milestone schedule.
	milestones := make([]*Milestone, len(titles))
	for i := range titles {
		milestones[i] = &Milestone{
			Index:  i,
			Title:  titles[i],
			BPS:    bps[i],
			Amount: payouts[i],
			Status: MilestonePending,
		}
	}

	now := runtime.ChainHeight()
	nextPactID++
	id := nextPactID

	pact := &Pact{
		ID:             id,
		Client:         client,
		Builder:        builder,
		Title:          title,
		SpecHash:       specHash,
		TotalAmount:    totalAmount,
		CreatedHeight:  now,
		DeadlineHeight: now + deadlineBlocks,
		Status:         PactActive,
		Arbiters:       jury,
		Milestones:     milestones,
	}

	pacts.Set(pactKey(id), pact)

	// Register builder & arbiters in indexed AVL profiles.
	bp := getOrCreateBuilder(builder)
	bp.PactsCreated++
	for _, arb := range jury {
		ap := getOrCreateArbiter(arb)
		ap.PactsAssigned++
	}

	// Update protocol telemetry.
	stats.TotalPacts++
	stats.ActivePacts++
	stats.TotalFunded += totalAmount
	stats.TotalLocked += totalAmount

	chain.Emit(
		"PactCreated",
		"pact_id", strconv.FormatUint(id, 10),
		"client", client.String(),
		"builder", builder.String(),
		"amount", strconv.FormatInt(totalAmount, 10),
		"milestones", strconv.Itoa(len(milestones)),
		"deadline_height", strconv.FormatInt(pact.DeadlineHeight, 10),
	)

	return id
}

// SubmitDeliverable lets the pact's builder record a verifiable content-addressed
// proof (SHA-256 hash / Git commit / IPFS CID) for an active milestone tranche.
func SubmitDeliverable(
	cur realm,
	pactID uint64,
	milestoneIdx int,
	proofHash string,
	proofURI string,
) {
	caller := cur.Previous().Address()
	pact := mustGetPact(pactID)
	require(pact.Status == PactActive, "escrow: pact is not active")
	require(caller == pact.Builder, "escrow: only pact builder can submit deliverable")

	now := runtime.ChainHeight()
	require(now <= pact.DeadlineHeight, "escrow: pact deadline has expired")

	ms := mustGetMilestone(pact, milestoneIdx)
	require(ms.Status == MilestonePending || ms.Status == MilestoneSubmitted,
		"escrow: milestone cannot accept deliverable in status "+ms.Status.String())

	proofHash = strings.TrimSpace(proofHash)
	proofURI = strings.TrimSpace(proofURI)
	require(proofHash != "" && len(proofHash) <= maxProofLen, "escrow: invalid proof hash")
	require(proofURI != "" && len(proofURI) <= maxProofLen, "escrow: invalid proof URI")

	ms.ProofHash = proofHash
	ms.ProofURI = proofURI
	ms.SubmittedHeight = now
	ms.Status = MilestoneSubmitted

	chain.Emit(
		"DeliverableSubmitted",
		"pact_id", strconv.FormatUint(pactID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"builder", caller.String(),
		"proof_hash", proofHash,
		"proof_uri", proofURI,
	)
}

// ApproveMilestone lets the pact's client approve a submitted deliverable and
// release the exact milestone ugnot directly to the builder.
func ApproveMilestone(cur realm, pactID uint64, milestoneIdx int) {
	caller := cur.Previous().Address()
	pact := mustGetPact(pactID)
	require(caller == pact.Client, "escrow: only pact client can approve milestone")

	ms := mustGetMilestone(pact, milestoneIdx)
	require(ms.Status == MilestoneSubmitted,
		"escrow: milestone must be Submitted before approval")

	now := runtime.ChainHeight()
	payout := ms.Amount

	// Effects before interactions (CEI invariant).
	ms.Status = MilestoneReleased
	ms.SettledHeight = now
	pact.ReleasedAmount += payout

	stats.TotalReleased += payout
	stats.TotalLocked -= payout
	stats.MilestonesSettled++

	bp := getOrCreateBuilder(pact.Builder)
	bp.MilestonesCompleted++
	bp.CompletedVolume += payout
	if ms.SubmittedHeight > 0 && ms.SubmittedHeight <= pact.DeadlineHeight {
		bp.OnTimeMilestones++
	}

	finalizePactIfDone(pact, bp)

	chain.Emit(
		"MilestoneApproved",
		"pact_id", strconv.FormatUint(pactID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"client", caller.String(),
		"builder", pact.Builder.String(),
		"amount", strconv.FormatInt(payout, 10),
	)

	// Interaction: release native ugnot to builder.
	sendFromEscrow(cur, pact.Builder, payout)
}

// OpenDispute locks an active milestone for binding independent arbiter review.
// Callable by either the client or the builder.
func OpenDispute(cur realm, pactID uint64, milestoneIdx int, reason string) {
	caller := cur.Previous().Address()
	pact := mustGetPact(pactID)
	require(pact.Status == PactActive, "escrow: pact is not active")
	require(caller == pact.Client || caller == pact.Builder,
		"escrow: only client or builder can open a dispute")

	ms := mustGetMilestone(pact, milestoneIdx)
	require(ms.Status == MilestonePending || ms.Status == MilestoneSubmitted,
		"escrow: milestone cannot be disputed in status "+ms.Status.String())

	reason = strings.TrimSpace(reason)
	require(reason != "" && len(reason) <= maxReasonLen, "escrow: invalid dispute reason")

	now := runtime.ChainHeight()
	ms.Status = MilestoneDisputed
	ms.Dispute = &Dispute{
		OpenedBy:     caller,
		Reason:       reason,
		OpenedHeight: now,
		Outcome:      OutcomePending,
		Votes:        make([]*ArbiterVote, 0, len(pact.Arbiters)),
	}
	stats.ActiveDisputes++

	chain.Emit(
		"DisputeOpened",
		"pact_id", strconv.FormatUint(pactID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"opened_by", caller.String(),
		"reason", reason,
	)
}

// VoteDispute lets a registered pact arbiter cast a binding on-chain ballot.
// When strict majority quorum (e.g. 2-of-3) is reached, funds auto-settle to
// the builder or refund to the client and update builder/arbiter metrics.
func VoteDispute(
	cur realm,
	pactID uint64,
	milestoneIdx int,
	releaseToBuilder bool,
	rationale string,
) {
	caller := cur.Previous().Address()
	pact := mustGetPact(pactID)
	require(pact.IsArbiter(caller), "escrow: caller is not a registered arbiter for this pact")

	ms := mustGetMilestone(pact, milestoneIdx)
	require(ms.Status == MilestoneDisputed && ms.Dispute != nil && !ms.Dispute.Resolved,
		"escrow: milestone does not have an open dispute")

	d := ms.Dispute
	require(!d.HasVoted(caller), "escrow: arbiter has already voted on this dispute")

	rationale = strings.TrimSpace(rationale)
	require(rationale != "" && len(rationale) <= maxReasonLen, "escrow: invalid vote rationale")

	now := runtime.ChainHeight()
	d.Votes = append(d.Votes, &ArbiterVote{
		Arbiter:          caller,
		ReleaseToBuilder: releaseToBuilder,
		Rationale:        rationale,
		Height:           now,
	})
	if releaseToBuilder {
		d.YesVotes++
	} else {
		d.NoVotes++
	}

	ap := getOrCreateArbiter(caller)
	ap.VotesCast++

	chain.Emit(
		"DisputeVoteCast",
		"pact_id", strconv.FormatUint(pactID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"arbiter", caller.String(),
		"release_to_builder", strconv.FormatBool(releaseToBuilder),
		"yes_votes", strconv.Itoa(d.YesVotes),
		"no_votes", strconv.Itoa(d.NoVotes),
	)

	resolved, toBuilder, _ := pactmath.ResolveArbiterQuorum(len(pact.Arbiters), d.YesVotes, d.NoVotes)
	if !resolved {
		return
	}

	// Quorum reached: finalize all effects BEFORE coin transfer (CEI).
	d.Resolved = true
	d.ResolvedHeight = now
	ms.SettledHeight = now

	stats.ActiveDisputes--
	stats.ResolvedDisputes++
	stats.TotalLocked -= ms.Amount
	stats.MilestonesSettled++

	for _, v := range d.Votes {
		getOrCreateArbiter(v.Arbiter).DisputesResolved++
	}

	bp := getOrCreateBuilder(pact.Builder)
	var recipient address
	var outcomeStr string

	if toBuilder {
		d.Outcome = OutcomeReleasedToBuilder
		ms.Status = MilestoneReleased
		pact.ReleasedAmount += ms.Amount
		stats.TotalReleased += ms.Amount

		bp.MilestonesCompleted++
		bp.CompletedVolume += ms.Amount
		bp.DisputesWon++
		if ms.SubmittedHeight > 0 && ms.SubmittedHeight <= pact.DeadlineHeight {
			bp.OnTimeMilestones++
		}
		recipient = pact.Builder
		outcomeStr = "released_to_builder"
	} else {
		d.Outcome = OutcomeRefundedToClient
		ms.Status = MilestoneRefunded
		pact.RefundedAmount += ms.Amount
		stats.TotalRefunded += ms.Amount

		bp.DisputesLost++
		recipient = pact.Client
		outcomeStr = "refunded_to_client"
	}

	finalizePactIfDone(pact, bp)

	chain.Emit(
		"DisputeResolved",
		"pact_id", strconv.FormatUint(pactID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"outcome", outcomeStr,
		"recipient", recipient.String(),
		"amount", strconv.FormatInt(ms.Amount, 10),
	)

	sendFromEscrow(cur, recipient, ms.Amount)
}

// ClaimExpiredRefund is a permissionless timeout safety valve. Once the chain
// height passes pact.DeadlineHeight, anyone may sweep all remaining unsubmitted
// (Pending) milestone balances back to the client. Submitted and Disputed
// milestones remain protected against client griefing.
func ClaimExpiredRefund(cur realm, pactID uint64) {
	claimer := cur.Previous().Address()
	pact := mustGetPact(pactID)

	now := runtime.ChainHeight()
	require(now > pact.DeadlineHeight, "escrow: pact deadline has not expired yet")

	var refundAmount int64
	var refundedCount int
	for _, ms := range pact.Milestones {
		if ms.Status == MilestonePending {
			ms.Status = MilestoneRefunded
			ms.SettledHeight = now
			refundAmount += ms.Amount
			refundedCount++
		}
	}
	require(refundAmount > 0, "escrow: no expired unsubmitted milestones to refund")

	// Effects before interactions (CEI).
	pact.RefundedAmount += refundAmount
	stats.TotalRefunded += refundAmount
	stats.TotalLocked -= refundAmount
	stats.MilestonesSettled += refundedCount

	bp := getOrCreateBuilder(pact.Builder)
	finalizePactIfDone(pact, bp)

	chain.Emit(
		"ExpiredRefundClaimed",
		"pact_id", strconv.FormatUint(pactID, 10),
		"claimer", claimer.String(),
		"client", pact.Client.String(),
		"refund_amount", strconv.FormatInt(refundAmount, 10),
		"milestones_refunded", strconv.Itoa(refundedCount),
	)

	sendFromEscrow(cur, pact.Client, refundAmount)
}

// ---- Read-only Query API (composable for cross-realm & vm/qeval) ----

// GetPact returns a pact by ID, or nil if not found.
func GetPact(pactID uint64) *Pact {
	v := pacts.Get(pactKey(pactID))
	if v == nil {
		return nil
	}
	return v.(*Pact)
}

// GetPactCount returns the total number of pacts created.
func GetPactCount() uint64 {
	return nextPactID
}

// GetBuilderProfile returns the on-chain reputation profile for a builder, or nil.
func GetBuilderProfile(addr address) *BuilderProfile {
	v := builders.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*BuilderProfile)
}

// GetArbiterProfile returns the on-chain participation profile for an arbiter, or nil.
func GetArbiterProfile(addr address) *ArbiterProfile {
	v := arbiters.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*ArbiterProfile)
}

// GetProtocolStats returns a snapshot of protocol-wide telemetry.
func GetProtocolStats() ProtocolStats {
	return stats
}

// GetRealmBalanceUgnot queries the live ugnot custody balance held by this realm.
func GetRealmBalanceUgnot() int64 {
	if !realmAddr.IsValid() {
		return 0
	}
	return banker.NewReadonlyBanker().GetCoin(realmAddr, ugnotDenom)
}

// VerifySolvencyInvariant verifies live realm ugnot balance covers all locked escrow.
func VerifySolvencyInvariant() bool {
	return GetRealmBalanceUgnot() >= stats.TotalLocked
}

// ---- Internal Helpers ----

func sendFromEscrow(cur realm, recipient address, amount int64) {
	require(amount > 0, "escrow: payout amount must be positive")
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), recipient, chain.Coins{{Denom: ugnotDenom, Amount: amount}})
}

func finalizePactIfDone(pact *Pact, bp *BuilderProfile) {
	if pact.Status == PactCompleted {
		return
	}
	if pact.SettledCount() == len(pact.Milestones) {
		pact.Status = PactCompleted
		stats.ActivePacts--
		stats.CompletedPacts++
		if pact.ReleasedCount() > 0 {
			bp.PactsCompleted++
		}
	}
}

func mustGetPact(pactID uint64) *Pact {
	p := GetPact(pactID)
	require(p != nil, ufmt.Sprintf("escrow: pact %d not found", pactID))
	return p
}

func mustGetMilestone(pact *Pact, idx int) *Milestone {
	require(idx >= 0 && idx < len(pact.Milestones),
		ufmt.Sprintf("escrow: milestone index %d out of range", idx))
	return pact.Milestones[idx]
}

func getOrCreateBuilder(addr address) *BuilderProfile {
	k := addr.String()
	if v := builders.Get(k); v != nil {
		return v.(*BuilderProfile)
	}
	bp := &BuilderProfile{Address: addr}
	builders.Set(k, bp)
	stats.UniqueBuilders++
	return bp
}

func getOrCreateArbiter(addr address) *ArbiterProfile {
	k := addr.String()
	if v := arbiters.Get(k); v != nil {
		return v.(*ArbiterProfile)
	}
	ap := &ArbiterProfile{Address: addr}
	arbiters.Set(k, ap)
	stats.UniqueArbiters++
	return ap
}

func parseCSVStrings(csv string) []string {
	trimmed := strings.TrimSpace(csv)
	if trimmed == "" {
		return nil
	}
	raw := strings.Split(trimmed, ",")
	out := make([]string, 0, len(raw))
	for _, part := range raw {
		out = append(out, strings.TrimSpace(part))
	}
	return out
}

func parseArbiterJury(csv string, client, builder address) []address {
	raw := parseCSVStrings(csv)
	if err := pactmath.ValidateArbiterCount(len(raw)); err != nil {
		panic("escrow: " + err.Error())
	}
	jury := make([]address, 0, len(raw))
	seen := make(map[string]bool, len(raw))
	for _, s := range raw {
		a := address(s)
		require(a.IsValid(), "escrow: invalid arbiter address: "+s)
		require(a != client && a != builder, "escrow: arbiter cannot be client or builder")
		require(!seen[s], "escrow: duplicate arbiter address: "+s)
		seen[s] = true
		jury = append(jury, a)
	}
	return jury
}

func pactKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}
