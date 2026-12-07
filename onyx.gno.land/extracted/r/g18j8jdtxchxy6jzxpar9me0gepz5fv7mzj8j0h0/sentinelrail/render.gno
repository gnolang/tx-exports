package sentinelrail

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/seqid/v0"
	sr "gno.land/p/g18j8jdtxchxy6jzxpar9me0gepz5fv7mzj8j0h0/sentinelrail"
)

const realmBasePath = "/r/g18j8jdtxchxy6jzxpar9me0gepz5fv7mzj8j0h0/sentinelrail"

// Render serves a multi-route gnoweb interface plus a machine-readable JSON route:
//   - ""            -> Protocol Telemetry Dashboard & Active Vaults
//   - "vault/<id>"  -> Vault Policy Cockpit, Pending Approvals & Audit Trail
//   - "agent/<g1..>"-> AI Agent Compliance & Trust Scorecard
//   - "api/state"   -> Live JSON state for web companions and agent SDKs via vm/qrender
func Render(path string) string {
	path = strings.Trim(strings.TrimSpace(path), "/")
	if path == "" {
		return renderHome()
	}
	if path == "api/state" {
		return renderAPIState()
	}
	if strings.HasPrefix(path, "vault/") {
		idStr := strings.TrimPrefix(path, "vault/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# SentinelRail — Invalid Vault ID\n\n[Back to Dashboard](" + realmBasePath + ")"
		}
		return renderVault(id)
	}
	if strings.HasPrefix(path, "agent/") {
		addr := address(strings.TrimPrefix(path, "agent/"))
		return renderAgent(addr)
	}
	return "# SentinelRail — Route Not Found\n\nAvailable routes: `/`, `vault/<id>`, `agent/<g1address>`, `api/state`.\n\n[Back to Dashboard](" + realmBasePath + ")"
}

func renderHome() string {
	var b strings.Builder
	height := runtime.ChainHeight()

	b.WriteString("# SentinelRail — On-Chain AI Agent Spending Guardrails\n\n")
	b.WriteString("> **Policy-Enforced `ugnot` Treasury Vaults on Gno.land.** Give autonomous AI agents real on-chain budgets without trusting them with your entire treasury: per-tx caps, rolling-epoch limits, cooldown windows, strict allowlists, two-tier owner co-sign escalation, zero-dust multi-recipient splits, and a 1-click kill switch.\n\n")

	b.WriteString("## Protocol Telemetry (Block #" + strconv.FormatInt(height, 10) + ")\n\n")
	b.WriteString("| Active Vaults | Total Escrowed | Total Policy-Cleared Volume | Pending Co-Sign | Executed Spends |\n")
	b.WriteString("| :---: | :---: | :---: | :---: | :---: |\n")
	b.WriteString("| **" + strconv.Itoa(vaults.Size()) + "** | **" + sr.FormatGNOT(totalEscrowed) + "** | **" + sr.FormatGNOT(totalClearedVolume) + "** | **" + strconv.Itoa(totalPendingCount) + "** | **" + strconv.Itoa(totalExecutedCount) + "** |\n\n")

	b.WriteString("**Quick Actions:** [Create New Agent Vault](" + txlink.Call("CreateVault") + ") | [Machine JSON API](" + realmBasePath + ":api/state)\n\n")

	b.WriteString("## Active AI Agent Vaults\n\n")
	if vaults.Size() == 0 {
		b.WriteString("_No vaults created yet. Click **Create New Agent Vault** above to deploy the first policy-gated agent treasury._\n\n")
	} else {
		b.WriteString("| ID | Vault Name | Status | Available / Reserved | Rolling Epoch Usage | Instant / Per-Tx Cap | Inspect |\n")
		b.WriteString("| :---: | :--- | :---: | :--- | :--- | :--- | :---: |\n")
		vaults.Iterate("", "", func(_ string, val any) bool {
			v := val.(*Vault)
			status := "ACTIVE"
			if v.Paused {
				status = "FROZEN"
			}
			epochSpent := liveEpochSpent(v, height)
			b.WriteString("| #" + strconv.FormatUint(v.ID, 10) +
				" | **" + v.Name + "**" +
				" | `" + status + "`" +
				" | " + sr.FormatGNOT(v.Available()) + " / " + sr.FormatGNOT(v.Reserved) +
				" | `" + sr.RenderBar(epochSpent, v.Policy.EpochLimit, 8) + "`" +
				" | " + sr.FormatGNOT(v.Policy.ApprovalThreshold) + " / " + sr.FormatGNOT(v.Policy.MaxPerTx) +
				" | [Open](" + realmBasePath + ":vault/" + strconv.FormatUint(v.ID, 10) + ") |\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Recent Policy Decisions & Audit Trail\n\n")
	if proposals.Size() == 0 {
		b.WriteString("_No spend requests recorded yet._\n")
	} else {
		b.WriteString("| Proposal | Vault | Status | Amount | Risk | Memo |\n")
		b.WriteString("| :---: | :---: | :---: | :---: | :---: | :--- |\n")
		shown := 0
		proposals.ReverseIterate("", "", func(_ string, val any) bool {
			if shown >= 10 {
				return true
			}
			p := val.(*Proposal)
			b.WriteString("| #" + strconv.FormatUint(p.ID, 10) +
				" | [Vault #" + strconv.FormatUint(p.VaultID, 10) + "](" + realmBasePath + ":vault/" + strconv.FormatUint(p.VaultID, 10) + ")" +
				" | `" + string(p.Status) + "`" +
				" | " + sr.FormatGNOT(p.TotalAmount) +
				" | `" + sr.RiskBadge(p.RiskScore) + "`" +
				" | " + p.Memo + " |\n")
			shown++
			return false
		})
	}

	return b.String()
}

func renderVault(vaultID uint64) string {
	val := vaults.Get(seqid.ID(vaultID).String())
	if val == nil {
		return "# SentinelRail — Vault #" + strconv.FormatUint(vaultID, 10) + " Not Found\n\n[Back to Dashboard](" + realmBasePath + ")"
	}
	v := val.(*Vault)
	height := runtime.ChainHeight()
	epochSpent := liveEpochSpent(v, height)
	idStr := strconv.FormatUint(v.ID, 10)

	status := "ACTIVE"
	if v.Paused {
		status = "FROZEN (" + v.FreezeReason + ")"
	}

	var b strings.Builder
	b.WriteString("# SentinelRail — Vault #" + idStr + ": " + v.Name + "\n\n")
	b.WriteString("[Back to Protocol Dashboard](" + realmBasePath + ") | [Agent Scorecard](" + realmBasePath + ":agent/" + string(v.Agent) + ")\n\n")

	b.WriteString("- **Status:** `" + status + "`\n")
	b.WriteString("- **Owner:** `" + string(v.Owner) + "`\n")
	b.WriteString("- **Delegated AI Agent:** `" + string(v.Agent) + "`\n")
	b.WriteString("- **Balance:** **" + sr.FormatGNOT(v.Balance) + "** (Available: " + sr.FormatGNOT(v.Available()) + " | Reserved in Queue: " + sr.FormatGNOT(v.Reserved) + ")\n")
	b.WriteString("- **Rolling Epoch Burn:** `" + sr.RenderBar(epochSpent, v.Policy.EpochLimit, 12) + "` (" + sr.FormatGNOT(epochSpent) + " / " + sr.FormatGNOT(v.Policy.EpochLimit) + ")\n\n")

	b.WriteString("## Active Guardrail Policy\n\n")
	b.WriteString("| Max Per-Tx | Rolling Epoch Limit | Epoch Length | Instant Threshold | Cooldown | Strict Allowlist |\n")
	b.WriteString("| :---: | :---: | :---: | :---: | :---: | :---: |\n")
	b.WriteString("| " + sr.FormatGNOT(v.Policy.MaxPerTx) +
		" | " + sr.FormatGNOT(v.Policy.EpochLimit) +
		" | " + strconv.FormatInt(v.Policy.EpochBlocks, 10) + " blocks" +
		" | " + sr.FormatGNOT(v.Policy.ApprovalThreshold) +
		" | " + strconv.FormatInt(v.Policy.CooldownBlocks, 10) + " blocks" +
		" | `" + strconv.FormatBool(v.Policy.StrictAllowlist) + "` |\n\n")

	b.WriteString("## Interactive Controls (`txlink`)\n\n")
	b.WriteString("- [Fund Vault](" + txlink.Call("FundVault", "vaultID", idStr) + ")" +
		" | [Agent Request Spend](" + txlink.Call("RequestSpend", "vaultID", idStr) + ")" +
		" | [Set Allowlist](" + txlink.Call("SetAllowlist", "vaultID", idStr) + ")" +
		" | [Freeze Circuit Breaker](" + txlink.Call("FreezeVault", "vaultID", idStr, "reason", "emergency-stop") + ")" +
		" | [Unfreeze](" + txlink.Call("UnfreezeVault", "vaultID", idStr) + ")" +
		" | [Owner Withdraw](" + txlink.Call("OwnerWithdraw", "vaultID", idStr) + ")\n\n")

	b.WriteString("## Approved Recipients Allowlist (" + strconv.Itoa(v.Allowlist.Size()) + ")\n\n")
	if v.Allowlist.Size() == 0 {
		b.WriteString("_No allowlisted recipients yet._\n\n")
	} else {
		v.Allowlist.Iterate("", "", func(key string, _ any) bool {
			b.WriteString("- `" + key + "`\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Pending Co-Sign Escalations & History\n\n")
	b.WriteString("| Proposal | Status | Amount | Risk | Recipients | Memo | Owner Action |\n")
	b.WriteString("| :---: | :---: | :---: | :---: | :---: | :--- | :---: |\n")
	found := false
	proposals.ReverseIterate("", "", func(_ string, pval any) bool {
		p := pval.(*Proposal)
		if p.VaultID != v.ID {
			return false
		}
		found = true
		pidStr := strconv.FormatUint(p.ID, 10)
		action := "-"
		if p.Status == StatusPendingApproval {
			action = "[Approve](" + txlink.Call("ApproveSpend", "proposalID", pidStr) + ") / [Veto](" + txlink.Call("VetoSpend", "proposalID", pidStr, "reason", "owner-veto") + ")"
		}
		b.WriteString("| #" + pidStr +
			" | `" + string(p.Status) + "`" +
			" | " + sr.FormatGNOT(p.TotalAmount) +
			" | `" + sr.RiskBadge(p.RiskScore) + "`" +
			" | " + strconv.Itoa(len(p.Recipients)) +
			" | " + p.Memo +
			" | " + action + " |\n")
		return false
	})
	if !found {
		b.WriteString("| - | - | - | - | - | No spend requests yet | - |\n")
	}
	return b.String()
}

func renderAgent(agentAddr address) string {
	var b strings.Builder
	b.WriteString("# SentinelRail — AI Agent Compliance Scorecard\n\n")
	b.WriteString("[Back to Protocol Dashboard](" + realmBasePath + ")\n\n")
	b.WriteString("- **Agent Address:** `" + string(agentAddr) + "`\n\n")

	vaultCount := 0
	var totalAllocated, totalSpent int64
	executed, escalated, vetoed := 0, 0, 0
	vaults.Iterate("", "", func(_ string, val any) bool {
		v := val.(*Vault)
		if v.Agent == agentAddr {
			vaultCount++
			totalAllocated += v.TotalDeposited
			totalSpent += v.TotalReleased
			executed += v.ExecutedCount
			escalated += v.EscalatedCount
			vetoed += v.VetoedCount
		}
		return false
	})

	b.WriteString("| Delegated Vaults | Lifetime Budget | Cleared Volume | Executed | Escalated | Vetoed |\n")
	b.WriteString("| :---: | :---: | :---: | :---: | :---: | :---: |\n")
	b.WriteString("| " + strconv.Itoa(vaultCount) +
		" | " + sr.FormatGNOT(totalAllocated) +
		" | " + sr.FormatGNOT(totalSpent) +
		" | " + strconv.Itoa(executed) +
		" | " + strconv.Itoa(escalated) +
		" | " + strconv.Itoa(vetoed) + " |\n")
	return b.String()
}

func renderAPIState() string {
	height := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString(`{"protocol":"SentinelRail","network":"onyx-1","blockHeight":` + strconv.FormatInt(height, 10) +
		`,"vaultCount":` + strconv.Itoa(vaults.Size()) +
		`,"totalEscrowedUgnot":` + strconv.FormatInt(totalEscrowed, 10) +
		`,"totalClearedUgnot":` + strconv.FormatInt(totalClearedVolume, 10) +
		`,"pendingCount":` + strconv.Itoa(totalPendingCount) +
		`,"executedCount":` + strconv.Itoa(totalExecutedCount) + `,"vaults":[`)

	first := true
	vaults.Iterate("", "", func(_ string, val any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		v := val.(*Vault)
		epochSpent := liveEpochSpent(v, height)
		b.WriteString(`{"id":` + strconv.FormatUint(v.ID, 10) +
			`,"name":"` + sr.EscapeJSON(v.Name) +
			`","owner":"` + string(v.Owner) +
			`","agent":"` + string(v.Agent) +
			`","paused":` + strconv.FormatBool(v.Paused) +
			`,"balanceUgnot":` + strconv.FormatInt(v.Balance, 10) +
			`,"availableUgnot":` + strconv.FormatInt(v.Available(), 10) +
			`,"reservedUgnot":` + strconv.FormatInt(v.Reserved, 10) +
			`,"totalReleasedUgnot":` + strconv.FormatInt(v.TotalReleased, 10) +
			`,"epochSpentUgnot":` + strconv.FormatInt(epochSpent, 10) +
			`,"policy":{"maxPerTx":` + strconv.FormatInt(v.Policy.MaxPerTx, 10) +
			`,"epochLimit":` + strconv.FormatInt(v.Policy.EpochLimit, 10) +
			`,"epochBlocks":` + strconv.FormatInt(v.Policy.EpochBlocks, 10) +
			`,"approvalThreshold":` + strconv.FormatInt(v.Policy.ApprovalThreshold, 10) +
			`,"cooldownBlocks":` + strconv.FormatInt(v.Policy.CooldownBlocks, 10) +
			`,"strictAllowlist":` + strconv.FormatBool(v.Policy.StrictAllowlist) + `}}`)
		return false
	})

	b.WriteString(`],"recentProposals":[`)
	firstP := true
	shown := 0
	proposals.ReverseIterate("", "", func(_ string, val any) bool {
		if shown >= 12 {
			return true
		}
		if !firstP {
			b.WriteByte(',')
		}
		firstP = false
		shown++
		p := val.(*Proposal)
		b.WriteString(`{"id":` + strconv.FormatUint(p.ID, 10) +
			`,"vaultId":` + strconv.FormatUint(p.VaultID, 10) +
			`,"status":"` + string(p.Status) +
			`","amountUgnot":` + strconv.FormatInt(p.TotalAmount, 10) +
			`,"riskScore":` + strconv.Itoa(p.RiskScore) +
			`,"recipientCount":` + strconv.Itoa(len(p.Recipients)) +
			`,"memo":"` + sr.EscapeJSON(p.Memo) +
			`","createdHeight":` + strconv.FormatInt(p.CreatedHeight, 10) + `}`)
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

func liveEpochSpent(v *Vault, height int64) int64 {
	if v.Policy.EpochBlocks > 0 && height >= v.EpochStart+v.Policy.EpochBlocks {
		return 0
	}
	return v.EpochSpent
}
