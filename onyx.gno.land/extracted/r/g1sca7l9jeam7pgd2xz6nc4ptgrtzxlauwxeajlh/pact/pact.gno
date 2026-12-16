package pact

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1sca7l9jeam7pgd2xz6nc4ptgrtzxlauwxeajlh/splitmath"
)

var (
	pacts              = avl.NewTree() // key: pactKey(id) -> *Pact
	nextPactID         uint64 = 1
	totalLockedUgnot   int64
	totalReleasedUgnot int64
	totalRefundedUgnot int64
	completedCount     uint64
)

// CreatePact creates and atomically funds a new multi-milestone escrow pact
// with automatic team revenue splits. Any sent ugnot above the exact milestone
// total is immediately refunded to the client.
//
// Parameters:
//   - title: short contract title (1..120 chars)
//   - summary: scope summary (0..500 chars)
//   - arbiterStr: optional third-party dispute arbiter address (or "")
//   - splitsSpec: comma-separated "g1addr:bps:Label" summing to 10000 bps
//   - milestonesSpec: comma-separated "Milestone Title:ugnotAmount"
//   - deadlineUnix: unix timestamp after which unfunded/unsubmitted milestones can be refunded (0 = +30 days)
func CreatePact(
	cur realm,
	title string,
	summary string,
	arbiterStr string,
	splitsSpec string,
	milestonesSpec string,
	deadlineUnix int64,
) uint64 {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}

	title = strings.TrimSpace(title)
	summary = strings.TrimSpace(summary)
	arbiterStr = strings.TrimSpace(arbiterStr)

	if title == "" || len(title) > MaxTitleLen {
		panic(ErrInvalidTitle)
	}
	if len(summary) > MaxSummaryLen {
		panic(ErrInvalidSummary)
	}

	var arbiter address
	if arbiterStr != "" {
		arbiter = address(arbiterStr)
		if !arbiter.IsValid() {
			panic(ErrInvalidArbiter)
		}
	}

	recipients, err := splitmath.ParseSplits(splitsSpec)
	if err != nil {
		panic(err)
	}

	now := time.Now().Unix()
	milestones, totalRequired, err := parseMilestones(milestonesSpec, now)
	if err != nil {
		panic(err)
	}

	if deadlineUnix <= 0 {
		deadlineUnix = now + 30*24*3600
	}

	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent < totalRequired {
		panic(ErrInsufficientFunds)
	}

	client := cur.Previous().Address()
	realmAddr := cur.Address()
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	// Refund any overpayment atomically so no excess ugnot is ever trapped.
	if excess := sent - totalRequired; excess > 0 {
		banker_.SendCoins(realmAddr, client, chain.NewCoins(chain.NewCoin("ugnot", excess)))
	}

	id := nextPactID
	nextPactID++

	p := &Pact{
		ID:            id,
		Title:         title,
		Summary:       summary,
		Client:        client,
		Arbiter:       arbiter,
		Recipients:    recipients,
		Milestones:    milestones,
		TotalUgnot:    totalRequired,
		CreatedAt:     now,
		DeadlineUnix:  deadlineUnix,
		CreatedHeight: runtime.ChainHeight(),
	}

	pacts.Set(pactKey(id), p)
	totalLockedUgnot += totalRequired

	chain.Emit(
		"PactCreated",
		"id", strconv.FormatUint(id, 10),
		"client", client.String(),
		"total_ugnot", strconv.FormatInt(totalRequired, 10),
		"milestones", strconv.Itoa(len(milestones)),
		"recipients", strconv.Itoa(len(recipients)),
	)

	return id
}

// SubmitMilestone lets any team recipient attach a deliverable proof URL/note
// for a funded milestone, moving it into review.
func SubmitMilestone(cur realm, pactID uint64, milestoneIdx int, proofURL string) {
	p := mustGetPact(pactID)
	caller := cur.Previous().Address()
	if !p.IsRecipient(caller) {
		panic(ErrUnauthorized)
	}

	m := mustGetMilestone(p, milestoneIdx)
	if m.Status != StatusFunded {
		panic(ErrInvalidState)
	}

	proofURL = strings.TrimSpace(proofURL)
	if proofURL == "" || len(proofURL) > MaxProofLen {
		panic(ErrInvalidProof)
	}

	m.Status = StatusSubmitted
	m.ProofURL = proofURL
	m.UpdatedAt = time.Now().Unix()

	chain.Emit(
		"MilestoneSubmitted",
		"pact_id", strconv.FormatUint(pactID, 10),
		"milestone", strconv.Itoa(milestoneIdx),
		"by", caller.String(),
		"proof", proofURL,
	)
}

// ApproveMilestone allows the client to approve a Funded or Submitted milestone
// and atomically distribute its ugnot across all split recipients.
func ApproveMilestone(cur realm, pactID uint64, milestoneIdx int) {
	p := mustGetPact(pactID)
	caller := cur.Previous().Address()
	if caller != p.Client {
		panic(ErrUnauthorized)
	}

	m := mustGetMilestone(p, milestoneIdx)
	if m.Status != StatusFunded && m.Status != StatusSubmitted {
		panic(ErrInvalidState)
	}

	releaseMilestone(cur, p, milestoneIdx)
}

// OpenDispute lets either the client or any split recipient flag a Submitted
// milestone for arbiter review.
func OpenDispute(cur realm, pactID uint64, milestoneIdx int, reason string) {
	p := mustGetPact(pactID)
	if p.Arbiter == "" {
		panic(ErrNoArbiter)
	}

	caller := cur.Previous().Address()
	if caller != p.Client && !p.IsRecipient(caller) {
		panic(ErrUnauthorized)
	}

	m := mustGetMilestone(p, milestoneIdx)
	if m.Status != StatusSubmitted {
		panic(ErrInvalidState)
	}

	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > MaxReasonLen {
		panic(ErrInvalidReason)
	}

	m.Status = StatusDisputed
	m.DisputeNote = reason
	m.UpdatedAt = time.Now().Unix()

	chain.Emit(
		"MilestoneDisputed",
		"pact_id", strconv.FormatUint(pactID, 10),
		"milestone", strconv.Itoa(milestoneIdx),
		"by", caller.String(),
		"reason", reason,
	)
}

// ResolveDispute lets the designated arbiter settle a Disputed milestone either
// in favor of the team (releaseToTeam=true) or back to the client (false).
func ResolveDispute(cur realm, pactID uint64, milestoneIdx int, releaseToTeam bool) {
	p := mustGetPact(pactID)
	if p.Arbiter == "" {
		panic(ErrNoArbiter)
	}

	caller := cur.Previous().Address()
	if caller != p.Arbiter {
		panic(ErrUnauthorized)
	}

	m := mustGetMilestone(p, milestoneIdx)
	if m.Status != StatusDisputed {
		panic(ErrInvalidState)
	}

	if releaseToTeam {
		releaseMilestone(cur, p, milestoneIdx)
	} else {
		refundMilestone(cur, p, milestoneIdx)
	}

	outcome := "refunded"
	if releaseToTeam {
		outcome = "released"
	}
	chain.Emit(
		"DisputeResolved",
		"pact_id", strconv.FormatUint(pactID, 10),
		"milestone", strconv.Itoa(milestoneIdx),
		"arbiter", caller.String(),
		"outcome", outcome,
	)
}

// ClaimTimeoutRefund lets the client reclaim locked ugnot for any unsubmitted
// milestone once the pact deadline has elapsed.
func ClaimTimeoutRefund(cur realm, pactID uint64, milestoneIdx int) {
	p := mustGetPact(pactID)
	caller := cur.Previous().Address()
	if caller != p.Client {
		panic(ErrUnauthorized)
	}

	if time.Now().Unix() <= p.DeadlineUnix {
		panic(ErrDeadlineNotReached)
	}

	m := mustGetMilestone(p, milestoneIdx)
	if m.Status != StatusFunded {
		panic(ErrInvalidState)
	}

	refundMilestone(cur, p, milestoneIdx)
}

// releaseMilestone executes the dust-free split disbursement for one milestone.
func releaseMilestone(cur realm, p *Pact, idx int) {
	wasSettled := p.IsSettled()
	m := &p.Milestones[idx]
	payouts, err := splitmath.ComputePayouts(m.AmountUgnot, p.Recipients)
	if err != nil {
		panic(err)
	}

	// Update state before external transfers (checks-effects-interactions).
	m.Status = StatusReleased
	m.UpdatedAt = time.Now().Unix()
	p.ReleasedUgnot += m.AmountUgnot
	totalLockedUgnot -= m.AmountUgnot
	totalReleasedUgnot += m.AmountUgnot
	if !wasSettled && p.IsSettled() {
		completedCount++
	}

	realmAddr := cur.Address()
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for i, rec := range p.Recipients {
		if payouts[i] > 0 {
			banker_.SendCoins(realmAddr, rec.Address, chain.NewCoins(chain.NewCoin("ugnot", payouts[i])))
		}
	}

	chain.Emit(
		"MilestoneReleased",
		"pact_id", strconv.FormatUint(p.ID, 10),
		"milestone", strconv.Itoa(idx),
		"amount_ugnot", strconv.FormatInt(m.AmountUgnot, 10),
	)
}

// refundMilestone returns a single milestone's locked ugnot to the client.
func refundMilestone(cur realm, p *Pact, idx int) {
	wasSettled := p.IsSettled()
	m := &p.Milestones[idx]

	m.Status = StatusRefunded
	m.UpdatedAt = time.Now().Unix()
	p.RefundedUgnot += m.AmountUgnot
	totalLockedUgnot -= m.AmountUgnot
	totalRefundedUgnot += m.AmountUgnot
	if !wasSettled && p.IsSettled() {
		completedCount++
	}

	realmAddr := cur.Address()
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(realmAddr, p.Client, chain.NewCoins(chain.NewCoin("ugnot", m.AmountUgnot)))

	chain.Emit(
		"MilestoneRefunded",
		"pact_id", strconv.FormatUint(p.ID, 10),
		"milestone", strconv.Itoa(idx),
		"amount_ugnot", strconv.FormatInt(m.AmountUgnot, 10),
	)
}

func mustGetPact(id uint64) *Pact {
	val := pacts.Get(pactKey(id))
	if val == nil {
		panic(ErrPactNotFound)
	}
	return val.(*Pact)
}

func mustGetMilestone(p *Pact, idx int) *Milestone {
	if idx < 0 || idx >= len(p.Milestones) {
		panic(ErrInvalidMilestoneID)
	}
	return &p.Milestones[idx]
}

// GetPactCount returns the total number of pacts created.
func GetPactCount() int {
	return pacts.Size()
}

// GetStats returns (totalPacts, lockedUgnot, releasedUgnot, refundedUgnot, completed).
func GetStats() (int, int64, int64, int64, uint64) {
	return pacts.Size(), totalLockedUgnot, totalReleasedUgnot, totalRefundedUgnot, completedCount
}
