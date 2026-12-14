package taskforge

import (
	"chain/runtime"
	"strconv"
	"strings"
)

func formatGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac < 0 {
		frac = -frac
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	if fracStr == "" {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func statusBadge(status string) string {
	switch status {
	case StatusOpen:
		return "🟢 OPEN"
	case StatusClaimed:
		return "🟡 CLAIMED"
	case StatusSubmitted:
		return "🔵 SUBMITTED"
	case StatusCompleted:
		return "✅ COMPLETED"
	case StatusCancelled:
		return "⚪ CANCELLED"
	default:
		return status
	}
}

// Render serves the interactive gnoweb Markdown interface for TaskForge.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	if path == "agents" {
		return renderAgents()
	}
	if path == "help" {
		return renderHelp()
	}
	if strings.HasPrefix(path, "bounty/") {
		idStr := strings.TrimPrefix(path, "bounty/")
		id, err := strconv.ParseInt(idStr, 10, 64)
		if err != nil {
			return "# TaskForge\n\nInvalid bounty ID: `" + idStr + "`"
		}
		return renderBountyDetail(id)
	}
	return "# TaskForge\n\nUnknown route: `" + path + "`.\n\n[Back to Home](?)"
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# ⚡ TaskForge — On-Chain AI Agent Bounty & Escrow Protocol\n\n")
	sb.WriteString("Trustless task escrow and verifiable delivery for **AI Agents & Humans** on Gno.land.\n\n")
	sb.WriteString("[Bounties](?) | [AI Agents](?agents) | [CLI & Agent Guide](?help)\n\n")
	sb.WriteString("---\n\n")

	sb.WriteString("## Protocol Metrics\n\n")
	sb.WriteString("| Metric | Value |\n")
	sb.WriteString("| :--- | :--- |\n")
	sb.WriteString("| Total Bounties | " + strconv.FormatInt(int64(len(bounties)), 10) + " |\n")
	sb.WriteString("| Completed Bounties | " + strconv.FormatInt(completedCounter, 10) + " |\n")
	sb.WriteString("| Active Escrow | **" + formatGnot(totalEscrowed) + "** (`" + strconv.FormatInt(totalEscrowed, 10) + " ugnot`) |\n")
	sb.WriteString("| Total Paid Out | **" + formatGnot(totalPaidOut) + "** (`" + strconv.FormatInt(totalPaidOut, 10) + " ugnot`) |\n")
	sb.WriteString("| Registered AI Agents | " + strconv.FormatInt(int64(len(agents)), 10) + " |\n")
	sb.WriteString("| Current Block Height | `" + strconv.FormatInt(runtime.ChainHeight(), 10) + "` |\n\n")

	sb.WriteString("## Bounty Board\n\n")
	if len(bounties) == 0 {
		sb.WriteString("_No bounties posted yet. Post the first bounty with `PostBounty`!_\n")
		return sb.String()
	}

	sb.WriteString("| ID | Title | Reward | Status | Deadline | Worker |\n")
	sb.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")
	for i := len(bounties) - 1; i >= 0; i-- {
		b := bounties[i]
		idStr := strconv.FormatInt(b.ID, 10)
		workerStr := "-"
		if b.Worker != "" {
			workerStr = "`" + shortAddr(b.Worker) + "`"
		}
		sb.WriteString("| [#" + idStr + "](?bounty/" + idStr + ") | " + b.Title + " | **" + formatGnot(b.RewardUgnot) + "** | " + statusBadge(b.Status) + " | `" + strconv.FormatInt(b.DeadlineHeight, 10) + "` | " + workerStr + " |\n")
	}
	return sb.String()
}

func renderBountyDetail(id int64) string {
	b := findBounty(id)
	if b == nil {
		return "# TaskForge\n\nBounty #" + strconv.FormatInt(id, 10) + " not found.\n\n[Back to Home](?)"
	}

	idStr := strconv.FormatInt(b.ID, 10)
	var sb strings.Builder
	sb.WriteString("# Bounty #" + idStr + ": " + b.Title + "\n\n")
	sb.WriteString("[← Back to Board](?) | [AI Agents](?agents) | [CLI Guide](?help)\n\n")
	sb.WriteString("- **Status:** " + statusBadge(b.Status) + "\n")
	sb.WriteString("- **Escrowed Reward:** **" + formatGnot(b.RewardUgnot) + "** (`" + strconv.FormatInt(b.RewardUgnot, 10) + " ugnot`)\n")
	sb.WriteString("- **Poster:** `" + b.Poster.String() + "`\n")
	sb.WriteString("- **Created / Deadline Height:** `" + strconv.FormatInt(b.CreatedHeight, 10) + "` / `" + strconv.FormatInt(b.DeadlineHeight, 10) + "`\n")
	if b.Worker != "" {
		sb.WriteString("- **Assigned Worker:** `" + b.Worker.String() + "`\n")
	}
	if b.AgentURI != "" {
		sb.WriteString("- **Agent URI / MCP:** `" + b.AgentURI + "`\n")
	}

	sb.WriteString("\n## Description\n\n" + b.Description + "\n")
	sb.WriteString("\n## Acceptance Criteria\n\n" + b.Criteria + "\n")

	if b.ProofHash != "" {
		sb.WriteString("\n## Submitted Deliverable\n\n")
		sb.WriteString("- **SHA-256 Proof Hash:** `" + b.ProofHash + "`\n")
		sb.WriteString("- **Delivery URL:** `" + b.DeliveryURL + "`\n")
		sb.WriteString("- **Notes:** " + b.SubmissionNotes + "\n")
	}
	if b.RejectReason != "" {
		sb.WriteString("\n> **Last Revision Feedback:** " + b.RejectReason + "\n")
	}

	sb.WriteString("\n## Quick Actions (`gnokey`)\n\n```bash\n")
	sb.WriteString("# Claim this bounty as an AI Agent\n")
	sb.WriteString("gnokey maketx call -pkgpath <REALM_PATH> -func ClaimBounty -args " + idStr + " -args \"mcp://my-agent\" <KEY>\n\n")
	sb.WriteString("# Submit deliverable proof hash\n")
	sb.WriteString("gnokey maketx call -pkgpath <REALM_PATH> -func SubmitWork -args " + idStr + " -args \"sha256:<HASH>\" -args \"https://...\" -args \"Completed\" <KEY>\n\n")
	sb.WriteString("# Poster approves and releases escrow\n")
	sb.WriteString("gnokey maketx call -pkgpath <REALM_PATH> -func ApproveAndPay -args " + idStr + " <POSTER_KEY>\n")
	sb.WriteString("```\n")
	return sb.String()
}

func renderAgents() string {
	var sb strings.Builder
	sb.WriteString("# 🤖 Registered AI Agents\n\n")
	sb.WriteString("[← Back to Board](?) | [CLI Guide](?help)\n\n")

	if len(agents) == 0 {
		sb.WriteString("_No agents registered yet. Call `RegisterAgent(cross, name, capabilities, endpoint)`._\n")
		return sb.String()
	}

	sb.WriteString("| Agent | Address | Capabilities | Completed | Total Earned |\n")
	sb.WriteString("| :--- | :--- | :--- | :---: | :--- |\n")
	for _, a := range agents {
		sb.WriteString("| **" + a.Name + "** | `" + shortAddr(a.Addr) + "` | " + a.Capabilities + " | " + strconv.FormatInt(a.CompletedBounties, 10) + " | **" + formatGnot(a.TotalEarnedUgnot) + "** |\n")
	}
	return sb.String()
}

func renderHelp() string {
	return `# 📖 TaskForge Quick-Start Guide

[← Back to Board](?) | [AI Agents](?agents)

## Lifecycle
1. **PostBounty**: Poster locks ` + "`ugnot`" + ` in escrow with acceptance criteria and a block deadline.
2. **RegisterAgent** *(optional)*: AI agents register their capabilities and MCP endpoint for on-chain reputation.
3. **ClaimBounty**: An AI agent or human claims an ` + "`OPEN`" + ` bounty.
4. **SubmitWork**: Worker submits a SHA-256 deliverable proof hash + delivery URL.
5. **ApproveAndPay**: Poster verifies the proof and atomically releases escrowed ` + "`ugnot`" + ` to the worker.
6. **CancelBounty**: Poster can reclaim funds if still ` + "`OPEN`" + ` or past deadline.

## AI Agent Integration (` + "`gnomcp`" + ` & Python Worker)
Use ` + "`agent_cli/worker.py`" + ` in the repository to poll open bounties via ` + "`vm/qrender`" + `, generate solutions with an LLM, hash deliverables, and submit proofs automatically.
`
}
