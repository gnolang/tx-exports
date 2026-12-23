package idox_v2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
)

// SetVaultPause lets a vault sponsor pause automated AI payouts on their own vault
// for up to MaxPauseBlocks, or pass 0 to clear an active per-vault pause early.
func SetVaultPause(cur realm, projectID uint64, durationBlocks int64) int64 {
	v := getVault(projectID)
	if v.Cancelled {
		panic("vault is cancelled")
	}
	if cur.Previous().Address() != v.Sponsor {
		panic("unauthorized: only vault sponsor can pause vault")
	}

	now := runtime.ChainHeight()
	if durationBlocks == 0 {
		v.PausedUntilBlock = 0
		auditLogs = append(auditLogs, &AuditLog{
			BlockHeight: now,
			ProjectID:   projectID,
			MilestoneID: -1,
			Action:      "VAULT_RESUMED",
			Reason:      "Sponsor cleared per-vault AI pause",
		})
		chain.Emit("vault_resumed", "vault_id", strconv.FormatUint(projectID, 10))
		return 0
	}

	if durationBlocks < 0 || durationBlocks > MaxPauseBlocks {
		panic("pause duration must be between 0 and MaxPauseBlocks")
	}

	v.PausedUntilBlock = now + durationBlocks
	auditLogs = append(auditLogs, &AuditLog{
		BlockHeight: now,
		ProjectID:   projectID,
		MilestoneID: -1,
		Action:      "VAULT_PAUSED",
		Reason:      "Sponsor engaged bounded per-vault AI pause",
	})
	chain.Emit(
		"vault_paused",
		"vault_id", strconv.FormatUint(projectID, 10),
		"paused_until_block", strconv.FormatInt(v.PausedUntilBlock, 10),
	)
	return v.PausedUntilBlock
}

// LockSelfManaged permanently opts a vault out of global admin/guardian pauses
// and freezes AI guardrails to the vault's creation-time PolicySnap.
func LockSelfManaged(cur realm, projectID uint64) {
	v := getVault(projectID)
	if v.Cancelled {
		panic("vault is cancelled")
	}
	if cur.Previous().Address() != v.Sponsor {
		panic("unauthorized: only vault sponsor can lock self-managed mode")
	}
	if v.SelfManaged {
		return
	}

	v.SelfManaged = true
	auditLogs = append(auditLogs, &AuditLog{
		BlockHeight: runtime.ChainHeight(),
		ProjectID:   projectID,
		MilestoneID: -1,
		Action:      "VAULT_SELF_MANAGED",
		Reason:      "Sponsor locked immutable PolicySnap and opted out of global pause",
	})
	chain.Emit("vault_self_managed", "vault_id", strconv.FormatUint(projectID, 10))
}

// SponsorApproveAndRelease lets the vault sponsor directly approve a submitted
// milestone and release funds to the contractor, bypassing the AI agent and any pause.
func SponsorApproveAndRelease(cur realm, projectID uint64, milestoneID int, note string) {
	v := getVault(projectID)
	if v.Cancelled {
		panic("vault is cancelled")
	}
	if cur.Previous().Address() != v.Sponsor {
		panic("unauthorized: only vault sponsor can approve directly")
	}
	if milestoneID < 0 || milestoneID >= len(v.Milestones) {
		panic("invalid milestone ID")
	}

	m := v.Milestones[milestoneID]
	if m.Status != StatusSubmitted {
		panic("milestone is not awaiting approval")
	}

	now := runtime.ChainHeight()

	// Effects before interaction (CEI)
	m.Status = StatusApproved
	m.AuditNote = note
	v.ReleasedAmount += m.Allocation

	if rawProf := profiles.Get(v.Contractor.String()); rawProf != nil {
		profile := rawProf.(*BuilderProfile)
		profile.CompletedTasks++
		profile.TotalEarned += m.Allocation
		profile.ReputationScore += 10
	}

	realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmBanker.SendCoins(cur.Address(), v.Contractor, chain.Coins{chain.NewCoin("ugnot", m.Allocation)})

	auditLogs = append(auditLogs, &AuditLog{
		BlockHeight: now,
		ProjectID:   projectID,
		MilestoneID: milestoneID,
		Action:      "SPONSOR_APPROVED",
		Reason:      note,
	})
	emitMilestoneReleased(projectID, milestoneID, v.Contractor, m.Allocation)
}
