package sentinelrail_v2

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/seqid/v0"
	sr "gno.land/p/g18j8jdtxchxy6jzxpar9me0gepz5fv7mzj8j0h0/sentinelrail_v2"
)

const (
	realmBasePath = "/r/g18j8jdtxchxy6jzxpar9me0gepz5fv7mzj8j0h0/sentinelrail_v2"
	realmFullPath = "gno.land/r/g18j8jdtxchxy6jzxpar9me0gepz5fv7mzj8j0h0/sentinelrail_v2"
)

// escapeMD neutralizes Markdown links/txlinks, pipes, HTML tags, backticks,
// and control/newline characters before interpolating untrusted input into gnoweb Markdown.
func escapeMD(s string) string {
	return sr.EscapeMarkdown(s)
}

// Render serves a hardened multi-route gnoweb interface plus machine-readable JSON routes:
//   - ""              -> Protocol Telemetry Dashboard & Active Vaults
//   - "vault/<id>"    -> Vault Policy Cockpit, Dual-Key Badge, Pending Approvals & Audit Trail
//   - "agent/<g1..>"  -> AI Agent Compliance & Trust Scorecard
//   - "api/state"     -> Live protocol JSON state for web companions, Adena UI & MCP servers
//   - "api/vault/<id>"-> Live single-vault JSON telemetry including allowlist & proposals
func Render(path string) string {
	path = strings.Trim(strings.TrimSpace(path), "/")
	if path == "" {
		return renderHome()
	}
	if path == "api/state" {
		return renderAPIState()
	}
	if strings.HasPrefix(path, "api/vault/") {
		idStr := strings.TrimPrefix(path, "api/vault/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return `{"error":"invalid_vault_id"}`
		}
		return renderAPIVault(id)
	}
	if strings.HasPrefix(path, "vault/") {
		idStr := strings.TrimPrefix(path, "vault/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# SentinelRail v2 — Invalid Vault ID\n\n[Back to Dashboard](" + realmBasePath + ")"
		}
		return renderVault(id)
	}
	if strings.HasPrefix(path, "agent/") {
		addr := address(strings.TrimSpace(strings.TrimPrefix(path, "agent/")))
		return renderAgent(addr)
	}
	return "# SentinelRail v2 — Route Not Found\n\nRequested route: `" + escapeMD(path) + "`\n\nAvailable routes: `/`, `vault/<id>`, `agent/<g1address>`, `api/state`, `api/vault/<id>`.\n\n[Back to Dashboard](" + realmBasePath + ")"
}

func renderHome() string {
	var b strings.Builder
	height := runtime.ChainHeight()

	b.WriteString("# SentinelRail v2 — Hardened On-Chain AI Agent Spending Guardrails\n\n")
	b.WriteString("> **Policy-Enforced `ugnot` Treasury Vaults on Gno.land (v2 Security-Hardened).** Zero pointer escapes (immutable value views), epoch-indexed `VetoSpend` accounting, injection-proof `gnoweb` rendering, true dual-key (`Owner != Agent`) isolation, zero-dust multi-recipient splits, and a 1-click kill switch.\n\n")

	b.WriteString("## Protocol Telemetry (Block #" + strconv.FormatInt(height, 10) + ")\n\n")
	b.WriteString("| Active Vaults | Total Escrowed | Total Policy-Cleared Volume | Pending Co-Sign | Executed Spends |\n")
	b.WriteString("| :---: | :---: | :---: | :---: | :---: |\n")
	b.WriteString("| **" + strconv.Itoa(vaults.Size()) + "** | **" + sr.FormatGNOT(totalEscrowed) + "** | **" + sr.FormatGNOT(totalClearedVolume) + "** | **" + strconv.Itoa(totalPendingCount) + "** | **" + strconv.Itoa(totalExecutedCount) + "** |\n\n")

	b.WriteString("**Quick Actions:** [Create New Agent Vault](" + txlink.Call("CreateVault") + ") | [Machine JSON API](" + realmBasePath + ":api/state)\n\n")

	b.WriteString("## Active AI Agent Vaults\n\n")
	if vaults.Size() == 0 {
		b.WriteString("_No vaults created yet. Click **Create New Agent Vault** above to deploy the first policy-gated agent treasury._\n\n")
	} else {
		b.WriteString("| ID | Vault Name | Key Model | Status | Available / Reserved | Rolling Epoch Usage | Instant / Per-Tx Cap | Inspect |\n")
		b.WriteString("| :---: | :--- | :---: | :---: | :--- | :--- | :--- | :---: |\n")
		vaults.Iterate("", "", func(_ string, val any) bool {
			v := val.(*vault)
			status := "ACTIVE"
			if v.paused {
				status = "FROZEN"
			}
			keyModel := "SINGLE-KEY"
			if v.owner != v.agent {
				keyModel = "DUAL-KEY"
			}
			epochSpent := liveEpochSpent(v, height)
			b.WriteString("| #" + strconv.FormatUint(v.id, 10) +
				" | **" + escapeMD(v.name) + "**" +
				" | `" + keyModel + "`" +
				" | `" + status + "`" +
				" | " + sr.FormatGNOT(v.available()) + " / " + sr.FormatGNOT(v.reserved) +
				" | `" + sr.RenderBar(epochSpent, v.policy.EpochLimit, 8) + "`" +
				" | " + sr.FormatGNOT(v.policy.ApprovalThreshold) + " / " + sr.FormatGNOT(v.policy.MaxPerTx) +
				" | [Open](" + realmBasePath + ":vault/" + strconv.FormatUint(v.id, 10) + ") |\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Recent Policy Decisions & Audit Trail\n\n")
	if proposals.Size() == 0 {
		b.WriteString("_No spend requests recorded yet._\n")
	} else {
		b.WriteString("| Proposal | Vault | Epoch | Status | Amount | Risk | Memo |\n")
		b.WriteString("| :---: | :---: | :---: | :---: | :---: | :---: | :--- |\n")
		shown := 0
		proposals.ReverseIterate("", "", func(_ string, val any) bool {
			if shown >= 12 {
				return true
			}
			p := val.(*proposal)
			b.WriteString("| #" + strconv.FormatUint(p.id, 10) +
				" | [Vault #" + strconv.FormatUint(p.vaultID, 10) + "](" + realmBasePath + ":vault/" + strconv.FormatUint(p.vaultID, 10) + ")" +
				" | E" + strconv.FormatUint(p.epochIndex, 10) +
				" | `" + string(p.status) + "`" +
				" | " + sr.FormatGNOT(p.totalAmount) +
				" | `" + sr.RiskBadge(p.riskScore) + "`" +
				" | " + escapeMD(p.memo) + " |\n")
			shown++
			return false
		})
	}

	return b.String()
}

func renderVault(vaultID uint64) string {
	val := vaults.Get(seqid.ID(vaultID).String())
	if val == nil {
		return "# SentinelRail v2 — Vault #" + strconv.FormatUint(vaultID, 10) + " Not Found\n\n[Back to Dashboard](" + realmBasePath + ")"
	}
	v := val.(*vault)
	height := runtime.ChainHeight()
	epochSpent := liveEpochSpent(v, height)
	idStr := strconv.FormatUint(v.id, 10)

	status := "ACTIVE"
	if v.paused {
		status = "FROZEN (" + escapeMD(v.freezeReason) + ")"
	}
	keyBadge := "SINGLE-KEY WARNING (Owner == Agent)"
	if v.owner != v.agent {
		keyBadge = "DUAL-KEY ISOLATED (Owner != Agent)"
	}

	var b strings.Builder
	b.WriteString("# SentinelRail v2 — Vault #" + idStr + ": " + escapeMD(v.name) + "\n\n")
	b.WriteString("[Back to Protocol Dashboard](" + realmBasePath + ") | [Agent Scorecard](" + realmBasePath + ":agent/" + escapeMD(string(v.agent)) + ") | [Vault JSON API](" + realmBasePath + ":api/vault/" + idStr + ")\n\n")

	b.WriteString("- **Security Posture:** `" + keyBadge + "`\n")
	b.WriteString("- **Status:** `" + status + "`\n")
	b.WriteString("- **Owner:** `" + escapeMD(string(v.owner)) + "`\n")
	b.WriteString("- **Delegated AI Agent:** `" + escapeMD(string(v.agent)) + "`\n")
	b.WriteString("- **Balance:** **" + sr.FormatGNOT(v.balance) + "** (Available: " + sr.FormatGNOT(v.available()) + " | Reserved in Queue: " + sr.FormatGNOT(v.reserved) + ")\n")
	b.WriteString("- **Rolling Epoch (E" + strconv.FormatUint(v.epochIndex, 10) + "):** `" + sr.RenderBar(epochSpent, v.policy.EpochLimit, 12) + "` (" + sr.FormatGNOT(epochSpent) + " / " + sr.FormatGNOT(v.policy.EpochLimit) + ")\n\n")

	b.WriteString("## Active Guardrail Policy\n\n")
	b.WriteString("| Max Per-Tx | Rolling Epoch Limit | Epoch Length | Instant Threshold | Cooldown | Strict Allowlist |\n")
	b.WriteString("| :---: | :---: | :---: | :---: | :---: | :---: |\n")
	b.WriteString("| " + sr.FormatGNOT(v.policy.MaxPerTx) +
		" | " + sr.FormatGNOT(v.policy.EpochLimit) +
		" | " + strconv.FormatInt(v.policy.EpochBlocks, 10) + " blocks" +
		" | " + sr.FormatGNOT(v.policy.ApprovalThreshold) +
		" | " + strconv.FormatInt(v.policy.CooldownBlocks, 10) + " blocks" +
		" | `" + strconv.FormatBool(v.policy.StrictAllowlist) + "` |\n\n")

	b.WriteString("## Interactive Controls (`txlink`)\n\n")
	b.WriteString("- [Fund Vault](" + txlink.Call("FundVault", "vaultID", idStr) + ")" +
		" | [Agent Request Spend](" + txlink.Call("RequestSpend", "vaultID", idStr) + ")" +
		" | [Set Allowlist](" + txlink.Call("SetAllowlist", "vaultID", idStr) + ")" +
		" | [Freeze Circuit Breaker](" + txlink.Call("FreezeVault", "vaultID", idStr, "reason", "emergency-stop") + ")" +
		" | [Unfreeze](" + txlink.Call("UnfreezeVault", "vaultID", idStr) + ")" +
		" | [Owner Withdraw](" + txlink.Call("OwnerWithdraw", "vaultID", idStr) + ")\n\n")

	b.WriteString("## Approved Recipients Allowlist (" + strconv.Itoa(v.allowlist.Size()) + ")\n\n")
	if v.allowlist.Size() == 0 {
		b.WriteString("_No allowlisted recipients yet._\n\n")
	} else {
		v.allowlist.Iterate("", "", func(key string, _ any) bool {
			b.WriteString("- `" + escapeMD(key) + "`\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Pending Co-Sign Escalations & History\n\n")
	b.WriteString("| Proposal | Epoch | Status | Amount | Risk | Recipients | Memo | Resolution / Owner Action |\n")
	b.WriteString("| :---: | :---: | :---: | :---: | :---: | :---: | :--- | :--- |\n")
	found := false
	proposals.ReverseIterate("", "", func(_ string, pval any) bool {
		p := pval.(*proposal)
		if p.vaultID != v.id {
			return false
		}
		found = true
		pidStr := strconv.FormatUint(p.id, 10)
		action := escapeMD(p.reason)
		if action == "" {
			action = "-"
		}
		if p.status == StatusPendingApproval {
			action = "[Approve](" + txlink.Call("ApproveSpend", "proposalID", pidStr) + ") / [Veto](" + txlink.Call("VetoSpend", "proposalID", pidStr, "reason", "owner-veto") + ")"
		}
		b.WriteString("| #" + pidStr +
			" | E" + strconv.FormatUint(p.epochIndex, 10) +
			" | `" + string(p.status) + "`" +
			" | " + sr.FormatGNOT(p.totalAmount) +
			" | `" + sr.RiskBadge(p.riskScore) + "`" +
			" | " + strconv.Itoa(len(p.recipients)) +
			" | " + escapeMD(p.memo) +
			" | " + action + " |\n")
		return false
	})
	if !found {
		b.WriteString("| - | - | - | - | - | - | No spend requests yet | - |\n")
	}
	return b.String()
}

func renderAgent(agentAddr address) string {
	var b strings.Builder
	b.WriteString("# SentinelRail v2 — AI Agent Compliance Scorecard\n\n")
	b.WriteString("[Back to Protocol Dashboard](" + realmBasePath + ")\n\n")
	b.WriteString("- **Agent Address:** `" + escapeMD(string(agentAddr)) + "`\n\n")

	vaultCount := 0
	dualKeyCount := 0
	var totalAllocated, totalSpent int64
	executed, escalated, vetoed := 0, 0, 0
	vaults.Iterate("", "", func(_ string, val any) bool {
		v := val.(*vault)
		if v.agent == agentAddr {
			vaultCount++
			if v.owner != v.agent {
				dualKeyCount++
			}
			totalAllocated += v.totalDeposited
			totalSpent += v.totalReleased
			executed += v.executedCount
			escalated += v.escalatedCount
			vetoed += v.vetoedCount
		}
		return false
	})

	b.WriteString("| Delegated Vaults | Dual-Key Isolated | Lifetime Budget | Cleared Volume | Executed | Escalated | Vetoed |\n")
	b.WriteString("| :---: | :---: | :---: | :---: | :---: | :---: | :---: |\n")
	b.WriteString("| " + strconv.Itoa(vaultCount) +
		" | " + strconv.Itoa(dualKeyCount) +
		" | " + sr.FormatGNOT(totalAllocated) +
		" | " + sr.FormatGNOT(totalSpent) +
		" | " + strconv.Itoa(executed) +
		" | " + strconv.Itoa(escalated) +
		" | " + strconv.Itoa(vetoed) + " |\n")
	return b.String()
}

func writeVaultJSON(b *strings.Builder, v *vault, height int64) {
	epochSpent := liveEpochSpent(v, height)
	b.WriteString(`{"id":` + strconv.FormatUint(v.id, 10) +
		`,"name":"` + sr.EscapeJSON(v.name) +
		`","owner":"` + sr.EscapeJSON(string(v.owner)) +
		`","agent":"` + sr.EscapeJSON(string(v.agent)) +
		`","dualKeyIsolated":` + strconv.FormatBool(v.owner != v.agent) +
		`,"paused":` + strconv.FormatBool(v.paused) +
		`,"freezeReason":"` + sr.EscapeJSON(v.freezeReason) +
		`","balanceUgnot":` + strconv.FormatInt(v.balance, 10) +
		`,"availableUgnot":` + strconv.FormatInt(v.available(), 10) +
		`,"reservedUgnot":` + strconv.FormatInt(v.reserved, 10) +
		`,"totalDepositedUgnot":` + strconv.FormatInt(v.totalDeposited, 10) +
		`,"totalReleasedUgnot":` + strconv.FormatInt(v.totalReleased, 10) +
		`,"epochIndex":` + strconv.FormatUint(v.epochIndex, 10) +
		`,"epochStartHeight":` + strconv.FormatInt(v.epochStart, 10) +
		`,"epochSpentUgnot":` + strconv.FormatInt(epochSpent, 10) +
		`,"lastSpendHeight":` + strconv.FormatInt(v.lastSpendHeight, 10) +
		`,"executedCount":` + strconv.Itoa(v.executedCount) +
		`,"escalatedCount":` + strconv.Itoa(v.escalatedCount) +
		`,"vetoedCount":` + strconv.Itoa(v.vetoedCount) +
		`,"allowlist":[`)
	firstA := true
	v.allowlist.Iterate("", "", func(key string, _ any) bool {
		if !firstA {
			b.WriteByte(',')
		}
		firstA = false
		b.WriteString(`"` + sr.EscapeJSON(key) + `"`)
		return false
	})
	b.WriteString(`],"policy":{"maxPerTx":` + strconv.FormatInt(v.policy.MaxPerTx, 10) +
		`,"epochLimit":` + strconv.FormatInt(v.policy.EpochLimit, 10) +
		`,"epochBlocks":` + strconv.FormatInt(v.policy.EpochBlocks, 10) +
		`,"approvalThreshold":` + strconv.FormatInt(v.policy.ApprovalThreshold, 10) +
		`,"cooldownBlocks":` + strconv.FormatInt(v.policy.CooldownBlocks, 10) +
		`,"strictAllowlist":` + strconv.FormatBool(v.policy.StrictAllowlist) + `}}`)
}

func writeProposalJSON(b *strings.Builder, p *proposal) {
	b.WriteString(`{"id":` + strconv.FormatUint(p.id, 10) +
		`,"vaultId":` + strconv.FormatUint(p.vaultID, 10) +
		`,"requester":"` + sr.EscapeJSON(string(p.requester)) +
		`","status":"` + string(p.status) +
		`","amountUgnot":` + strconv.FormatInt(p.totalAmount, 10) +
		`,"riskScore":` + strconv.Itoa(p.riskScore) +
		`,"epochIndex":` + strconv.FormatUint(p.epochIndex, 10) +
		`,"createdEpoch":` + strconv.FormatInt(p.createdEpoch, 10) +
		`,"recipientCount":` + strconv.Itoa(len(p.recipients)) +
		`,"recipients":[`)
	for i, r := range p.recipients {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`"` + sr.EscapeJSON(string(r)) + `"`)
	}
	b.WriteString(`],"shares":[`)
	for i, s := range p.shares {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(strconv.FormatInt(s, 10))
	}
	b.WriteString(`],"memo":"` + sr.EscapeJSON(p.memo) +
		`","reason":"` + sr.EscapeJSON(p.reason) +
		`","createdHeight":` + strconv.FormatInt(p.createdHeight, 10) +
		`,"resolvedAt":` + strconv.FormatInt(p.resolvedAt, 10) + `}`)
}

func renderAPIState() string {
	height := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString(`{"protocol":"SentinelRail","version":"2.0.0","realmPath":"` + realmFullPath +
		`","blockHeight":` + strconv.FormatInt(height, 10) +
		`,"vaultCount":` + strconv.Itoa(vaults.Size()) +
		`,"proposalCount":` + strconv.Itoa(proposals.Size()) +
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
		writeVaultJSON(&b, val.(*vault), height)
		return false
	})

	b.WriteString(`],"recentProposals":[`)
	firstP := true
	shown := 0
	proposals.ReverseIterate("", "", func(_ string, val any) bool {
		if shown >= 20 {
			return true
		}
		if !firstP {
			b.WriteByte(',')
		}
		firstP = false
		shown++
		writeProposalJSON(&b, val.(*proposal))
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

func renderAPIVault(vaultID uint64) string {
	val := vaults.Get(seqid.ID(vaultID).String())
	if val == nil {
		return `{"error":"vault_not_found"}`
	}
	height := runtime.ChainHeight()
	v := val.(*vault)
	var b strings.Builder
	b.WriteString(`{"protocol":"SentinelRail","version":"2.0.0","blockHeight":` + strconv.FormatInt(height, 10) + `,"vault":`)
	writeVaultJSON(&b, v, height)
	b.WriteString(`,"proposals":[`)
	firstP := true
	proposals.ReverseIterate("", "", func(_ string, pval any) bool {
		p := pval.(*proposal)
		if p.vaultID != v.id {
			return false
		}
		if !firstP {
			b.WriteByte(',')
		}
		firstP = false
		writeProposalJSON(&b, p)
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

func liveEpochSpent(v *vault, height int64) int64 {
	if v.policy.EpochBlocks > 0 && height >= v.epochStart+v.policy.EpochBlocks {
		return 0
	}
	return v.epochSpent
}
