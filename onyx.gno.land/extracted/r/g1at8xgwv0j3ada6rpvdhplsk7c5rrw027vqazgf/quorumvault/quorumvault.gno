// Package quorumvault implements a milestone-based on-chain escrow and
// multi-reviewer bounty vault on Gno.land.
//
// Sponsors lock ugnot into discrete milestones with a reviewer committee and
// an M-of-N approval quorum. Beneficiaries submit verifiable deliverable proofs
// per milestone; once M distinct reviewers approve a milestone, its ugnot
// allocation is atomically released from realm escrow to the beneficiary.
package quorumvault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	DenomUgnot = "ugnot"

	StatusActive    = "ACTIVE"
	StatusCompleted = "COMPLETED"
	StatusCancelled = "CANCELLED"

	MilestonePending   = "PENDING"
	MilestoneSubmitted = "SUBMITTED"
	MilestoneReleased  = "RELEASED"
	MilestoneCancelled = "CANCELLED"
)

type Milestone struct {
	Index      int
	Title      string
	Amount     int64
	Status     string
	ProofURL   string
	Summary    string
	Approvals  []address
	ReleasedAt time.Time
}

type Vault struct {
	ID             uint64
	Title          string
	Description    string
	Sponsor        address
	Beneficiary    address
	Reviewers      []address
	Quorum         int
	TotalAmount    int64
	ReleasedAmount int64
	RefundedAmount int64
	Status         string
	CreatedAt      time.Time
	Milestones     []*Milestone
}

// VaultSummary is an immutable value snapshot safe to return to callers.
type VaultSummary struct {
	ID             uint64
	Title          string
	Sponsor        address
	Beneficiary    address
	Quorum         int
	ReviewerCount  int
	MilestoneCount int
	TotalAmount    int64
	ReleasedAmount int64
	RefundedAmount int64
	Status         string
}

var (
	vaults         *avl.Tree // seqid string -> *Vault
	idGen          seqid.ID
	totalEscrowed  int64
	totalReleased  int64
	totalRefunded  int64
	totalVaults    uint64
)

func init() {
	vaults = avl.NewTree()
}

// CreateVault creates a new milestone escrow vault funded in ugnot.
//
// Parameters:
//   - title, description: human-readable bounty/project metadata
//   - beneficiary: recipient address that submits deliverables and receives payouts
//   - reviewersCSV: comma-separated list of distinct reviewer addresses
//   - quorum: minimum reviewer approvals required per milestone (1 <= quorum <= len(reviewers))
//   - milestoneTitlesCSV: pipe-separated ("|") milestone titles
//   - milestoneAmountsCSV: comma-separated ugnot amounts matching milestoneTitlesCSV
//
// The caller must attach at least sum(milestoneAmounts) ugnot via -send.
// Any excess ugnot attached in OriginSend is refunded to the sponsor.
func CreateVault(
	cur realm,
	title string,
	description string,
	beneficiary address,
	reviewersCSV string,
	quorum int,
	milestoneTitlesCSV string,
	milestoneAmountsCSV string,
) uint64 {
	// Strictly require a direct EOA user call when inspecting OriginSend()
	// to prevent ephemeral `maketx run` realms from draining realm funds.
	if !cur.Previous().IsUserCall() {
		panic("quorumvault: CreateVault requires a direct user call")
	}

	title = strings.TrimSpace(title)
	description = strings.TrimSpace(description)
	if title == "" || len(title) > 120 {
		panic("quorumvault: title must be 1..120 characters")
	}
	if len(description) > 1000 {
		panic("quorumvault: description exceeds 1000 characters")
	}
	if !beneficiary.IsValid() {
		panic("quorumvault: invalid beneficiary address")
	}

	reviewers := parseUniqueAddresses(reviewersCSV)
	if len(reviewers) == 0 || len(reviewers) > 15 {
		panic("quorumvault: must specify 1..15 unique reviewers")
	}
	if quorum < 1 || quorum > len(reviewers) {
		panic("quorumvault: quorum must be between 1 and len(reviewers)")
	}

	milestones, requiredTotal := parseMilestones(milestoneTitlesCSV, milestoneAmountsCSV)

	sent := unsafe.OriginSend()
	sentUgnot := sent.AmountOf(DenomUgnot)
	if sentUgnot < requiredTotal {
		panic("quorumvault: insufficient ugnot sent for milestones")
	}

	sponsor := cur.Previous().Address()
	realmAddr := cur.Address()
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	if bnk.GetCoin(realmAddr, DenomUgnot) < requiredTotal {
		panic("quorumvault: realm balance below required escrow")
	}

	// Refund any overpayment back to sponsor.
	excess := sentUgnot - requiredTotal
	if excess > 0 {
		bnk.SendCoins(realmAddr, sponsor, chain.NewCoins(chain.NewCoin(DenomUgnot, excess)))
	}

	nextID := idGen.Next()
	v := &Vault{
		ID:          uint64(nextID),
		Title:       title,
		Description: description,
		Sponsor:     sponsor,
		Beneficiary: beneficiary,
		Reviewers:   reviewers,
		Quorum:      quorum,
		TotalAmount: requiredTotal,
		Status:      StatusActive,
		CreatedAt:   time.Now(),
		Milestones:  milestones,
	}

	vaults.Set(nextID.String(), v)
	totalVaults++
	totalEscrowed += requiredTotal

	chain.Emit(
		"VaultCreated",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"sponsor", sponsor.String(),
		"beneficiary", beneficiary.String(),
		"total_ugnot", strconv.FormatInt(requiredTotal, 10),
		"quorum", strconv.Itoa(quorum),
	)

	return v.ID
}

// SubmitDeliverable lets the vault beneficiary attach a verifiable proof URL
// and summary to a pending or previously submitted milestone.
func SubmitDeliverable(cur realm, vaultID uint64, milestoneIdx int, proofURL string, summary string) {
	v := mustGetVault(vaultID)
	if v.Status != StatusActive {
		panic("quorumvault: vault is not active")
	}

	caller := cur.Previous().Address()
	if caller != v.Beneficiary {
		panic("quorumvault: only beneficiary can submit deliverables")
	}

	m := mustGetMilestone(v, milestoneIdx)
	if m.Status == MilestoneReleased || m.Status == MilestoneCancelled {
		panic("quorumvault: milestone is already finalized")
	}

	proofURL = strings.TrimSpace(proofURL)
	summary = strings.TrimSpace(summary)
	if proofURL == "" || len(proofURL) > 300 {
		panic("quorumvault: proofURL must be 1..300 characters")
	}
	if !strings.HasPrefix(proofURL, "https://") && !strings.HasPrefix(proofURL, "http://") {
		panic("quorumvault: proofURL must start with https:// or http://")
	}
	if summary == "" || len(summary) > 500 {
		panic("quorumvault: summary must be 1..500 characters")
	}

	m.ProofURL = proofURL
	m.Summary = summary
	m.Status = MilestoneSubmitted

	chain.Emit(
		"DeliverableSubmitted",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"beneficiary", caller.String(),
	)
}

// ApproveMilestone records a reviewer's approval for a submitted milestone.
// When distinct approvals reach the vault's quorum, the milestone's ugnot
// escrow is atomically transferred to the beneficiary.
func ApproveMilestone(cur realm, vaultID uint64, milestoneIdx int) bool {
	v := mustGetVault(vaultID)
	if v.Status != StatusActive {
		panic("quorumvault: vault is not active")
	}

	caller := cur.Previous().Address()
	if !isReviewer(v, caller) {
		panic("quorumvault: caller is not an authorized reviewer")
	}

	m := mustGetMilestone(v, milestoneIdx)
	if m.Status != MilestoneSubmitted {
		panic("quorumvault: milestone must be SUBMITTED before approval")
	}
	if hasApproved(m, caller) {
		panic("quorumvault: reviewer already approved this milestone")
	}

	m.Approvals = append(m.Approvals, caller)

	chain.Emit(
		"MilestoneApproved",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"reviewer", caller.String(),
		"approvals", strconv.Itoa(len(m.Approvals)),
	)

	if len(m.Approvals) < v.Quorum {
		return false
	}

	// Quorum reached: update state before external coin transfer.
	m.Status = MilestoneReleased
	m.ReleasedAt = time.Now()
	v.ReleasedAmount += m.Amount
	totalReleased += m.Amount

	if allMilestonesFinal(v) {
		v.Status = StatusCompleted
	}

	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), v.Beneficiary, chain.NewCoins(chain.NewCoin(DenomUgnot, m.Amount)))

	chain.Emit(
		"MilestoneReleased",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"milestone_idx", strconv.Itoa(milestoneIdx),
		"beneficiary", v.Beneficiary.String(),
		"amount_ugnot", strconv.FormatInt(m.Amount, 10),
	)

	return true
}

// CancelVault allows the sponsor to cancel an active vault and reclaim ugnot
// locked in milestones that have not yet been released.
func CancelVault(cur realm, vaultID uint64) int64 {
	v := mustGetVault(vaultID)
	if v.Status != StatusActive {
		panic("quorumvault: vault is not active")
	}

	caller := cur.Previous().Address()
	if caller != v.Sponsor {
		panic("quorumvault: only sponsor can cancel vault")
	}

	var refund int64
	for _, m := range v.Milestones {
		if m.Status != MilestoneReleased {
			m.Status = MilestoneCancelled
			refund += m.Amount
		}
	}

	v.Status = StatusCancelled
	v.RefundedAmount += refund
	totalRefunded += refund

	if refund > 0 {
		bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bnk.SendCoins(cur.Address(), v.Sponsor, chain.NewCoins(chain.NewCoin(DenomUgnot, refund)))
	}

	chain.Emit(
		"VaultCancelled",
		"vault_id", strconv.FormatUint(v.ID, 10),
		"sponsor", v.Sponsor.String(),
		"refund_ugnot", strconv.FormatInt(refund, 10),
	)

	return refund
}

// GetVaultSummary returns a read-only value copy of a vault's core fields.
func GetVaultSummary(vaultID uint64) VaultSummary {
	v := mustGetVault(vaultID)
	return VaultSummary{
		ID:             v.ID,
		Title:          v.Title,
		Sponsor:        v.Sponsor,
		Beneficiary:    v.Beneficiary,
		Quorum:         v.Quorum,
		ReviewerCount:  len(v.Reviewers),
		MilestoneCount: len(v.Milestones),
		TotalAmount:    v.TotalAmount,
		ReleasedAmount: v.ReleasedAmount,
		RefundedAmount: v.RefundedAmount,
		Status:         v.Status,
	}
}

// GetProtocolStats returns aggregate vault count, total escrowed, released, and refunded ugnot.
func GetProtocolStats() (uint64, int64, int64, int64) {
	return totalVaults, totalEscrowed, totalReleased, totalRefunded
}

func mustGetVault(vaultID uint64) *Vault {
	key := seqid.ID(vaultID).String()
	raw := vaults.Get(key)
	if raw == nil {
		panic("quorumvault: vault not found")
	}
	return raw.(*Vault)
}

func mustGetMilestone(v *Vault, idx int) *Milestone {
	if idx < 0 || idx >= len(v.Milestones) {
		panic("quorumvault: milestone index out of range")
	}
	return v.Milestones[idx]
}

func isReviewer(v *Vault, addr address) bool {
	for _, r := range v.Reviewers {
		if r == addr {
			return true
		}
	}
	return false
}

func hasApproved(m *Milestone, addr address) bool {
	for _, a := range m.Approvals {
		if a == addr {
			return true
		}
	}
	return false
}

func allMilestonesFinal(v *Vault) bool {
	for _, m := range v.Milestones {
		if m.Status != MilestoneReleased {
			return false
		}
	}
	return true
}

func parseUniqueAddresses(csv string) []address {
	parts := strings.Split(csv, ",")
	out := make([]address, 0, len(parts))
	seen := make(map[string]bool)
	for _, raw := range parts {
		s := strings.TrimSpace(raw)
		if s == "" {
			continue
		}
		addr := address(s)
		if !addr.IsValid() {
			panic("quorumvault: invalid reviewer address: " + s)
		}
		if seen[s] {
			panic("quorumvault: duplicate reviewer address: " + s)
		}
		seen[s] = true
		out = append(out, addr)
	}
	return out
}

func parseMilestones(titlesCSV string, amountsCSV string) ([]*Milestone, int64) {
	titleParts := strings.Split(titlesCSV, "|")
	amountParts := strings.Split(amountsCSV, ",")
	if len(titleParts) == 0 || len(titleParts) > 12 {
		panic("quorumvault: must specify 1..12 milestones")
	}
	if len(titleParts) != len(amountParts) {
		panic("quorumvault: milestone titles and amounts count mismatch")
	}

	milestones := make([]*Milestone, 0, len(titleParts))
	var total int64
	for i := range titleParts {
		t := strings.TrimSpace(titleParts[i])
		if t == "" || len(t) > 100 {
			panic("quorumvault: milestone title must be 1..100 characters")
		}
		amt, err := strconv.ParseInt(strings.TrimSpace(amountParts[i]), 10, 64)
		if err != nil || amt <= 0 {
			panic("quorumvault: milestone amount must be a positive integer (ugnot)")
		}
		total += amt
		milestones = append(milestones, &Milestone{
			Index:  i,
			Title:  t,
			Amount: amt,
			Status: MilestonePending,
		})
	}
	return milestones, total
}
