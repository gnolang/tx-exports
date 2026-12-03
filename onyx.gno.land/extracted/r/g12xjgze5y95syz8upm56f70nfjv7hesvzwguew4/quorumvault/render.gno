package quorumvault

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

func fmtGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := (ugnot % 1_000_000) / 10_000 // 2 decimal places
	if frac < 0 {
		frac = -frac
	}
	fracStr := strconv.FormatInt(frac, 10)
	if len(fracStr) == 1 {
		fracStr = "0" + fracStr
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

// Render provides native on-chain gnoweb dashboards at:
//   - ""              -> Protocol Overview, Vault Directory & Live Streams
//   - "vault/<id>"    -> Detailed Vault Ledger, Signers & Proposals
//   - "stream/<id>"   -> Live Vesting Schedule & Settlement Breakdown
func Render(path string) string {
	trimmed := strings.Trim(path, "/")
	if trimmed == "" {
		return renderHome()
	}

	parts := strings.Split(trimmed, "/")
	if len(parts) == 2 && parts[0] == "vault" {
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return "404: invalid vault id"
		}
		raw := vaults.Get(padID(id))
		if raw == nil {
			return "404: vault not found"
		}
		return renderVaultDetail(raw.(*Vault))
	}

	if len(parts) == 2 && parts[0] == "stream" {
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return "404: invalid stream id"
		}
		raw := streams.Get(padID(id))
		if raw == nil {
			return "404: stream not found"
		}
		return renderStreamDetail(raw.(*PaymentStream))
	}

	return "404: unknown route"
}

func renderHome() string {
	var sb strings.Builder
	var tvl int64
	vaults.Iterate("", "", func(_ string, val any) bool {
		v := val.(*Vault)
		tvl += v.BalanceUgnot + v.LockedStreamUgnot
		return false
	})

	sb.WriteString("# QuorumVault — Multisig Treasury & Streaming Payroll\n\n")
	sb.WriteString("> Trust-minimized `M-of-N` collective asset management and deterministic per-second payroll streaming natively on Gno.land.\n\n")

	sb.WriteString("| Metric | On-Chain Value |\n")
	sb.WriteString("| :--- | :--- |\n")
	sb.WriteString(ufmt.Sprintf("| Active Multisig Vaults | **%d** |\n", vaults.Size()))
	sb.WriteString(ufmt.Sprintf("| Total Value Locked (TVL) | **%s** |\n", fmtGnot(tvl)))
	sb.WriteString(ufmt.Sprintf("| Cumulative Payroll Committed | **%s** |\n", fmtGnot(totalStreamedUgnot)))
	sb.WriteString(ufmt.Sprintf("| Total Proposals Created | **%d** |\n\n", proposals.Size()))

	sb.WriteString("## Active Multisig Vaults\n\n")
	if vaults.Size() == 0 {
		sb.WriteString("_No vaults deployed yet. Call `CreateVault` to initialize the first treasury._\n\n")
	} else {
		sb.WriteString("| ID | Vault Name | Quorum | Liquid Balance | Stream Escrow | Daily Allowance |\n")
		sb.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")
		vaults.ReverseIterate("", "", func(_ string, val any) bool {
			v := val.(*Vault)
			sb.WriteString(ufmt.Sprintf(
				"| #%d | %s | `%d-of-%d` | %s | %s | %s |\n",
				v.ID,
				v.Name,
				v.Threshold,
				len(v.Members),
				fmtGnot(v.BalanceUgnot),
				fmtGnot(v.LockedStreamUgnot),
				fmtGnot(v.DailyLimitUgnot),
			))
			return false
		})
		sb.WriteString("\n")
	}

	sb.WriteString("## Payroll Vesting Streams\n\n")
	if streams.Size() == 0 {
		sb.WriteString("_No payroll streams active yet._\n")
	} else {
		nowUnix := time.Now().Unix()
		sb.WriteString("| ID | Stream Title | Recipient | Status | Vested / Total | Claimed |\n")
		sb.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")
		streams.ReverseIterate("", "", func(_ string, val any) bool {
			s := val.(*PaymentStream)
			vested := computeVestedUgnot(s, nowUnix)
			sb.WriteString(ufmt.Sprintf(
				"| #%d | %s | `%s` | **%s** | %s / %s | %s |\n",
				s.ID,
				s.Title,
				s.Recipient.String(),
				strings.ToUpper(streamStatusAt(s, nowUnix)),
				fmtGnot(vested),
				fmtGnot(s.TotalUgnot),
				fmtGnot(s.ClaimedUgnot),
			))
			return false
		})
	}

	return sb.String()
}

func renderVaultDetail(v *Vault) string {
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Vault #%d: %s\n\n", v.ID, v.Name))
	if v.Description != "" {
		sb.WriteString(v.Description + "\n\n")
	}
	sb.WriteString(ufmt.Sprintf("- **Quorum Policy**: `%d-of-%d` signatures required\n", v.Threshold, len(v.Members)))
	sb.WriteString(ufmt.Sprintf("- **Liquid Balance**: `%s`\n", fmtGnot(v.BalanceUgnot)))
	sb.WriteString(ufmt.Sprintf("- **Locked Stream Escrow**: `%s`\n", fmtGnot(v.LockedStreamUgnot)))
	sb.WriteString(ufmt.Sprintf("- **Daily Fast-Spend Allowance**: `%s`\n\n", fmtGnot(v.DailyLimitUgnot)))

	sb.WriteString("### Authorized Co-Signers\n")
	for _, m := range v.Members {
		sb.WriteString("- `" + m.String() + "`\n")
	}
	sb.WriteString("\n### Vault Proposals\n")
	count := 0
	proposals.ReverseIterate("", "", func(_ string, val any) bool {
		p := val.(*Proposal)
		if p.VaultID == v.ID {
			count++
			sb.WriteString(ufmt.Sprintf(
				"- **#%d [%s]** %s — Status: `%s` (%d/%d approvals)\n",
				p.ID,
				p.PropType,
				p.Title,
				p.Status,
				validActiveApprovalCount(v, p.Approvals),
				v.Threshold,
			))
		}
		return false
	})
	if count == 0 {
		sb.WriteString("_No proposals submitted for this vault._\n")
	}
	return sb.String()
}

func renderStreamDetail(s *PaymentStream) string {
	nowUnix := time.Now().Unix()
	vested := computeVestedUgnot(s, nowUnix)
	claimable := computeClaimableUgnot(s, nowUnix)

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Stream #%d: %s\n\n", s.ID, s.Title))
	sb.WriteString(ufmt.Sprintf("- **Status**: `%s`\n", strings.ToUpper(streamStatusAt(s, nowUnix))))
	sb.WriteString(ufmt.Sprintf("- **Source Vault**: #%d (%s)\n", s.VaultID, s.VaultName))
	sb.WriteString(ufmt.Sprintf("- **Recipient**: `%s`\n", s.Recipient.String()))
	sb.WriteString(ufmt.Sprintf("- **Total Allocation**: `%s`\n", fmtGnot(s.TotalUgnot)))
	sb.WriteString(ufmt.Sprintf("- **Vested So Far**: `%s`\n", fmtGnot(vested)))
	sb.WriteString(ufmt.Sprintf("- **Already Claimed**: `%s`\n", fmtGnot(s.ClaimedUgnot)))
	sb.WriteString(ufmt.Sprintf("- **Claimable Now**: `%s`\n", fmtGnot(claimable)))
	return sb.String()
}
