package quorumvault

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/policymath"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

const renderRealm = txlink.Realm(realmPath)

// Render serves native Gno.land gnoweb views:
//   - ""              : Treasury overview, solvency proof, active vaults & recent proposals
//   - "vault/<id>"    : Vault policy, signer matrix, rolling epoch bar, guardian breaker & queue
//   - "proposal/<id>" : Proposal approval matrix, value-scaled timelock countdown & txlink actions
//   - "json"          : Complete machine-readable JSON snapshot (stats + vaults + proposals)
func Render(path string) string {
	clean := strings.Trim(path, "/")
	if clean == "" {
		return renderHome()
	}
	if clean == "json" {
		return renderJSONSnapshot()
	}

	parts := strings.Split(clean, "/")
	if len(parts) == 2 {
		switch parts[0] {
		case "vault":
			id, err := strconv.ParseUint(parts[1], 10, 64)
			if err != nil {
				return renderNotFound("Invalid vault ID: " + parts[1])
			}
			return renderVaultDetail(id)
		case "proposal":
			id, err := strconv.ParseUint(parts[1], 10, 64)
			if err != nil {
				return renderNotFound("Invalid proposal ID: " + parts[1])
			}
			return renderProposalDetail(id)
		}
	}

	return renderNotFound("Unknown route: " + clean)
}

func renderHome() string {
	now := time.Now().Unix()
	realmBal := banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(realmPath), Denom)
	solvency := "SOLVENT"
	if realmBal < totalVaultFunds {
		solvency = "DEFICIT"
	}

	var sb strings.Builder
	sb.WriteString("# QuorumVault — Deterministic M-of-N Treasury & Value-Scaled Timelock\n\n")
	sb.WriteString("> Institutional multi-sig vaults with value-scaled timelock queues, weighted two-bucket rolling epoch caps, and guardian circuit breakers on **Gno.land**.\n")
	sb.WriteString("> Pure policy engine: `gno.land/p/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/policymath`\n\n")

	sb.WriteString("## Protocol Treasury Solvency\n\n")
	sb.WriteString("| Metric | Value |\n")
	sb.WriteString("|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| Vaults (Paused / Total) | **%d** paused / **%d** total |\n", pausedVaults, totalVaults))
	sb.WriteString(ufmt.Sprintf("| Total Vault Funds (TVL) | **%s** (`%d ugnot`) |\n", policymath.FormatUgnot(totalVaultFunds), totalVaultFunds))
	sb.WriteString(ufmt.Sprintf("| On-Chain Realm Balance | **%s** (`%d ugnot`) — **%s** |\n", policymath.FormatUgnot(realmBal), realmBal, solvency))
	sb.WriteString(ufmt.Sprintf("| Proposals Executed / Total | **%d** / %d |\n", totalExecutedProposals, totalProposals))
	sb.WriteString(ufmt.Sprintf("| Cumulative Volume Executed | %s |\n\n", policymath.FormatUgnot(totalExecutedUgnot)))

	createURL := renderRealm.NewLink("CreateVault").
		AddArgs(
			"name", "Core DAO Treasury",
			"signersCSV", "g1...,g1...",
			"threshold", "2",
			"epochCapUgnot", "5000000",
			"epochDurationSec", "86400",
			"minDelaySec", "60",
			"maxDelaySec", "3600",
			"guardian", "g1...",
		).
		SetSend("1000000ugnot").
		URL()
	sb.WriteString(ufmt.Sprintf("[+ Create Treasury Vault](%s) | [Raw JSON Snapshot](:json)\n\n", createURL))

	sb.WriteString("## Active Treasury Vaults\n\n")
	if vaultsByID.Size() == 0 {
		sb.WriteString("_No vaults deployed yet. Initialize a multi-sig vault using `CreateVault` above._\n")
		return sb.String()
	}

	sb.WriteString("| ID | Vault | Quorum | Balance | Rolling Epoch Cap | Delay Band | Status |\n")
	sb.WriteString("|---:|---|---|---:|---|---|---|\n")
	vaultsByID.ReverseIterateByOffset(0, 25, func(_ string, raw any) bool {
		v := raw.(*Vault)
		effSpent, _ := policymath.EffectiveEpochSpent(v.Epoch, v.EpochDurationSec, now)
		capLabel := "Uncapped"
		if v.EpochCapUgnot > 0 {
			capLabel = "`" + policymath.RenderBar(effSpent, v.EpochCapUgnot, 10) + "` / " + policymath.FormatUgnot(v.EpochCapUgnot)
		}
		status := "ACTIVE"
		if v.Paused {
			status = "PAUSED"
		}
		sb.WriteString(ufmt.Sprintf(
			"| [#%d](:vault/%d) | %s | %d-of-%d | %s | %s | %s–%s | **%s** |\n",
			v.ID, v.ID, v.Name, v.Threshold, len(v.Signers),
			policymath.FormatUgnot(v.BalanceUgnot), capLabel,
			policymath.FormatDuration(v.MinDelaySec), policymath.FormatDuration(v.MaxDelaySec), status,
		))
		return false
	})

	sb.WriteString("\n## Recent Proposals\n\n")
	if proposalsByID.Size() == 0 {
		sb.WriteString("_No transfer proposals queued yet._\n")
		return sb.String()
	}

	sb.WriteString("| Prop | Vault | Recipient | Amount | Approvals | Delay | Status |\n")
	sb.WriteString("|---:|---:|---|---:|---|---|---|\n")
	proposalsByID.ReverseIterateByOffset(0, 20, func(_ string, raw any) bool {
		p := raw.(*Proposal)
		v := mustGetVault(p.VaultID)
		sb.WriteString(ufmt.Sprintf(
			"| [#%d](:proposal/%d) | [#%d](:vault/%d) | `%s` | %s | %d/%d | %s | **%s** |\n",
			p.ID, p.ID, v.ID, v.ID, shortAddr(p.To),
			policymath.FormatUgnot(p.AmountUgnot),
			p.ApprovalCount, v.Threshold,
			policymath.FormatDuration(p.RequiredDelaySec),
			p.EffectiveStatus(v, now),
		))
		return false
	})

	return sb.String()
}

func renderVaultDetail(id uint64) string {
	raw := vaultsByID.Get(seqid.ID(id).String())
	if raw == nil {
		return renderNotFound(ufmt.Sprintf("Vault #%d not found.", id))
	}
	v := raw.(*Vault)
	now := time.Now().Unix()
	effSpent, _ := policymath.EffectiveEpochSpent(v.Epoch, v.EpochDurationSec, now)
	remCap := policymath.RemainingEpochCap(v.Epoch, v.EpochCapUgnot, v.EpochDurationSec, now)

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Vault #%d — %s\n\n", v.ID, v.Name))
	sb.WriteString("[<- Back to All Vaults](:) | [JSON Snapshot](:json)\n\n")

	if v.Paused {
		sb.WriteString(ufmt.Sprintf("> **CIRCUIT BREAKER ACTIVE (PAUSED)** — Reason: `%s` | Unpause votes: %d/%d\n\n", v.PauseReason, v.UnpauseApprovals.Size(), v.Threshold))
	}

	sb.WriteString("## Policy & Treasury Parameters\n\n")
	sb.WriteString("| Field | Value |\n")
	sb.WriteString("|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| Vault Balance | **%s** (`%d ugnot`) |\n", policymath.FormatUgnot(v.BalanceUgnot), v.BalanceUgnot))
	sb.WriteString(ufmt.Sprintf("| Quorum Rule | **%d-of-%d** canonical signers |\n", v.Threshold, len(v.Signers)))
	sb.WriteString(ufmt.Sprintf("| Value-Scaled Timelock | `%s` (small) -> `%s` (large) |\n", policymath.FormatDuration(v.MinDelaySec), policymath.FormatDuration(v.MaxDelaySec)))
	if v.EpochCapUgnot > 0 {
		sb.WriteString(ufmt.Sprintf("| Rolling Epoch Cap | **%s** per `%s` |\n", policymath.FormatUgnot(v.EpochCapUgnot), policymath.FormatDuration(v.EpochDurationSec)))
		sb.WriteString(ufmt.Sprintf("| Rolling Cap Usage | `%s` (remaining: **%s**) |\n", policymath.RenderBar(effSpent, v.EpochCapUgnot, 14), policymath.FormatUgnot(remCap)))
	} else {
		sb.WriteString(ufmt.Sprintf("| Rolling Epoch Cap | Uncapped (tracking window `%s`) |\n", policymath.FormatDuration(v.EpochDurationSec)))
	}
	guardStr := "_None_"
	if v.Guardian != "" {
		guardStr = "`" + string(v.Guardian) + "`"
	}
	sb.WriteString(ufmt.Sprintf("| Guardian Circuit Breaker | %s |\n\n", guardStr))

	depositURL := renderRealm.NewLink("Deposit").AddArgs("vaultID", strconv.FormatUint(v.ID, 10)).SetSend("1000000ugnot").URL()
	proposeURL := renderRealm.NewLink("ProposeTransfer").AddArgs("vaultID", strconv.FormatUint(v.ID, 10), "to", "g1...", "amountUgnot", "250000", "memo", "Operational payout").URL()
	pauseURL := renderRealm.NewLink("EmergencyPause").AddArgs("vaultID", strconv.FormatUint(v.ID, 10), "reason", "Security review").URL()
	unpauseURL := renderRealm.NewLink("UnpauseVault").AddArgs("vaultID", strconv.FormatUint(v.ID, 10)).URL()

	sb.WriteString(ufmt.Sprintf("[+ Deposit](%s) | [Propose Transfer](%s) | [Emergency Pause](%s) | [Unpause](%s)\n\n", depositURL, proposeURL, pauseURL, unpauseURL))

	sb.WriteString("## Canonical Signers\n\n")
	for i, s := range v.Signers {
		sb.WriteString(ufmt.Sprintf("%d. `%s`\n", i+1, string(s)))
	}

	sb.WriteString("\n## Vault Proposals\n\n")
	vKey := seqid.ID(v.ID).String()
	count := 0
	var rows strings.Builder
	vaultProposalIndex.ReverseIterate(vKey+"/", vKey+"0", func(_ string, val any) bool {
		propID := val.(uint64)
		p := mustGetProposal(propID)
		rows.WriteString(ufmt.Sprintf(
			"| [#%d](:proposal/%d) | `%s` | %s | %d/%d | %s | **%s** | %s |\n",
			p.ID, p.ID, shortAddr(p.To), policymath.FormatUgnot(p.AmountUgnot),
			p.ApprovalCount, v.Threshold, policymath.FormatDuration(p.RequiredDelaySec),
			p.EffectiveStatus(v, now), p.Memo,
		))
		count++
		return count >= 30
	})

	if count == 0 {
		sb.WriteString("_No proposals created for this vault yet._\n")
	} else {
		sb.WriteString("| ID | Recipient | Amount | Approvals | Delay | Status | Memo |\n")
		sb.WriteString("|---:|---|---:|---|---|---|---|\n")
		sb.WriteString(rows.String())
	}

	return sb.String()
}

func renderProposalDetail(id uint64) string {
	raw := proposalsByID.Get(seqid.ID(id).String())
	if raw == nil {
		return renderNotFound(ufmt.Sprintf("Proposal #%d not found.", id))
	}
	p := raw.(*Proposal)
	v := mustGetVault(p.VaultID)
	now := time.Now().Unix()

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Proposal #%d — Vault #%d (%s)\n\n", p.ID, v.ID, v.Name))
	sb.WriteString(ufmt.Sprintf("[<- Back to Vault #%d](:vault/%d) | [All Vaults](:)\n\n", v.ID, v.ID))

	sb.WriteString("| Field | Value |\n")
	sb.WriteString("|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| Status | **%s** |\n", p.EffectiveStatus(v, now)))
	sb.WriteString(ufmt.Sprintf("| Recipient | `%s` |\n", string(p.To)))
	sb.WriteString(ufmt.Sprintf("| Amount | **%s** (`%d ugnot`) |\n", policymath.FormatUgnot(p.AmountUgnot), p.AmountUgnot))
	sb.WriteString(ufmt.Sprintf("| Memo | %s |\n", p.Memo))
	sb.WriteString(ufmt.Sprintf("| Approvals | **%d / %d** |\n", p.ApprovalCount, v.Threshold))
	sb.WriteString(ufmt.Sprintf("| Value-Scaled Delay | `%s` |\n", policymath.FormatDuration(p.RequiredDelaySec)))
	sb.WriteString(ufmt.Sprintf("| Timelock Remaining | `%s` |\n\n", policymath.FormatDuration(p.SecondsUntilExec(now))))

	approveURL := renderRealm.NewLink("ApproveProposal").AddArgs("proposalID", strconv.FormatUint(p.ID, 10)).URL()
	revokeURL := renderRealm.NewLink("RevokeApproval").AddArgs("proposalID", strconv.FormatUint(p.ID, 10)).URL()
	execURL := renderRealm.NewLink("ExecuteProposal").AddArgs("proposalID", strconv.FormatUint(p.ID, 10)).URL()
	cancelURL := renderRealm.NewLink("CancelProposal").AddArgs("proposalID", strconv.FormatUint(p.ID, 10)).URL()
	sb.WriteString(ufmt.Sprintf("[Approve](%s) | [Revoke](%s) | [Execute](%s) | [Cancel](%s)\n\n", approveURL, revokeURL, execURL, cancelURL))

	sb.WriteString("## Signer Approval Matrix\n\n")
	for _, s := range v.Signers {
		mark := "[ ]"
		if p.Approvals.Has(string(s)) {
			mark = "[x]"
		}
		sb.WriteString(ufmt.Sprintf("- %s `%s`\n", mark, string(s)))
	}

	return sb.String()
}

func renderJSONSnapshot() string {
	var sb strings.Builder
	sb.WriteString(`{"stats":`)
	sb.WriteString(GetStatsJSON())
	sb.WriteString(`,"vaults":`)
	sb.WriteString(ListVaultsJSON(0, DefaultPageLimit))
	sb.WriteString(`,"proposals":`)
	sb.WriteString(ListProposalsJSON(0, 0, DefaultPageLimit))
	sb.WriteByte('}')
	return sb.String()
}

func renderNotFound(msg string) string {
	return "# 404 — QuorumVault\n\n" + msg + "\n\n[<- Back to QuorumVault Overview](:)\n"
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 16 {
		return s
	}
	return s[:10] + "..." + s[len(s)-4:]
}
