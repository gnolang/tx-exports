package idox_v2

import (
	"chain"
	"strconv"
)

func snapshotCurrentPolicy() VaultPolicySnapshot {
	return VaultPolicySnapshot{
		MaxSinglePayout:   policy.MaxSinglePayout,
		CooldownBlocks:    policy.CooldownBlocks,
		RequireBadgeMatch: policy.RequireBadgeMatch,
		RetainageBps:      0,
		ContingencyBps:    0,
	}
}

func hasValidCredential(builder address, badgeID string) bool {
	if badgeID == "" {
		return true
	}
	raw := profiles.Get(builder.String())
	if raw == nil {
		return false
	}
	profile := raw.(*BuilderProfile)
	return profile.Badges.Has(badgeID)
}

func emitVaultCreated(vaultID uint64, loanKind LoanKind, locationID string, totalUgnot int64) {
	chain.Emit(
		"vault_created",
		"vault_id", strconv.FormatUint(vaultID, 10),
		"loan_kind", strconv.Itoa(int(loanKind)),
		"location_id", locationID,
		"total_ugnot", strconv.FormatInt(totalUgnot, 10),
	)
}

func emitMilestoneReleased(vaultID uint64, milestoneID int, contractor address, amountUgnot int64) {
	chain.Emit(
		"milestone_released",
		"vault_id", strconv.FormatUint(vaultID, 10),
		"milestone_id", strconv.Itoa(milestoneID),
		"contractor", contractor.String(),
		"amount_ugnot", strconv.FormatInt(amountUgnot, 10),
	)
}

func emitGuardrailBlocked(vaultID uint64, milestoneID int, reason string) {
	chain.Emit(
		"guardrail_blocked",
		"vault_id", strconv.FormatUint(vaultID, 10),
		"milestone_id", strconv.Itoa(milestoneID),
		"reason", reason,
	)
}
