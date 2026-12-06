// Package bountyforge implements BountyForge — an on-chain milestone escrow,
// SHA-256 deliverable proof registry, and M-of-N arbiter dispute resolution
// protocol on Gno.land (Onyx-1 / Gno v1.8).
//
// Security Properties:
//   - Anti-phishing caller auth: strictly uses cur.Previous().Address() (never OriginCaller).
//   - Anti-phantom-send deposit guard: requires cur.Previous().IsUserCall() + single-denom
//     ugnot envelope check + exact milestone sum match + explicit vault solvency check
//     (vaultBalance >= totalEscrowLiability + deposit).
//   - Anti-collusion role separation: Sponsor, Contributor, and Arbiters must be disjoint;
//     duplicate arbiters are rejected.
//   - Anti-replay SHA-256 Proof Registry: strict 64-lowercase-hex non-zero SHA-256 digests,
//     globally unique across all milestones; safe URI scheme allowlist blocks XSS links.
//   - Zero-dust dispute conservation: contributor + sponsorRefund + sum(arbiterPayouts) == amount.
//   - Checks-Effects-Interactions: all state & liability updates commit before banker.SendCoins.
package bountyforge

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"math"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/bountymath"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	// Denom is the native Gno.land coin escrowed by BountyForge vaults.
	Denom = "ugnot"
	// MaxTitleLen caps bounty title length to bound storage.
	MaxTitleLen = 120
	// MaxURILen caps deliverable URI length.
	MaxURILen = 256
	// MaxReasonLen caps dispute opening rationale length.
	MaxReasonLen = 240
	// MaxNoteLen caps arbiter vote rationale length.
	MaxNoteLen = 200
	// DefaultPageLimit is the default pagination limit for JSON queries.
	DefaultPageLimit = 50
	// MaxPageLimit caps pagination queries to bound gas.
	MaxPageLimit = 100

	realmPath = "gno.land/r/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/bountyforge"
)

var (
	nextID           seqid.ID
	bountiesByID     avl.Tree // seqid.ID(id).String() -> *Bounty
	sponsorIndex     avl.Tree // "<sponsor>/<seqid>" -> uint64(id)
	contributorIndex avl.Tree // "<contributor>/<seqid>" -> uint64(id)
	proofIndex       avl.Tree // "<proofSHA256>" -> *ProofEntry

	totalBounties            uint64
	activeBounties           uint64
	totalMilestonesCount     uint64
	totalProofsAnchored      uint64
	totalDisputesOpened      uint64
	activeDisputes           uint64
	totalDisputesResolved    uint64
	totalVolumeUgnot         int64
	totalEscrowLiability     int64
	totalPaidContributor     int64
	totalRefundedSponsor     int64
	totalArbiterFeesPaid     int64
)

// CreateBounty locks exact native ugnot equal to the sum of milestoneAmountsCSV
// into a new multi-milestone bounty escrow with an M-of-N arbiter panel.
func CreateBounty(
	cur realm,
	title string,
	specHash string,
	milestoneAmountsCSV string,
	deadlineUnix int64,
	arbitersCSV string,
	arbiterThreshold int,
	arbiterFeeBps int,
) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("BountyForge: only direct user call (maketx call) accepted")
	}

	sponsor := cur.Previous().Address()
	realmAddr := cur.Address()
	deposit := mustReadUgnotDeposit()

	cleanTitle := strings.TrimSpace(title)
	if len(cleanTitle) == 0 || len(cleanTitle) > MaxTitleLen {
		panic("BountyForge: title must be 1..120 bytes")
	}
	if !bountymath.ValidateSHA256Hex(specHash) {
		panic("BountyForge: specHash must be a valid non-zero 64-char lowercase SHA-256 hex digest")
	}

	amounts, total, errMsg := bountymath.ParseMilestoneAmounts(milestoneAmountsCSV)
	if errMsg != "" {
		panic("BountyForge: " + errMsg)
	}
	if deposit != total {
		panic("BountyForge: sent ugnot must exactly equal sum of milestone amounts")
	}

	now := time.Now().Unix()
	if deadlineUnix <= now {
		panic("BountyForge: deadlineUnix must be strictly in the future")
	}

	arbiters := mustParseArbiters(arbitersCSV, sponsor, realmAddr)
	if cfgErr := bountymath.ValidateArbiterConfig(len(arbiters), arbiterThreshold, int64(arbiterFeeBps)); cfgErr != "" {
		panic("BountyForge: " + cfgErr)
	}

	// Overflow & vault solvency verification before state mutation.
	if totalEscrowLiability > math.MaxInt64-total || totalVolumeUgnot > math.MaxInt64-total {
		panic("BountyForge: vault accounting overflow")
	}
	vaultBal := banker.NewReadonlyBanker().GetCoin(realmAddr, Denom)
	if vaultBal < totalEscrowLiability+total {
		panic("BountyForge: vault solvency check failed (deposit not credited)")
	}

	milestones := make([]*Milestone, len(amounts))
	for i, amt := range amounts {
		milestones[i] = &Milestone{
			Index:  i,
			Amount: amt,
			Status: bountymath.MilestonePending,
		}
	}

	id := uint64(nextID.Next())
	idKey := seqid.ID(id).String()
	b := &Bounty{
		ID:               id,
		Title:            cleanTitle,
		SpecHash:         specHash,
		Sponsor:          sponsor,
		Status:           bountymath.BountyOpen,
		TotalEscrow:      total,
		RemainingEscrow:  total,
		DeadlineUnix:     deadlineUnix,
		Arbiters:         arbiters,
		ArbiterThreshold: arbiterThreshold,
		ArbiterFeeBps:    int64(arbiterFeeBps),
		Milestones:       milestones,
		CreatedAt:        now,
	}

	bountiesByID.Set(idKey, b)
	sponsorIndex.Set(indexKey(sponsor, idKey), id)

	totalBounties++
	activeBounties++
	totalMilestonesCount += uint64(len(milestones))
	totalVolumeUgnot += total
	totalEscrowLiability += total

	chain.Emit(
		"BountyCreated",
		"id", strconv.FormatUint(id, 10),
		"sponsor", string(sponsor),
		"totalEscrow", strconv.FormatInt(total, 10),
		"milestones", strconv.Itoa(len(milestones)),
		"deadline", strconv.FormatInt(deadlineUnix, 10),
		"arbiterThreshold", strconv.Itoa(arbiterThreshold),
		"arbiterFeeBps", strconv.Itoa(arbiterFeeBps),
		"specHash", specHash,
	)

	return id
}

// ClaimBounty assigns the calling contributor to an open bounty.
// Anti-collusion: neither the sponsor nor any panel arbiter may claim the bounty.
func ClaimBounty(cur realm, bountyID uint64) {
	b := mustGetBounty(bountyID)
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	if !bountymath.CanTransitionBounty(b.Status, bountymath.BountyClaimed) {
		panic("BountyForge: bounty is not open for claiming")
	}
	if now >= b.DeadlineUnix {
		panic("BountyForge: cannot claim expired bounty")
	}
	if caller == b.Sponsor {
		panic("BountyForge: sponsor cannot claim own bounty")
	}
	if caller == cur.Address() {
		panic("BountyForge: realm cannot claim bounty")
	}
	if b.IsArbiter(caller) {
		panic("BountyForge: arbiter cannot claim bounty they arbitrate")
	}

	b.Contributor = caller
	b.Status = bountymath.BountyClaimed
	b.ClaimedAt = now
	contributorIndex.Set(indexKey(caller, seqid.ID(b.ID).String()), b.ID)

	chain.Emit(
		"BountyClaimed",
		"id", strconv.FormatUint(b.ID, 10),
		"contributor", string(caller),
		"claimedAt", strconv.FormatInt(now, 10),
	)
}

// SubmitMilestone anchors a unique 64-hex SHA-256 deliverable proof and safe URI
// for the specified milestone. Restricted strictly to the assigned contributor.
func SubmitMilestone(cur realm, bountyID uint64, milestoneIdx int, proofSHA256 string, deliverableURI string) {
	b := mustGetBounty(bountyID)
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	if b.Status != bountymath.BountyClaimed {
		panic("BountyForge: bounty must be claimed before milestone submission")
	}
	if caller != b.Contributor {
		panic("BountyForge: only assigned contributor may submit milestone")
	}
	if now >= b.DeadlineUnix {
		panic("BountyForge: cannot submit milestone after deadline")
	}

	m := mustGetMilestone(b, milestoneIdx)
	if !bountymath.CanTransitionMilestone(m.Status, bountymath.MilestoneSubmitted) {
		panic("BountyForge: milestone is not pending submission")
	}
	if !bountymath.ValidateSHA256Hex(proofSHA256) {
		panic("BountyForge: proofSHA256 must be a valid non-zero 64-char lowercase SHA-256 hex digest")
	}
	if proofIndex.Has(proofSHA256) {
		panic("BountyForge: proofSHA256 already anchored in proof registry")
	}

	cleanURI := strings.TrimSpace(deliverableURI)
	if !isSafeDeliverableURI(cleanURI) {
		panic("BountyForge: deliverableURI must be 1..256 bytes starting with https://, ipfs://, git://, or gno.land/")
	}

	m.Status = bountymath.MilestoneSubmitted
	m.ProofSHA256 = proofSHA256
	m.DeliverableURI = cleanURI
	m.SubmittedAt = now

	proofIndex.Set(proofSHA256, &ProofEntry{
		BountyID:       b.ID,
		MilestoneIdx:   m.Index,
		Contributor:    caller,
		ProofSHA256:    proofSHA256,
		DeliverableURI: cleanURI,
		SubmittedAt:    now,
	})
	totalProofsAnchored++

	chain.Emit(
		"MilestoneSubmitted",
		"id", strconv.FormatUint(b.ID, 10),
		"milestoneIdx", strconv.Itoa(m.Index),
		"contributor", string(caller),
		"proofSHA256", proofSHA256,
		"deliverableURI", cleanURI,
	)
}

// ApproveMilestone allows the bounty sponsor to approve a submitted milestone
// and atomically release its full escrowed ugnot to the contributor.
func ApproveMilestone(cur realm, bountyID uint64, milestoneIdx int) int64 {
	b := mustGetBounty(bountyID)
	caller := cur.Previous().Address()

	if caller != b.Sponsor {
		panic("BountyForge: only sponsor may approve milestone")
	}
	m := mustGetMilestone(b, milestoneIdx)
	if !bountymath.CanTransitionMilestone(m.Status, bountymath.MilestoneApproved) {
		panic("BountyForge: milestone must be submitted before approval")
	}

	now := time.Now().Unix()
	payout := m.Amount

	// Checks-Effects-Interactions: commit state updates before external SendCoins.
	m.Status = bountymath.MilestoneApproved
	m.ContributorPaid = payout
	m.SettledAt = now
	b.RemainingEscrow -= payout
	totalEscrowLiability -= payout
	totalPaidContributor += payout
	maybeFinalizeBounty(b, now, false)

	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), b.Contributor, chain.NewCoins(chain.NewCoin(Denom, payout)))

	chain.Emit(
		"MilestoneApproved",
		"id", strconv.FormatUint(b.ID, 10),
		"milestoneIdx", strconv.Itoa(m.Index),
		"contributor", string(b.Contributor),
		"payout", strconv.FormatInt(payout, 10),
	)

	return payout
}

// OpenDispute escalates a submitted milestone to the M-of-N arbiter panel.
// Either the sponsor or the assigned contributor may initiate a dispute, which
// also shields the milestone from unilateral sponsor clawback until arbiters rule.
func OpenDispute(cur realm, bountyID uint64, milestoneIdx int, reason string) {
	b := mustGetBounty(bountyID)
	caller := cur.Previous().Address()

	if caller != b.Sponsor && caller != b.Contributor {
		panic("BountyForge: only sponsor or contributor may open dispute")
	}
	m := mustGetMilestone(b, milestoneIdx)
	if !bountymath.CanTransitionMilestone(m.Status, bountymath.MilestoneDisputed) {
		panic("BountyForge: only submitted milestone can enter dispute")
	}

	cleanReason := strings.TrimSpace(reason)
	if len(cleanReason) == 0 || len(cleanReason) > MaxReasonLen {
		panic("BountyForge: dispute reason must be 1..240 bytes")
	}

	now := time.Now().Unix()
	m.Status = bountymath.MilestoneDisputed
	m.DisputeOpenedBy = caller
	m.DisputeReason = cleanReason
	m.DisputeOpenedAt = now
	totalDisputesOpened++
	activeDisputes++

	chain.Emit(
		"DisputeOpened",
		"id", strconv.FormatUint(b.ID, 10),
		"milestoneIdx", strconv.Itoa(m.Index),
		"openedBy", string(caller),
		"reason", cleanReason,
	)
}

// VoteDispute records a panel arbiter's contributor split ruling (0..10000 bps).
// As soon as quorum (`len(votes) >= arbiterThreshold`) is reached, the realm
// computes the Byzantine-tolerant median BPS and atomically executes zero-dust
// settlement across contributor, participating arbiters, and sponsor refund.
// Returns true iff this vote triggered immediate quorum settlement.
func VoteDispute(cur realm, bountyID uint64, milestoneIdx int, contributorBps int, note string) bool {
	b := mustGetBounty(bountyID)
	caller := cur.Previous().Address()

	if !b.IsArbiter(caller) {
		panic("BountyForge: caller is not a registered arbiter for this bounty")
	}
	m := mustGetMilestone(b, milestoneIdx)
	if m.Status != bountymath.MilestoneDisputed {
		panic("BountyForge: milestone is not currently disputed")
	}
	if m.HasVoted(caller) {
		panic("BountyForge: arbiter already voted on this milestone")
	}
	if contributorBps < 0 || int64(contributorBps) > bountymath.BpsDenominator {
		panic("BountyForge: contributorBps must be between 0 and 10000")
	}
	cleanNote := strings.TrimSpace(note)
	if len(cleanNote) > MaxNoteLen {
		panic("BountyForge: vote note exceeds max length of 200 bytes")
	}

	now := time.Now().Unix()
	m.Votes = append(m.Votes, ArbiterVote{
		Arbiter:        caller,
		ContributorBps: int64(contributorBps),
		Note:           cleanNote,
		VotedAt:        now,
	})

	chain.Emit(
		"DisputeVoteCast",
		"id", strconv.FormatUint(b.ID, 10),
		"milestoneIdx", strconv.Itoa(m.Index),
		"arbiter", string(caller),
		"contributorBps", strconv.Itoa(contributorBps),
		"votesCount", strconv.Itoa(len(m.Votes)),
		"threshold", strconv.Itoa(b.ArbiterThreshold),
	)

	voteVals := make([]int64, len(m.Votes))
	for i, v := range m.Votes {
		voteVals[i] = v.ContributorBps
	}

	consensusBps, reached := bountymath.ResolveArbiterVotes(voteVals, b.ArbiterThreshold)
	if !reached {
		return false
	}

	// Quorum reached: compute exact zero-dust split and arbiter shares.
	contribPay, sponsorRef, feePool := bountymath.SplitBps(m.Amount, consensusBps, b.ArbiterFeeBps)
	if contribPay+sponsorRef+feePool != m.Amount {
		panic("BountyForge: zero-dust conservation invariant violated")
	}
	arbiterShares := bountymath.DistributeArbiterFee(feePool, len(m.Votes))
	var shareSum int64
	for _, s := range arbiterShares {
		shareSum += s
	}
	if shareSum != feePool {
		panic("BountyForge: arbiter fee conservation invariant violated")
	}

	// Checks-Effects-Interactions: commit state updates before all SendCoins calls.
	m.Status = bountymath.MilestoneResolved
	m.ResolvedContributorBps = consensusBps
	m.ContributorPaid = contribPay
	m.SponsorRefunded = sponsorRef
	m.ArbiterFeePaid = feePool
	m.SettledAt = now

	b.RemainingEscrow -= m.Amount
	totalEscrowLiability -= m.Amount
	totalPaidContributor += contribPay
	totalRefundedSponsor += sponsorRef
	totalArbiterFeesPaid += feePool
	activeDisputes--
	totalDisputesResolved++
	maybeFinalizeBounty(b, now, false)

	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if contribPay > 0 {
		bk.SendCoins(realmAddr, b.Contributor, chain.NewCoins(chain.NewCoin(Denom, contribPay)))
	}
	if sponsorRef > 0 {
		bk.SendCoins(realmAddr, b.Sponsor, chain.NewCoins(chain.NewCoin(Denom, sponsorRef)))
	}
	for i, share := range arbiterShares {
		if share > 0 {
			bk.SendCoins(realmAddr, m.Votes[i].Arbiter, chain.NewCoins(chain.NewCoin(Denom, share)))
		}
	}

	chain.Emit(
		"DisputeResolved",
		"id", strconv.FormatUint(b.ID, 10),
		"milestoneIdx", strconv.Itoa(m.Index),
		"consensusBps", strconv.FormatInt(consensusBps, 10),
		"contributorPaid", strconv.FormatInt(contribPay, 10),
		"sponsorRefunded", strconv.FormatInt(sponsorRef, 10),
		"arbiterFeePaid", strconv.FormatInt(feePool, 10),
	)

	return true
}

// ClawbackExpired allows the sponsor to reclaim escrowed ugnot from eligible
// non-disputed milestones once deadlineUnix has elapsed. Active disputed
// milestones remain safely locked in escrow until arbiters resolve them.
func ClawbackExpired(cur realm, bountyID uint64) int64 {
	b := mustGetBounty(bountyID)
	caller := cur.Previous().Address()

	if caller != b.Sponsor {
		panic("BountyForge: only sponsor may claw back expired bounty")
	}
	now := time.Now().Unix()
	if now < b.DeadlineUnix {
		panic("BountyForge: bounty deadline has not elapsed yet")
	}

	var refund int64
	for _, m := range b.Milestones {
		if bountymath.CanClawbackMilestone(now, b.DeadlineUnix, m.Status) {
			m.Status = bountymath.MilestoneClawedBack
			m.SponsorRefunded = m.Amount
			m.SettledAt = now
			refund += m.Amount
		}
	}
	if refund == 0 {
		panic("BountyForge: no eligible expired milestones to claw back")
	}

	// Checks-Effects-Interactions: commit state updates before external transfer.
	b.RemainingEscrow -= refund
	totalEscrowLiability -= refund
	totalRefundedSponsor += refund
	maybeFinalizeBounty(b, now, true)

	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), b.Sponsor, chain.NewCoins(chain.NewCoin(Denom, refund)))

	chain.Emit(
		"BountyClawedBack",
		"id", strconv.FormatUint(b.ID, 10),
		"sponsor", string(b.Sponsor),
		"refunded", strconv.FormatInt(refund, 10),
		"remainingEscrow", strconv.FormatInt(b.RemainingEscrow, 10),
	)

	return refund
}

// --- Read-Only Protocol Getters (RPC / Web Explorer / AI Agent ready) ---

func TotalBounties() uint64           { return totalBounties }
func ActiveBounties() uint64          { return activeBounties }
func TotalProofsAnchored() uint64     { return totalProofsAnchored }
func TotalDisputesResolved() uint64   { return totalDisputesResolved }
func TotalEscrowLiability() int64     { return totalEscrowLiability }
func TotalVolumeUgnot() int64         { return totalVolumeUgnot }
func VaultBalanceUgnot() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(realmPath), Denom)
}

// GetStatsJSON returns protocol-wide escrow, proof, dispute, and solvency metrics as JSON.
func GetStatsJSON() string {
	vaultBal := VaultBalanceUgnot()
	solvent := vaultBal >= totalEscrowLiability
	now := time.Now().Unix()

	var sb strings.Builder
	sb.WriteString(`{"totalBounties":`)
	sb.WriteString(strconv.FormatUint(totalBounties, 10))
	sb.WriteString(`,"activeBounties":`)
	sb.WriteString(strconv.FormatUint(activeBounties, 10))
	sb.WriteString(`,"totalMilestones":`)
	sb.WriteString(strconv.FormatUint(totalMilestonesCount, 10))
	sb.WriteString(`,"totalProofsAnchored":`)
	sb.WriteString(strconv.FormatUint(totalProofsAnchored, 10))
	sb.WriteString(`,"totalDisputesOpened":`)
	sb.WriteString(strconv.FormatUint(totalDisputesOpened, 10))
	sb.WriteString(`,"activeDisputes":`)
	sb.WriteString(strconv.FormatUint(activeDisputes, 10))
	sb.WriteString(`,"totalDisputesResolved":`)
	sb.WriteString(strconv.FormatUint(totalDisputesResolved, 10))
	sb.WriteString(`,"totalVolumeUgnot":`)
	sb.WriteString(strconv.FormatInt(totalVolumeUgnot, 10))
	sb.WriteString(`,"totalEscrowLiabilityUgnot":`)
	sb.WriteString(strconv.FormatInt(totalEscrowLiability, 10))
	sb.WriteString(`,"vaultBalanceUgnot":`)
	sb.WriteString(strconv.FormatInt(vaultBal, 10))
	sb.WriteString(`,"totalPaidContributorUgnot":`)
	sb.WriteString(strconv.FormatInt(totalPaidContributor, 10))
	sb.WriteString(`,"totalRefundedSponsorUgnot":`)
	sb.WriteString(strconv.FormatInt(totalRefundedSponsor, 10))
	sb.WriteString(`,"totalArbiterFeesUgnot":`)
	sb.WriteString(strconv.FormatInt(totalArbiterFeesPaid, 10))
	sb.WriteString(`,"solvent":`)
	sb.WriteString(strconv.FormatBool(solvent))
	sb.WriteString(`,"nowUnix":`)
	sb.WriteString(strconv.FormatInt(now, 10))
	sb.WriteByte('}')
	return sb.String()
}

// GetBountyJSON returns a single bounty's full state serialized as JSON.
func GetBountyJSON(id uint64) string {
	return mustGetBounty(id).ToJSON(time.Now().Unix())
}

// ListBountiesJSON returns paginated bounties (newest first) as a JSON array.
func ListBountiesJSON(offset int, limit int) string {
	offset, limit = normalizePage(offset, limit)
	now := time.Now().Unix()

	var sb strings.Builder
	sb.WriteByte('[')
	first := true
	bountiesByID.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		b := v.(*Bounty)
		if !first {
			sb.WriteByte(',')
		}
		first = false
		sb.WriteString(b.ToJSON(now))
		return false
	})
	sb.WriteByte(']')
	return sb.String()
}

// LookupProofJSON queries the on-chain SHA-256 Proof Registry for a deliverable hash.
func LookupProofJSON(proofSHA256 string) string {
	raw := proofIndex.Get(proofSHA256)
	if raw == nil {
		return `{"found":false}`
	}
	return raw.(*ProofEntry).ToJSON()
}

// --- Internal Helpers ---

func mustReadUgnotDeposit() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("BountyForge: must send strictly positive ugnot (single denom)")
	}
	return sent[0].Amount
}

func mustParseArbiters(csv string, sponsor address, realmAddr address) []address {
	trimmed := strings.TrimSpace(csv)
	if trimmed == "" {
		panic("BountyForge: arbitersCSV cannot be empty")
	}
	parts := strings.Split(trimmed, ",")
	if len(parts) > bountymath.MaxArbiters {
		panic("BountyForge: arbiter count exceeds maximum of 9")
	}
	out := make([]address, 0, len(parts))
	for _, raw := range parts {
		tok := strings.TrimSpace(raw)
		addr := address(tok)
		if !addr.IsValid() {
			panic("BountyForge: invalid arbiter address")
		}
		if addr == sponsor {
			panic("BountyForge: sponsor cannot be an arbiter on own bounty")
		}
		if addr == realmAddr {
			panic("BountyForge: realm cannot be an arbiter")
		}
		for _, prev := range out {
			if prev == addr {
				panic("BountyForge: duplicate arbiter address")
			}
		}
		out = append(out, addr)
	}
	return out
}

func mustGetBounty(id uint64) *Bounty {
	if id == 0 {
		panic("BountyForge: bounty not found")
	}
	raw := bountiesByID.Get(seqid.ID(id).String())
	if raw == nil {
		panic("BountyForge: bounty not found")
	}
	return raw.(*Bounty)
}

func mustGetMilestone(b *Bounty, idx int) *Milestone {
	if idx < 0 || idx >= len(b.Milestones) {
		panic("BountyForge: milestone index out of range")
	}
	return b.Milestones[idx]
}

func isSafeDeliverableURI(uri string) bool {
	if len(uri) == 0 || len(uri) > MaxURILen {
		return false
	}
	return strings.HasPrefix(uri, "https://") ||
		strings.HasPrefix(uri, "ipfs://") ||
		strings.HasPrefix(uri, "git://") ||
		strings.HasPrefix(uri, "gno.land/")
}

func maybeFinalizeBounty(b *Bounty, now int64, viaClawback bool) {
	if b.Status == bountymath.BountySettled || b.Status == bountymath.BountyExpired {
		return
	}
	for _, m := range b.Milestones {
		if m.Status != bountymath.MilestoneApproved &&
			m.Status != bountymath.MilestoneResolved &&
			m.Status != bountymath.MilestoneClawedBack {
			return
		}
	}
	if b.RemainingEscrow != 0 {
		panic("BountyForge: non-zero remaining escrow on finalized bounty")
	}
	if viaClawback {
		b.Status = bountymath.BountyExpired
	} else {
		b.Status = bountymath.BountySettled
	}
	b.FinalizedAt = now
	activeBounties--
}

func indexKey(addr address, idKey string) string {
	return string(addr) + "/" + idKey
}

func normalizePage(offset, limit int) (int, int) {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 {
		limit = DefaultPageLimit
	}
	if limit > MaxPageLimit {
		limit = MaxPageLimit
	}
	return offset, limit
}
