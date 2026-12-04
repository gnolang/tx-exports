package pulsebounty

import (
	"chain/runtime"
	"sort"
	"strconv"
	"strings"

	"gno.land/p/g15zvyg5pumcg7wy63q7mcdjgav030qhmaqu556z/pulsebounty/scoring"
)

const realmBasePath = "/r/g15zvyg5pumcg7wy63q7mcdjgav030qhmaqu556z/pulsebounty"

// Render serves the interactive gnoweb Markdown interface for PulseBounty.
// Supported routes:
//   - ""             : Home dashboard & bounty board
//   - "bounty/<id>"  : Bounty detail, submissions, and CLI commands
//   - "leaderboard"  : On-chain builder reputation leaderboard
//   - "guide"        : Quickstart CLI guide for sponsors and builders
func Render(path string) string {
	clean := strings.Trim(strings.TrimSpace(path), "/")
	if clean == "" {
		return renderHome()
	}
	if clean == "leaderboard" {
		return renderLeaderboard()
	}
	if clean == "guide" {
		return renderGuide()
	}
	if strings.HasPrefix(clean, "bounty/") {
		idStr := strings.TrimPrefix(clean, "bounty/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return renderNav() + "\n\n**Error:** Invalid bounty ID `" + idStr + "`."
		}
		return renderBountyDetail(id)
	}
	return renderNav() + "\n\n**404:** Route `" + clean + "` not found."
}

func renderNav() string {
	return "# PulseBounty — Trustless On-Chain Bounty Escrow\n\n" +
		"[Board](" + realmBasePath + ") | " +
		"[Leaderboard](" + realmBasePath + ":leaderboard) | " +
		"[CLI Guide](" + realmBasePath + ":guide)\n\n" +
		"---"
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString(renderNav())
	sb.WriteString("\n\n")
	sb.WriteString("> Escrow `ugnot` natively in Gno, verify builder submissions on-chain, release instant payouts, and build composable reputation.\n\n")

	// Protocol KPIs
	sb.WriteString("## Protocol Snapshot\n\n")
	sb.WriteString("| Metric | Value |\n")
	sb.WriteString("| --- | --- |\n")
	sb.WriteString("| Active Escrow Locked | **" + scoring.FormatUGNOT(totalEscrowedUGNOT) + "** |\n")
	sb.WriteString("| Total Paid Out | **" + scoring.FormatUGNOT(totalPaidUGNOT) + "** |\n")
	sb.WriteString("| Open Bounties | " + strconv.Itoa(openCount) + " |\n")
	sb.WriteString("| Awarded Bounties | " + strconv.Itoa(awardedCount) + " |\n")
	sb.WriteString("| Ranked Builders | " + strconv.Itoa(len(builderOrder)) + " |\n")
	sb.WriteString("| Current Block Height | `" + strconv.FormatInt(runtime.ChainHeight(), 10) + "` |\n\n")

	// Bounties Table
	sb.WriteString("## Bounty Board\n\n")
	if len(bountyOrder) == 0 {
		sb.WriteString("_No bounties posted yet. Check the [CLI Guide](" + realmBasePath + ":guide) to fund the first bounty._\n")
		return sb.String()
	}

	sb.WriteString("| ID | Title | Category | Reward | Status | Submissions | Deadline Block |\n")
	sb.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")

	// Show newest bounties first
	for i := len(bountyOrder) - 1; i >= 0; i-- {
		b := bounties[bountyOrder[i]]
		idStr := strconv.FormatUint(b.ID, 10)
		link := "[#" + idStr + "](" + realmBasePath + ":bounty/" + idStr + ")"
		titleLink := "[" + escapePipe(b.Title) + "](" + realmBasePath + ":bounty/" + idStr + ")"
		sb.WriteString("| " + link +
			" | " + titleLink +
			" | `" + b.Category + "`" +
			" | **" + scoring.FormatUGNOT(b.RewardUGNOT) + "**" +
			" | `" + string(b.Status) + "`" +
			" | " + strconv.Itoa(len(b.SubmissionIDs)) +
			" | " + strconv.FormatInt(b.DeadlineHeight, 10) + " |\n")
	}

	return sb.String()
}

func renderBountyDetail(id uint64) string {
	var sb strings.Builder
	sb.WriteString(renderNav())
	sb.WriteString("\n\n")

	b, ok := bounties[id]
	if !ok {
		sb.WriteString("**Error:** Bounty #" + strconv.FormatUint(id, 10) + " does not exist.\n")
		return sb.String()
	}

	idStr := strconv.FormatUint(b.ID, 10)
	sb.WriteString("## Bounty #" + idStr + ": " + b.Title + "\n\n")
	sb.WriteString("- **Status:** `" + string(b.Status) + "`\n")
	sb.WriteString("- **Category:** `" + b.Category + "`\n")
	sb.WriteString("- **Escrowed Reward:** **" + scoring.FormatUGNOT(b.RewardUGNOT) + "** (`" + strconv.FormatInt(b.RewardUGNOT, 10) + " ugnot`)\n")
	if b.CoFunderCount > 0 {
		sb.WriteString("- **Co-fund Top-Ups:** " + strconv.Itoa(b.CoFunderCount) + "\n")
	}
	sb.WriteString("- **Sponsor:** `" + b.Sponsor.String() + "`\n")
	sb.WriteString("- **Created Height:** `" + strconv.FormatInt(b.CreatedHeight, 10) + "`\n")
	sb.WriteString("- **Deadline Height:** `" + strconv.FormatInt(b.DeadlineHeight, 10) + "`\n")
	if b.Status == StatusAwarded {
		sb.WriteString("- **Winner:** `" + b.Winner.String() + "` (Submission #" + strconv.FormatUint(b.WinningSubID, 10) + ")\n")
	}

	sb.WriteString("\n### Specification\n\n")
	sb.WriteString(b.Description + "\n\n")

	sb.WriteString("### Submissions (" + strconv.Itoa(len(b.SubmissionIDs)) + ")\n\n")
	if len(b.SubmissionIDs) == 0 {
		sb.WriteString("_No submissions yet._\n\n")
	} else {
		sb.WriteString("| Sub ID | Builder | Proof | Summary | Result |\n")
		sb.WriteString("| --- | --- | --- | --- | --- |\n")
		for _, subID := range b.SubmissionIDs {
			sub := submissions[subID]
			result := "Pending"
			if sub.Accepted {
				result = "**WINNER**"
			}
			sb.WriteString("| #" + strconv.FormatUint(sub.ID, 10) +
				" | `" + shortAddr(sub.Builder) + "`" +
				" | [Proof](" + sub.ProofURL + ")" +
				" | " + escapePipe(sub.Summary) +
				" | " + result + " |\n")
		}
		sb.WriteString("\n")
	}

	if b.Status == StatusOpen {
		sb.WriteString("### Submit Work via `gnokey`\n\n")
		sb.WriteString("```bash\n")
		sb.WriteString("gnokey maketx call \\\n")
		sb.WriteString("  -pkgpath \"gno.land" + realmBasePath + "\" \\\n")
		sb.WriteString("  -func \"SubmitWork\" \\\n")
		sb.WriteString("  -args \"" + idStr + "\" \\\n")
		sb.WriteString("  -args \"https://github.com/your/repo/pull/1\" \\\n")
		sb.WriteString("  -args \"Implemented feature with full gno test coverage\" \\\n")
		sb.WriteString("  -gas-fee 1000000ugnot -gas-wanted 5000000 \\\n")
		sb.WriteString("  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \\\n")
		sb.WriteString("  <your-key>\n")
		sb.WriteString("```\n")
	}

	return sb.String()
}

type rankedBuilder struct {
	prof  *BuilderProfile
	score int64
	tier  string
	rate  int
}

type rankedList []rankedBuilder

func (r rankedList) Len() int { return len(r) }
func (r rankedList) Swap(i, j int) {
	r[i], r[j] = r[j], r[i]
}
func (r rankedList) Less(i, j int) bool {
	if r[i].score != r[j].score {
		return r[i].score > r[j].score
	}
	if r[i].prof.TotalEarnedUGNOT != r[j].prof.TotalEarnedUGNOT {
		return r[i].prof.TotalEarnedUGNOT > r[j].prof.TotalEarnedUGNOT
	}
	return r[i].prof.Address.String() < r[j].prof.Address.String()
}

func renderLeaderboard() string {
	var sb strings.Builder
	sb.WriteString(renderNav())
	sb.WriteString("\n\n")
	sb.WriteString("## Builder Reputation Leaderboard\n\n")
	sb.WriteString("Reputation is computed deterministically via the composable pure package `gno.land/p/g15zvyg5pumcg7wy63q7mcdjgav030qhmaqu556z/pulsebounty/scoring`.\n\n")

	if len(builderOrder) == 0 {
		sb.WriteString("_No builders ranked yet. Submit work to an open bounty to join the leaderboard._\n")
		return sb.String()
	}

	list := make(rankedList, 0, len(builderOrder))
	for _, addr := range builderOrder {
		p := profiles[addr]
		sc := scoring.ReputationScore(p.Wins, p.Submissions, p.TotalEarnedUGNOT)
		list = append(list, rankedBuilder{
			prof:  p,
			score: sc,
			tier:  scoring.RankTier(sc),
			rate:  scoring.AcceptanceRatePct(p.Wins, p.Submissions),
		})
	}

	sort.Sort(list)

	sb.WriteString("| Rank | Builder | Tier | Score | Wins / Subs | Acceptance | Earned |\n")
	sb.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")
	for idx, item := range list {
		sb.WriteString("| #" + strconv.Itoa(idx+1) +
			" | `" + item.prof.Address.String() + "`" +
			" | **" + item.tier + "**" +
			" | " + strconv.FormatInt(item.score, 10) +
			" | " + strconv.Itoa(item.prof.Wins) + " / " + strconv.Itoa(item.prof.Submissions) +
			" | " + strconv.Itoa(item.rate) + "%" +
			" | **" + scoring.FormatUGNOT(item.prof.TotalEarnedUGNOT) + "** |\n")
	}

	return sb.String()
}

func renderGuide() string {
	var sb strings.Builder
	sb.WriteString(renderNav())
	sb.WriteString("\n\n")
	sb.WriteString("## Quickstart CLI Guide (Onyx Testnet)\n\n")
	sb.WriteString("### 1. Create an Escrowed Bounty (Sponsor)\n\n")
	sb.WriteString("```bash\n")
	sb.WriteString("gnokey maketx call \\\n")
	sb.WriteString("  -pkgpath \"gno.land" + realmBasePath + "\" \\\n")
	sb.WriteString("  -func \"CreateBounty\" \\\n")
	sb.WriteString("  -args \"Build Gno Metrics Parser\" \\\n")
	sb.WriteString("  -args \"Write a pure package with 100% gno test coverage\" \\\n")
	sb.WriteString("  -args \"package\" \\\n")
	sb.WriteString("  -args \"50000\" \\\n")
	sb.WriteString("  -send \"500000ugnot\" \\\n")
	sb.WriteString("  -gas-fee 1000000ugnot -gas-wanted 5000000 \\\n")
	sb.WriteString("  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \\\n")
	sb.WriteString("  <sponsor-key>\n")
	sb.WriteString("```\n\n")
	sb.WriteString("### 2. Co-Fund an Open Bounty (Anyone)\n\n")
	sb.WriteString("```bash\n")
	sb.WriteString("gnokey maketx call \\\n")
	sb.WriteString("  -pkgpath \"gno.land" + realmBasePath + "\" \\\n")
	sb.WriteString("  -func \"TopUpBounty\" -args \"1\" \\\n")
	sb.WriteString("  -send \"250000ugnot\" \\\n")
	sb.WriteString("  -gas-fee 1000000ugnot -gas-wanted 5000000 \\\n")
	sb.WriteString("  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \\\n")
	sb.WriteString("  <funder-key>\n")
	sb.WriteString("```\n\n")
	sb.WriteString("### 3. Award & Release Escrow (Sponsor)\n\n")
	sb.WriteString("```bash\n")
	sb.WriteString("gnokey maketx call \\\n")
	sb.WriteString("  -pkgpath \"gno.land" + realmBasePath + "\" \\\n")
	sb.WriteString("  -func \"AwardBounty\" -args \"1\" -args \"1\" \\\n")
	sb.WriteString("  -gas-fee 1000000ugnot -gas-wanted 5000000 \\\n")
	sb.WriteString("  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \\\n")
	sb.WriteString("  <sponsor-key>\n")
	sb.WriteString("```\n")
	return sb.String()
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func escapePipe(s string) string {
	return strings.ReplaceAll(s, "|", "\\|")
}
