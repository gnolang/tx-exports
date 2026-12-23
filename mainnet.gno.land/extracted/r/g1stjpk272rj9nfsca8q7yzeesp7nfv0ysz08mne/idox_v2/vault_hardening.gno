package idox_v2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
)

// RejectMilestone lets the AI auditor or vault sponsor reject a submitted proof
// so the contractor can fix issues and call SubmitProof again.
func RejectMilestone(cur realm, projectID uint64, milestoneID int, reason string) {
	v := getVault(projectID)
	if v.Cancelled {
		panic("vault is cancelled")
	}
	caller := cur.Previous().Address()
	if caller != policy.AgentAddr && caller != v.Sponsor {
		panic("unauthorized: only AI agent or vault sponsor can reject a milestone")
	}
	if milestoneID < 0 || milestoneID >= len(v.Milestones) {
		panic("invalid milestone ID")
	}
	if reason == "" {
		panic("rejection reason cannot be empty")
	}

	m := v.Milestones[milestoneID]
	if m.Status != StatusSubmitted {
		panic("milestone is not awaiting audit")
	}

	now := runtime.ChainHeight()
	m.Status = StatusRejected
	m.AuditNote = reason

	auditLogs = append(auditLogs, &AuditLog{
		BlockHeight: now,
		ProjectID:   projectID,
		MilestoneID: milestoneID,
		Action:      "REJECTED",
		Reason:      reason,
	})
	chain.Emit(
		"milestone_rejected",
		"vault_id", strconv.FormatUint(projectID, 10),
		"milestone_id", strconv.Itoa(milestoneID),
		"reason", reason,
	)
}

// SwapContractor lets the sponsor reassign remaining pending tranches to a new contractor.
func SwapContractor(cur realm, projectID uint64, newContractor address, reason string) {
	v := getVault(projectID)
	if v.Cancelled {
		panic("vault is cancelled")
	}
	if cur.Previous().Address() != v.Sponsor {
		panic("unauthorized: only vault sponsor can swap contractor")
	}
	if newContractor == "" || newContractor == v.Contractor {
		panic("invalid replacement contractor address")
	}
	if v.ReleasedAmount >= v.TotalEscrowed.Amount {
		panic("vault already fully disbursed")
	}

	oldContractor := v.Contractor
	v.Contractor = newContractor

	auditLogs = append(auditLogs, &AuditLog{
		BlockHeight: runtime.ChainHeight(),
		ProjectID:   projectID,
		MilestoneID: -1,
		Action:      "CONTRACTOR_SWAPPED",
		Reason:      reason,
	})
	chain.Emit(
		"contractor_swapped",
		"vault_id", strconv.FormatUint(projectID, 10),
		"old_contractor", oldContractor.String(),
		"new_contractor", newContractor.String(),
		"reason", reason,
	)
}

// CancelVault lets the sponsor cancel an active vault and reclaim all unreleased ugnot.
// Already-approved milestones are never clawed back. Uses Checks-Effects-Interactions.
func CancelVault(cur realm, projectID uint64, reason string) int64 {
	v := getVault(projectID)
	if cur.Previous().Address() != v.Sponsor {
		panic("unauthorized: only vault sponsor can cancel vault")
	}
	if v.Cancelled {
		panic("vault is already cancelled")
	}

	refundable := v.TotalEscrowed.Amount - v.ReleasedAmount
	if refundable <= 0 {
		panic("nothing to refund: vault already fully disbursed")
	}

	// Effects before interaction (CEI)
	v.Cancelled = true
	for _, m := range v.Milestones {
		if m.Status != StatusApproved {
			m.Status = StatusRejected
			m.AuditNote = "Vault cancelled: " + reason
		}
	}

	auditLogs = append(auditLogs, &AuditLog{
		BlockHeight: runtime.ChainHeight(),
		ProjectID:   projectID,
		MilestoneID: -1,
		Action:      "VAULT_CANCELLED",
		Reason:      reason,
	})

	// Refund unreleased balance to Sponsor
	realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmBanker.SendCoins(cur.Address(), v.Sponsor, chain.Coins{chain.NewCoin("ugnot", refundable)})

	chain.Emit(
		"vault_cancelled",
		"vault_id", strconv.FormatUint(projectID, 10),
		"sponsor", v.Sponsor.String(),
		"refunded_ugnot", strconv.FormatInt(refundable, 10),
		"reason", reason,
	)
	return refundable
}
