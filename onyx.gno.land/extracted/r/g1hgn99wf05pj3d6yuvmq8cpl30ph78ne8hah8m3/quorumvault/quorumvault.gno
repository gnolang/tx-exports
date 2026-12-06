// Package quorumvault implements a deterministic M-of-N multi-signature treasury
// realm on Gno.land with value-scaled timelock queues, weighted two-bucket rolling
// epoch spending caps, and a guardian emergency circuit breaker.
//
// Security Properties (Gno v1.8 / Onyx-1):
//   - Anti-phishing caller auth: strictly uses cur.Previous().Address() (never OriginCaller).
//   - Anti-phantom-send deposit guard: requires cur.Previous().IsUserCall() + single-denom
//     ugnot check + explicit solvency invariant (realmBalance >= totalVaultFunds + deposit).
//   - Rolling epoch cap: weighted two-bucket carry-over blocks epoch-boundary double-drain attacks.
//   - Revoke-safe timelock: dropping below threshold resets EarliestExecUnix so delays cannot be pre-aged.
//   - Checks-Effects-Interactions: state, vault balance, epoch spend, and totalVaultFunds update
//     before banker.SendCoins executes.
package quorumvault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"math"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/policymath"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	// Denom is the native Gno.land denomination managed by QuorumVault treasuries.
	Denom = "ugnot"
	// MaxNameLen caps vault names to bound storage usage.
	MaxNameLen = 120
	// MaxMemoLen caps proposal memos and pause reasons.
	MaxMemoLen = 200
	// DefaultPageLimit is the default page size for JSON listing getters.
	DefaultPageLimit = 50
	// MaxPageLimit caps JSON page queries to keep gas bounded.
	MaxPageLimit = 100

	realmPath = "gno.land/r/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/quorumvault"
)

var (
	nextVaultID        seqid.ID
	nextProposalID     seqid.ID
	vaultsByID         avl.Tree // seqid.ID(vaultID).String() -> *Vault
	proposalsByID      avl.Tree // seqid.ID(propID).String() -> *Proposal
	vaultProposalIndex avl.Tree // "<vaultSeqID>/<propSeqID>" -> uint64(propID)

	totalVaults            uint64
	pausedVaults           uint64
	totalProposals         uint64
	totalExecutedProposals uint64
	totalVaultFunds        int64
	totalDepositedUgnot    int64
	totalExecutedUgnot     int64
)

// CreateVault initializes a new M-of-N treasury vault with value-scaled timelock
// parameters, a rolling epoch spending cap, and an optional guardian circuit breaker.
// Accepts an optional initial ugnot deposit attached via OriginSend (direct EOA call required).
func CreateVault(
	cur realm,
	name string,
	signersCSV string,
	threshold int,
	epochCapUgnot int64,
	epochDurationSec int64,
	minDelaySec int64,
	maxDelaySec int64,
	guardian address,
) uint64 {
	trimmedName := strings.TrimSpace(name)
	if trimmedName == "" {
		panic("QuorumVault: vault name cannot be empty")
	}
	if len(trimmedName) > MaxNameLen {
		panic("QuorumVault: vault name exceeds max length of 120 bytes")
	}

	signers, parseErr := policymath.ParseAndCanonicalizeSigners(signersCSV)
	if parseErr != "" {
		panic("QuorumVault: " + parseErr)
	}
	if policyErr := policymath.ValidatePolicy(
		signers, threshold, epochCapUgnot, epochDurationSec, minDelaySec, maxDelaySec,
	); policyErr != "" {
		panic("QuorumVault: " + policyErr)
	}

	realmAddr := cur.Address()
	for _, s := range signers {
		if s == realmAddr {
			panic("QuorumVault: signer cannot be vault realm")
		}
	}
	if guardian != "" {
		if !guardian.IsValid() {
			panic("QuorumVault: invalid guardian address")
		}
		if guardian == realmAddr {
			panic("QuorumVault: guardian cannot be vault realm")
		}
	}

	creator := cur.Previous().Address()
	initialDeposit := readOptionalUgnotDeposit(cur)

	if initialDeposit > 0 {
		if totalVaultFunds > math.MaxInt64-initialDeposit || totalDepositedUgnot > math.MaxInt64-initialDeposit {
			panic("QuorumVault: vault accounting overflow")
		}
		vaultBal := banker.NewReadonlyBanker().GetCoin(realmAddr, Denom)
		if vaultBal < totalVaultFunds+initialDeposit {
			panic("QuorumVault: vault solvency check failed (deposit not credited)")
		}
	}

	id := uint64(nextVaultID.Next())
	now := time.Now().Unix()

	v := &Vault{
		ID:                  id,
		Name:                trimmedName,
		Creator:             creator,
		Signers:             signers,
		Threshold:           threshold,
		Guardian:            guardian,
		EpochCapUgnot:       epochCapUgnot,
		EpochDurationSec:    epochDurationSec,
		MinDelaySec:         minDelaySec,
		MaxDelaySec:         maxDelaySec,
		BalanceUgnot:        initialDeposit,
		TotalDepositedUgnot: initialDeposit,
		Epoch: policymath.EpochState{
			WindowStart: now,
		},
		CreatedAt: now,
	}

	vaultsByID.Set(seqid.ID(id).String(), v)
	totalVaults++
	totalVaultFunds += initialDeposit
	totalDepositedUgnot += initialDeposit

	chain.Emit(
		"VaultCreated",
		"vaultId", strconv.FormatUint(id, 10),
		"creator", string(creator),
		"threshold", strconv.Itoa(threshold),
		"signerCount", strconv.Itoa(len(signers)),
		"epochCapUgnot", strconv.FormatInt(epochCapUgnot, 10),
		"epochDurationSec", strconv.FormatInt(epochDurationSec, 10),
		"minDelaySec", strconv.FormatInt(minDelaySec, 10),
		"maxDelaySec", strconv.FormatInt(maxDelaySec, 10),
		"guardian", string(guardian),
		"initialDepositUgnot", strconv.FormatInt(initialDeposit, 10),
	)

	return id
}

// Deposit adds native ugnot funds into an existing vault treasury.
// Requires a direct user call (maketx call) with strictly positive single-denom ugnot.
func Deposit(cur realm, vaultID uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("QuorumVault: only direct user call (maketx call) accepted for deposits")
	}

	v := mustGetVault(vaultID)
	amount := mustReadPositiveUgnotDeposit()

	if v.BalanceUgnot > math.MaxInt64-amount ||
		v.TotalDepositedUgnot > math.MaxInt64-amount ||
		totalVaultFunds > math.MaxInt64-amount ||
		totalDepositedUgnot > math.MaxInt64-amount {
		panic("QuorumVault: deposit overflows int64")
	}

	vaultBal := banker.NewReadonlyBanker().GetCoin(cur.Address(), Denom)
	if vaultBal < totalVaultFunds+amount {
		panic("QuorumVault: vault solvency check failed (deposit not credited)")
	}

	v.BalanceUgnot += amount
	v.TotalDepositedUgnot += amount
	totalVaultFunds += amount
	totalDepositedUgnot += amount

	chain.Emit(
		"VaultDeposited",
		"vaultId", strconv.FormatUint(v.ID, 10),
		"depositor", string(cur.Previous().Address()),
		"amountUgnot", strconv.FormatInt(amount, 10),
		"newBalanceUgnot", strconv.FormatInt(v.BalanceUgnot, 10),
	)

	return v.BalanceUgnot
}

// ProposeTransfer creates a new treasury payout proposal (signer-only).
// Automatically records the proposer's approval #1 and starts the value-scaled
// timelock immediately if the vault threshold is 1.
func ProposeTransfer(
	cur realm,
	vaultID uint64,
	to address,
	amountUgnot int64,
	memo string,
) uint64 {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	if !v.IsSigner(caller) {
		panic("QuorumVault: only vault signer may propose transfer")
	}
	if v.Paused {
		panic("QuorumVault: vault is paused")
	}
	if !to.IsValid() {
		panic("QuorumVault: invalid recipient address")
	}
	if to == cur.Address() {
		panic("QuorumVault: recipient cannot be vault realm")
	}
	if amountUgnot <= 0 {
		panic("QuorumVault: transfer amount must be positive")
	}
	if len(memo) > MaxMemoLen {
		panic("QuorumVault: memo exceeds max length of 200 bytes")
	}

	now := time.Now().Unix()
	delay := policymath.RequiredDelaySec(amountUgnot, v.EpochCapUgnot, v.MinDelaySec, v.MaxDelaySec)

	propID := uint64(nextProposalID.Next())
	p := &Proposal{
		ID:               propID,
		VaultID:          v.ID,
		Proposer:         caller,
		To:               to,
		AmountUgnot:      amountUgnot,
		Memo:             strings.TrimSpace(memo),
		RequiredDelaySec: delay,
		CreatedAt:        now,
		Status:           StatusPending,
		ApprovalCount:    1,
	}
	p.Approvals.Set(string(caller), now)

	if policymath.HasQuorum(p.ApprovalCount, v.Threshold) {
		p.Status = StatusQueued
		p.QuorumReachedAt = now
		p.EarliestExecUnix = addTimeSafe(now, delay)
	}

	propKey := seqid.ID(propID).String()
	vaultKey := seqid.ID(v.ID).String()
	proposalsByID.Set(propKey, p)
	vaultProposalIndex.Set(vaultKey+"/"+propKey, propID)
	v.ProposalCount++
	totalProposals++

	chain.Emit(
		"ProposalCreated",
		"proposalId", strconv.FormatUint(propID, 10),
		"vaultId", strconv.FormatUint(v.ID, 10),
		"proposer", string(caller),
		"to", string(to),
		"amountUgnot", strconv.FormatInt(amountUgnot, 10),
		"requiredDelaySec", strconv.FormatInt(delay, 10),
		"status", p.Status,
		"earliestExecUnix", strconv.FormatInt(p.EarliestExecUnix, 10),
	)

	return propID
}

// ApproveProposal records a signer's approval on an active proposal.
// Rejects duplicate approvals. When approvals reach the vault threshold, the
// value-scaled timelock clock starts deterministically from the current block time.
func ApproveProposal(cur realm, proposalID uint64) int {
	p := mustGetProposal(proposalID)
	v := mustGetVault(p.VaultID)
	caller := cur.Previous().Address()

	if !v.IsSigner(caller) {
		panic("QuorumVault: only vault signer may approve proposal")
	}
	if p.Status == StatusExecuted {
		panic("QuorumVault: proposal already executed")
	}
	if p.Status == StatusCanceled {
		panic("QuorumVault: proposal is canceled")
	}
	if p.Approvals.Has(string(caller)) {
		panic("QuorumVault: signer already approved proposal")
	}

	now := time.Now().Unix()
	p.Approvals.Set(string(caller), now)
	p.ApprovalCount++

	justQueued := false
	if p.Status == StatusPending && policymath.HasQuorum(p.ApprovalCount, v.Threshold) {
		p.Status = StatusQueued
		p.QuorumReachedAt = now
		p.EarliestExecUnix = addTimeSafe(now, p.RequiredDelaySec)
		justQueued = true
	}

	chain.Emit(
		"ProposalApproved",
		"proposalId", strconv.FormatUint(p.ID, 10),
		"vaultId", strconv.FormatUint(v.ID, 10),
		"signer", string(caller),
		"approvals", strconv.Itoa(p.ApprovalCount),
		"threshold", strconv.Itoa(v.Threshold),
		"queued", strconv.FormatBool(justQueued),
		"earliestExecUnix", strconv.FormatInt(p.EarliestExecUnix, 10),
	)

	return p.ApprovalCount
}

// RevokeApproval removes a signer's prior approval before execution.
// If approval count drops below the vault threshold, the proposal reverts to Pending
// and its timelock clock is cleared so the delay must restart cleanly upon re-quorum.
func RevokeApproval(cur realm, proposalID uint64) int {
	p := mustGetProposal(proposalID)
	v := mustGetVault(p.VaultID)
	caller := cur.Previous().Address()

	if !v.IsSigner(caller) {
		panic("QuorumVault: only vault signer may revoke approval")
	}
	if p.Status == StatusExecuted {
		panic("QuorumVault: proposal already executed")
	}
	if p.Status == StatusCanceled {
		panic("QuorumVault: proposal is canceled")
	}
	if !p.Approvals.Has(string(caller)) {
		panic("QuorumVault: signer has not approved proposal")
	}

	p.Approvals.Remove(string(caller))
	p.ApprovalCount--

	if p.Status == StatusQueued && !policymath.HasQuorum(p.ApprovalCount, v.Threshold) {
		p.Status = StatusPending
		p.QuorumReachedAt = 0
		p.EarliestExecUnix = 0
	}

	chain.Emit(
		"ApprovalRevoked",
		"proposalId", strconv.FormatUint(p.ID, 10),
		"vaultId", strconv.FormatUint(v.ID, 10),
		"signer", string(caller),
		"approvals", strconv.Itoa(p.ApprovalCount),
		"status", p.Status,
	)

	return p.ApprovalCount
}

// ExecuteProposal enforces all five defense-in-depth treasury guards before settling:
//   1. Vault is NOT emergency-paused.
//   2. Proposal has reached M-of-N signer quorum.
//   3. Value-scaled timelock has elapsed (time.Now() >= earliestExecUnix).
//   4. Rolling two-bucket epoch spending cap accommodates the transfer.
//   5. Vault balance and realm solvency cover the exact payout.
func ExecuteProposal(cur realm, proposalID uint64) {
	p := mustGetProposal(proposalID)
	v := mustGetVault(p.VaultID)

	if p.Status == StatusExecuted {
		panic("QuorumVault: proposal already executed")
	}
	if p.Status == StatusCanceled {
		panic("QuorumVault: proposal is canceled")
	}
	if v.Paused {
		panic("QuorumVault: vault is paused")
	}
	if p.Status != StatusQueued || !policymath.HasQuorum(p.ApprovalCount, v.Threshold) {
		panic("QuorumVault: proposal has not reached quorum")
	}

	now := time.Now().Unix()
	if now < p.EarliestExecUnix {
		panic("QuorumVault: timelock not yet elapsed")
	}

	nextEpoch, capOK, capErr := policymath.CheckAndConsumeEpochCap(
		v.Epoch, p.AmountUgnot, v.EpochCapUgnot, v.EpochDurationSec, now,
	)
	if !capOK {
		panic("QuorumVault: " + capErr)
	}

	if v.BalanceUgnot < p.AmountUgnot {
		panic("QuorumVault: insufficient vault balance")
	}
	realmAddr := cur.Address()
	if banker.NewReadonlyBanker().GetCoin(realmAddr, Denom) < p.AmountUgnot {
		panic("QuorumVault: insufficient realm coin balance")
	}

	// Checks-Effects-Interactions: commit all state mutations before external transfer.
	v.Epoch = nextEpoch
	v.BalanceUgnot -= p.AmountUgnot
	v.TotalExecutedUgnot += p.AmountUgnot
	v.ExecutedCount++
	totalVaultFunds -= p.AmountUgnot
	totalExecutedUgnot += p.AmountUgnot
	totalExecutedProposals++
	p.Status = StatusExecuted
	p.ExecutedAt = now

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(realmAddr, p.To, chain.NewCoins(chain.NewCoin(Denom, p.AmountUgnot)))

	chain.Emit(
		"ProposalExecuted",
		"proposalId", strconv.FormatUint(p.ID, 10),
		"vaultId", strconv.FormatUint(v.ID, 10),
		"executor", string(cur.Previous().Address()),
		"to", string(p.To),
		"amountUgnot", strconv.FormatInt(p.AmountUgnot, 10),
		"remainingVaultBalanceUgnot", strconv.FormatInt(v.BalanceUgnot, 10),
	)
}

// CancelProposal permanently aborts a non-executed proposal.
// Authorized strictly for the original proposer or the vault's guardian.
func CancelProposal(cur realm, proposalID uint64) {
	p := mustGetProposal(proposalID)
	v := mustGetVault(p.VaultID)
	caller := cur.Previous().Address()

	if p.Status == StatusExecuted {
		panic("QuorumVault: proposal already executed")
	}
	if p.Status == StatusCanceled {
		panic("QuorumVault: proposal already canceled")
	}

	isProposer := caller == p.Proposer
	isGuardian := v.Guardian != "" && caller == v.Guardian
	if !isProposer && !isGuardian {
		panic("QuorumVault: only proposer or guardian may cancel proposal")
	}

	p.Status = StatusCanceled
	p.CanceledAt = time.Now().Unix()
	p.CanceledBy = caller

	chain.Emit(
		"ProposalCanceled",
		"proposalId", strconv.FormatUint(p.ID, 10),
		"vaultId", strconv.FormatUint(v.ID, 10),
		"canceledBy", string(caller),
	)
}

// EmergencyPause trips the vault's circuit breaker (guardian-only), blocking new
// proposals and halting execution of all queued transfers immediately.
func EmergencyPause(cur realm, vaultID uint64, reason string) {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()

	if v.Guardian == "" || caller != v.Guardian {
		panic("QuorumVault: only guardian may emergency pause vault")
	}
	if v.Paused {
		panic("QuorumVault: vault is already paused")
	}
	if len(reason) > MaxMemoLen {
		panic("QuorumVault: pause reason exceeds max length of 200 bytes")
	}

	now := time.Now().Unix()
	v.Paused = true
	v.PauseReason = strings.TrimSpace(reason)
	v.PausedAt = now
	v.UnpauseApprovals = avl.Tree{}
	pausedVaults++

	chain.Emit(
		"VaultPaused",
		"vaultId", strconv.FormatUint(v.ID, 10),
		"guardian", string(caller),
		"reason", v.PauseReason,
	)
}

// UnpauseVault clears an emergency pause either immediately via the vault's guardian
// OR via an M-of-N signer quorum override (preventing guardian key-loss liveness traps).
// Returns true when the vault is unpaused, or false when a signer unpause vote is recorded.
func UnpauseVault(cur realm, vaultID uint64) bool {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()

	if !v.Paused {
		panic("QuorumVault: vault is not paused")
	}

	now := time.Now().Unix()

	// Fast path: guardian lifts pause directly.
	if v.Guardian != "" && caller == v.Guardian {
		v.Paused = false
		v.PauseReason = ""
		v.PausedAt = 0
		v.UnpauseApprovals = avl.Tree{}
		pausedVaults--
		chain.Emit(
			"VaultUnpaused",
			"vaultId", strconv.FormatUint(v.ID, 10),
			"by", string(caller),
			"mode", "guardian",
		)
		return true
	}

	// Liveness safeguard: M-of-N signer quorum can always override and unpause.
	if v.IsSigner(caller) {
		if v.UnpauseApprovals.Has(string(caller)) {
			panic("QuorumVault: signer already voted to unpause")
		}
		v.UnpauseApprovals.Set(string(caller), now)
		votes := v.UnpauseApprovals.Size()
		if policymath.HasQuorum(votes, v.Threshold) {
			v.Paused = false
			v.PauseReason = ""
			v.PausedAt = 0
			v.UnpauseApprovals = avl.Tree{}
			pausedVaults--
			chain.Emit(
				"VaultUnpaused",
				"vaultId", strconv.FormatUint(v.ID, 10),
				"by", string(caller),
				"mode", "quorum",
			)
			return true
		}
		chain.Emit(
			"UnpauseVoteRecorded",
			"vaultId", strconv.FormatUint(v.ID, 10),
			"signer", string(caller),
			"votes", strconv.Itoa(votes),
			"threshold", strconv.Itoa(v.Threshold),
		)
		return false
	}

	panic("QuorumVault: only guardian or signer quorum may unpause vault")
}

// --- Read-Only Protocol Getters (RPC / Web Companion / Agent ready) ---

func TotalVaults() uint64      { return totalVaults }
func TotalProposals() uint64   { return totalProposals }
func TotalVaultFunds() int64   { return totalVaultFunds }
func PausedVaults() uint64     { return pausedVaults }

// GetVaultJSON returns a single vault's live state and rolling epoch metrics as JSON.
func GetVaultJSON(id uint64) string {
	return mustGetVault(id).ToJSON(time.Now().Unix())
}

// GetProposalJSON returns a single proposal's live state, approvals, and countdown as JSON.
func GetProposalJSON(id uint64) string {
	p := mustGetProposal(id)
	v := mustGetVault(p.VaultID)
	return p.ToJSON(v, time.Now().Unix())
}

// GetStatsJSON returns protocol-wide TVL, vault count, execution volume, and solvency proof.
func GetStatsJSON() string {
	realmBal := banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(realmPath), Denom)
	solvent := realmBal >= totalVaultFunds
	now := time.Now().Unix()

	var sb strings.Builder
	sb.WriteString(`{"totalVaults":`)
	sb.WriteString(strconv.FormatUint(totalVaults, 10))
	sb.WriteString(`,"pausedVaults":`)
	sb.WriteString(strconv.FormatUint(pausedVaults, 10))
	sb.WriteString(`,"totalProposals":`)
	sb.WriteString(strconv.FormatUint(totalProposals, 10))
	sb.WriteString(`,"totalExecutedProposals":`)
	sb.WriteString(strconv.FormatUint(totalExecutedProposals, 10))
	sb.WriteString(`,"totalVaultFundsUgnot":`)
	sb.WriteString(strconv.FormatInt(totalVaultFunds, 10))
	sb.WriteString(`,"totalDepositedUgnot":`)
	sb.WriteString(strconv.FormatInt(totalDepositedUgnot, 10))
	sb.WriteString(`,"totalExecutedUgnot":`)
	sb.WriteString(strconv.FormatInt(totalExecutedUgnot, 10))
	sb.WriteString(`,"realmBalanceUgnot":`)
	sb.WriteString(strconv.FormatInt(realmBal, 10))
	sb.WriteString(`,"solvent":`)
	sb.WriteString(strconv.FormatBool(solvent))
	sb.WriteString(`,"nowUnix":`)
	sb.WriteString(strconv.FormatInt(now, 10))
	sb.WriteByte('}')
	return sb.String()
}

// ListVaultsJSON returns paginated vaults (newest first) as a JSON array.
func ListVaultsJSON(offset int, limit int) string {
	offset, limit = normalizePage(offset, limit)
	now := time.Now().Unix()

	var sb strings.Builder
	sb.WriteByte('[')
	first := true
	vaultsByID.ReverseIterateByOffset(offset, limit, func(_ string, raw any) bool {
		v := raw.(*Vault)
		if !first {
			sb.WriteByte(',')
		}
		first = false
		sb.WriteString(v.ToJSON(now))
		return false
	})
	sb.WriteByte(']')
	return sb.String()
}

// ListProposalsJSON returns paginated proposals (newest first) as a JSON array.
// Pass vaultID == 0 to list across all vaults, or a specific vaultID for O(log n) lookup.
func ListProposalsJSON(vaultID uint64, offset int, limit int) string {
	offset, limit = normalizePage(offset, limit)
	now := time.Now().Unix()

	var sb strings.Builder
	sb.WriteByte('[')

	if vaultID == 0 {
		first := true
		proposalsByID.ReverseIterateByOffset(offset, limit, func(_ string, raw any) bool {
			p := raw.(*Proposal)
			v := mustGetVault(p.VaultID)
			if !first {
				sb.WriteByte(',')
			}
			first = false
			sb.WriteString(p.ToJSON(v, now))
			return false
		})
		sb.WriteByte(']')
		return sb.String()
	}

	v := mustGetVault(vaultID)
	vKey := seqid.ID(vaultID).String()
	startKey := vKey + "/"
	endKey := vKey + "0" // ASCII '0' (0x30) immediately follows '/' (0x2F)

	skipped := 0
	emitted := 0
	vaultProposalIndex.ReverseIterate(startKey, endKey, func(_ string, val any) bool {
		if skipped < offset {
			skipped++
			return false
		}
		if emitted >= limit {
			return true
		}
		propID := val.(uint64)
		raw := proposalsByID.Get(seqid.ID(propID).String())
		if raw == nil {
			return false
		}
		if emitted > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(raw.(*Proposal).ToJSON(v, now))
		emitted++
		return false
	})

	sb.WriteByte(']')
	return sb.String()
}

// --- Internal Helpers ---

func readOptionalUgnotDeposit(cur realm) int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	if !cur.Previous().IsUserCall() {
		panic("QuorumVault: only direct user call (maketx call) accepted for deposits")
	}
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("QuorumVault: must send strictly positive ugnot (single denom)")
	}
	return sent[0].Amount
}

func mustReadPositiveUgnotDeposit() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("QuorumVault: must send strictly positive ugnot (single denom)")
	}
	return sent[0].Amount
}

func mustGetVault(id uint64) *Vault {
	if id == 0 {
		panic("QuorumVault: vault not found")
	}
	raw := vaultsByID.Get(seqid.ID(id).String())
	if raw == nil {
		panic("QuorumVault: vault not found")
	}
	return raw.(*Vault)
}

func mustGetProposal(id uint64) *Proposal {
	if id == 0 {
		panic("QuorumVault: proposal not found")
	}
	raw := proposalsByID.Get(seqid.ID(id).String())
	if raw == nil {
		panic("QuorumVault: proposal not found")
	}
	return raw.(*Proposal)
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

func addTimeSafe(base, delta int64) int64 {
	if delta <= 0 {
		return base
	}
	if base > math.MaxInt64-delta {
		return math.MaxInt64
	}
	return base + delta
}
