package quorumvault

import (
	"strconv"
	"strings"
)

// GetStateJSON returns a complete JSON snapshot of vaults, proposals, streams, and recent events
// for zero-backend ABCI `vm/qeval` frontend clients.
func GetStateJSON() string {
	var sb strings.Builder
	var tvl int64

	vaults.Iterate("", "", func(_ string, val any) bool {
		v := val.(*Vault)
		tvl += v.BalanceUgnot + v.LockedStreamUgnot
		return false
	})

	sb.WriteString(`{"network":"onyx-1","realmPath":"quorumvault"`)
	sb.WriteString(`,"totalVaults":` + strconv.Itoa(vaults.Size()))
	sb.WriteString(`,"totalValueLockedUgnot":` + strconv.FormatInt(tvl, 10))
	sb.WriteString(`,"totalStreamedUgnot":` + strconv.FormatInt(totalStreamedUgnot, 10))

	// Vaults (newest first)
	sb.WriteString(`,"vaults":[`)
	first := true
	vaults.ReverseIterate("", "", func(_ string, val any) bool {
		if !first {
			sb.WriteByte(',')
		}
		first = false
		writeVaultJSON(&sb, val.(*Vault))
		return false
	})
	sb.WriteByte(']')

	// Proposals (newest first)
	sb.WriteString(`,"proposals":[`)
	first = true
	proposals.ReverseIterate("", "", func(_ string, val any) bool {
		if !first {
			sb.WriteByte(',')
		}
		first = false
		writeProposalJSON(&sb, val.(*Proposal))
		return false
	})
	sb.WriteByte(']')

	// Streams (newest first)
	sb.WriteString(`,"streams":[`)
	first = true
	streams.ReverseIterate("", "", func(_ string, val any) bool {
		if !first {
			sb.WriteByte(',')
		}
		first = false
		writeStreamJSON(&sb, val.(*PaymentStream))
		return false
	})
	sb.WriteByte(']')

	// Events (newest first)
	sb.WriteString(`,"events":[`)
	for i := len(events) - 1; i >= 0; i-- {
		if i < len(events)-1 {
			sb.WriteByte(',')
		}
		writeEventJSON(&sb, events[i])
	}
	sb.WriteString(`]}`)

	return sb.String()
}

// GetVaultJSON returns JSON for a single vault by ID.
func GetVaultJSON(vaultID uint64) string {
	v := mustGetVault(vaultID)
	var sb strings.Builder
	writeVaultJSON(&sb, v)
	return sb.String()
}

func writeAddrArray(sb *strings.Builder, list []address) {
	sb.WriteByte('[')
	for i, a := range list {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(strconv.Quote(a.String()))
	}
	sb.WriteByte(']')
}

func writeVaultJSON(sb *strings.Builder, v *Vault) {
	sb.WriteString(`{"id":` + strconv.FormatUint(v.ID, 10))
	sb.WriteString(`,"name":` + strconv.Quote(v.Name))
	sb.WriteString(`,"description":` + strconv.Quote(v.Description))
	sb.WriteString(`,"creator":` + strconv.Quote(v.Creator.String()))
	sb.WriteString(`,"members":`)
	writeAddrArray(sb, v.Members)
	sb.WriteString(`,"threshold":` + strconv.Itoa(v.Threshold))
	sb.WriteString(`,"balanceUgnot":` + strconv.FormatInt(v.BalanceUgnot, 10))
	sb.WriteString(`,"lockedStreamUgnot":` + strconv.FormatInt(v.LockedStreamUgnot, 10))
	sb.WriteString(`,"dailyLimitUgnot":` + strconv.FormatInt(v.DailyLimitUgnot, 10))
	sb.WriteString(`,"dailySpentUgnot":` + strconv.FormatInt(v.DailySpentUgnot, 10))
	sb.WriteString(`,"lastSpendDay":` + strconv.FormatInt(v.LastSpendDay, 10))
	sb.WriteString(`,"proposalCount":` + strconv.Itoa(v.ProposalCount))
	sb.WriteString(`,"streamCount":` + strconv.Itoa(v.StreamCount))
	sb.WriteString(`,"createdAt":` + strconv.FormatInt(v.CreatedAt, 10) + `}`)
}

func writeProposalJSON(sb *strings.Builder, p *Proposal) {
	sb.WriteString(`{"id":` + strconv.FormatUint(p.ID, 10))
	sb.WriteString(`,"vaultId":` + strconv.FormatUint(p.VaultID, 10))
	sb.WriteString(`,"vaultName":` + strconv.Quote(p.VaultName))
	sb.WriteString(`,"propType":` + strconv.Quote(p.PropType))
	sb.WriteString(`,"status":` + strconv.Quote(p.Status))
	sb.WriteString(`,"proposer":` + strconv.Quote(p.Proposer.String()))
	sb.WriteString(`,"title":` + strconv.Quote(p.Title))
	sb.WriteString(`,"description":` + strconv.Quote(p.Description))
	sb.WriteString(`,"recipient":` + strconv.Quote(p.Recipient.String()))
	sb.WriteString(`,"amountUgnot":` + strconv.FormatInt(p.AmountUgnot, 10))
	sb.WriteString(`,"startUnix":` + strconv.FormatInt(p.StartUnix, 10))
	sb.WriteString(`,"cliffSeconds":` + strconv.FormatInt(p.CliffSeconds, 10))
	sb.WriteString(`,"durationSeconds":` + strconv.FormatInt(p.DurationSeconds, 10))
	sb.WriteString(`,"cancelable":` + strconv.FormatBool(p.Cancelable))
	sb.WriteString(`,"targetStreamId":` + strconv.FormatUint(p.TargetStreamID, 10))
	sb.WriteString(`,"newMembers":`)
	writeAddrArray(sb, p.NewMembers)
	sb.WriteString(`,"newThreshold":` + strconv.Itoa(p.NewThreshold))
	sb.WriteString(`,"newDailyLimitUgnot":` + strconv.FormatInt(p.NewDailyLimitUgnot, 10))
	sb.WriteString(`,"approvals":`)
	writeAddrArray(sb, p.Approvals)
	sb.WriteString(`,"thresholdSnapshot":` + strconv.Itoa(p.ThresholdSnapshot))
	sb.WriteString(`,"createdAt":` + strconv.FormatInt(p.CreatedAt, 10))
	sb.WriteString(`,"executedAt":` + strconv.FormatInt(p.ExecutedAt, 10) + `}`)
}

func writeStreamJSON(sb *strings.Builder, s *PaymentStream) {
	sb.WriteString(`{"id":` + strconv.FormatUint(s.ID, 10))
	sb.WriteString(`,"vaultId":` + strconv.FormatUint(s.VaultID, 10))
	sb.WriteString(`,"vaultName":` + strconv.Quote(s.VaultName))
	sb.WriteString(`,"senderVaultId":` + strconv.FormatUint(s.VaultID, 10))
	sb.WriteString(`,"recipient":` + strconv.Quote(s.Recipient.String()))
	sb.WriteString(`,"title":` + strconv.Quote(s.Title))
	sb.WriteString(`,"totalUgnot":` + strconv.FormatInt(s.TotalUgnot, 10))
	sb.WriteString(`,"claimedUgnot":` + strconv.FormatInt(s.ClaimedUgnot, 10))
	sb.WriteString(`,"refundedUgnot":` + strconv.FormatInt(s.RefundedUgnot, 10))
	sb.WriteString(`,"startUnix":` + strconv.FormatInt(s.StartUnix, 10))
	sb.WriteString(`,"cliffUnix":` + strconv.FormatInt(s.CliffUnix, 10))
	sb.WriteString(`,"endUnix":` + strconv.FormatInt(s.EndUnix, 10))
	sb.WriteString(`,"cancelable":` + strconv.FormatBool(s.Cancelable))
	sb.WriteString(`,"cancelled":` + strconv.FormatBool(s.Cancelled))
	sb.WriteString(`,"cancelledAt":` + strconv.FormatInt(s.CancelledAt, 10))
	sb.WriteString(`,"createdAt":` + strconv.FormatInt(s.CreatedAt, 10) + `}`)
}

func writeEventJSON(sb *strings.Builder, e *AuditEvent) {
	sb.WriteString(`{"id":` + strconv.FormatUint(e.ID, 10))
	sb.WriteString(`,"vaultId":` + strconv.FormatUint(e.VaultID, 10))
	sb.WriteString(`,"action":` + strconv.Quote(e.Action))
	sb.WriteString(`,"actor":` + strconv.Quote(e.Actor.String()))
	sb.WriteString(`,"summary":` + strconv.Quote(e.Summary))
	sb.WriteString(`,"amountUgnot":` + strconv.FormatInt(e.AmountUgnot, 10))
	sb.WriteString(`,"timestamp":` + strconv.FormatInt(e.Timestamp, 10) + `}`)
}
