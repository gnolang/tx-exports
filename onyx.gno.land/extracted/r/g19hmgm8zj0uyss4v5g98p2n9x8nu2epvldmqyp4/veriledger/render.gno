package veriledger

import (
	"sort"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const realmRoutePrefix = "/r/g19hmgm8zj0uyss4v5g98p2n9x8nu2epvldmqyp4/veriledger"

// Render serves the multi-route gnoweb Markdown dashboard for VeriLedger.
// All attacker-controlled strings and path parameters are sanitized via p/nt/markdown/sanitize/v0.
func Render(path string) string {
	trimmed := strings.Trim(strings.TrimSpace(path), "/")
	if trimmed == "" {
		return renderHome()
	}
	if trimmed == "leaderboard" {
		return renderLeaderboard()
	}
	if trimmed == "verify" {
		return renderVerifySpec()
	}
	if strings.HasPrefix(trimmed, "bounty/") {
		idStr := strings.TrimPrefix(trimmed, "bounty/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return renderNotFound(trimmed)
		}
		return renderBountyDetail(id)
	}
	return renderNotFound(trimmed)
}

func renderNav() string {
	return ufmt.Sprintf(
		"[Overview](%s) · [Leaderboard](%s:leaderboard) · [Commit-Reveal Spec](%s:verify)\n\n",
		realmRoutePrefix, realmRoutePrefix, realmRoutePrefix,
	)
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# VeriLedger — Commit-Reveal Security Audit & Bounty Escrow\n\n")
	sb.WriteString(renderNav())
	sb.WriteString("> Zero-indexer, anti-frontrunning GNOT escrow protocol on Gno.land. Researchers commit domain-separated SHA-256 hashes before revealing findings; issuers settle GNOT payouts directly via `chain/banker`.\n\n")

	sb.WriteString("## Protocol Metrics\n\n")
	sb.WriteString("| Metric | Value |\n")
	sb.WriteString("|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| Active Escrowed Pool | **%s** |\n", formatGnot(totalEscrowed)))
	sb.WriteString(ufmt.Sprintf("| Cumulative Paid Out | **%s** |\n", formatGnot(totalPaidUgnot)))
	sb.WriteString(ufmt.Sprintf("| Total Bounties | **%d** |\n", totalBounties))
	sb.WriteString(ufmt.Sprintf("| Verified Findings | **%d** |\n", totalVerified))
	sb.WriteString(ufmt.Sprintf("| Protocol Fee | **%d bps** (2.50%% default) |\n", protocolFeeBps))
	sb.WriteString(ufmt.Sprintf("| Treasury Accrued | **%s** |\n\n", formatGnot(treasuryUgnot)))

	sb.WriteString("## Bounties Ledger\n\n")
	if bountiesByID.Size() == 0 {
		sb.WriteString("_No bounties funded yet. Call `CreateBounty(title, scopeURI, severity, durationBlocks)` with attached `ugnot`._\n\n")
		return sb.String()
	}

	sb.WriteString("| ID | Title | Severity | Escrow | Status | Commits / Reveals | Deadline Block |\n")
	sb.WriteString("|---|---|---|---|---|---|---|\n")
	bountiesByID.ReverseIterate("", "", func(_ string, v any) bool {
		b := v.(*Bounty)
		link := ufmt.Sprintf("[#%d](%s:bounty/%d)", b.ID, realmRoutePrefix, b.ID)
		sb.WriteString(ufmt.Sprintf(
			"| %s | %s | `%s` | %s | `%s` | %d / %d | %d |\n",
			link,
			sanitize.TableCell(b.Title),
			sanitize.TableCell(b.Severity),
			formatGnot(b.EscrowUgnot),
			sanitize.TableCell(b.Status),
			b.CommitCount,
			b.RevealedCount,
			b.DeadlineHeight,
		))
		return false
	})
	sb.WriteString("\n")
	return sb.String()
}

func renderBountyDetail(bountyID uint64) string {
	b, ok := GetBountySnapshot(bountyID)
	if !ok {
		return renderNotFound("bounty/" + strconv.FormatUint(bountyID, 10))
	}

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Bounty #%d — %s\n\n", b.ID, sanitize.InlineText(b.Title)))
	sb.WriteString(renderNav())

	sb.WriteString("| Field | Value |\n")
	sb.WriteString("|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| Issuer | `%s` |\n", sanitize.TableCell(b.Issuer.String())))
	sb.WriteString(ufmt.Sprintf("| Scope URI | `%s` |\n", sanitize.TableCell(b.ScopeURI)))
	sb.WriteString(ufmt.Sprintf("| Severity Tier | `%s` |\n", sanitize.TableCell(b.Severity)))
	sb.WriteString(ufmt.Sprintf("| Remaining Escrow | **%s** (`%d ugnot`) |\n", formatGnot(b.EscrowUgnot), b.EscrowUgnot))
	sb.WriteString(ufmt.Sprintf("| Paid Out | **%s** |\n", formatGnot(b.PaidUgnot)))
	sb.WriteString(ufmt.Sprintf("| Status | `%s` |\n", sanitize.TableCell(b.Status)))
	sb.WriteString(ufmt.Sprintf("| Created / Deadline | Block `%d` → `%d` |\n\n", b.CreatedHeight, b.DeadlineHeight))

	sb.WriteString("## Submissions (Commit-Reveal Audit Trail)\n\n")
	if len(b.SubmissionIDs) == 0 {
		sb.WriteString("_No commits submitted yet._\n\n")
	} else {
		sb.WriteString("| Sub ID | Researcher | Commit SHA-256 | Status | Report URI | Awarded |\n")
		sb.WriteString("|---|---|---|---|---|---|\n")
		for _, subID := range b.SubmissionIDs {
			sub, found := GetSubmissionSnapshot(subID)
			if !found {
				continue
			}
			uriCell := "_sealed until reveal_"
			if sub.ReportURI != "" {
				uriCell = "`" + sanitize.TableCell(sub.ReportURI) + "`"
			}
			shortCommit := sub.CommitHex
			if len(shortCommit) > 16 {
				shortCommit = shortCommit[:16] + "..."
			}
			sb.WriteString(ufmt.Sprintf(
				"| #%d | `%s` | `%s` | `%s` | %s | %s |\n",
				sub.ID,
				sanitize.TableCell(sub.Researcher.String()),
				sanitize.TableCell(shortCommit),
				sanitize.TableCell(sub.Status),
				uriCell,
				formatGnot(sub.AwardedUgnot),
			))
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Submit via gnokey\n\n")
	sb.WriteString("```bash\n")
	sb.WriteString(ufmt.Sprintf("# 1. Commit SHA-256(\"VERILEDGER_V1|%d|<your_g1_addr>|<salt>|<report_uri>\")\n", b.ID))
	sb.WriteString(ufmt.Sprintf("gnokey maketx call -pkgpath %s -func CommitFinding -args %d -args <sha256_hex> <key>\n",
		"gno.land"+realmRoutePrefix, b.ID))
	sb.WriteString("```\n")
	return sb.String()
}

func renderLeaderboard() string {
	var sb strings.Builder
	sb.WriteString("# VeriLedger — Security Researcher Leaderboard\n\n")
	sb.WriteString(renderNav())

	if leaderboard.Size() == 0 {
		sb.WriteString("_No settled findings yet._\n")
		return sb.String()
	}

	rows := make([]*ResearcherStats, 0, leaderboard.Size())
	leaderboard.Iterate("", "", func(_ string, v any) bool {
		rows = append(rows, v.(*ResearcherStats))
		return false
	})
	sort.Sort(byReputation(rows))

	sb.WriteString("| Rank | Researcher | Reputation | Verified Audits | Total Earned |\n")
	sb.WriteString("|---|---|---|---|---|\n")
	for idx, r := range rows {
		sb.WriteString(ufmt.Sprintf(
			"| #%d | `%s` | **%d** | %d | %s |\n",
			idx+1,
			sanitize.TableCell(r.Address.String()),
			r.ReputationScore,
			r.VerifiedFindings,
			formatGnot(r.TotalEarnedUgnot),
		))
	}
	return sb.String()
}

func renderVerifySpec() string {
	var sb strings.Builder
	sb.WriteString("# VeriLedger — Commit-Reveal Cryptographic Specification\n\n")
	sb.WriteString(renderNav())
	sb.WriteString("VeriLedger prevents mempool frontrunning and copycat vulnerability theft by binding every audit commitment to both the bounty ID and the researcher's Bech32 address:\n\n")
	sb.WriteString("```text\n")
	sb.WriteString("preimage = \"VERILEDGER_V1|\" + bountyID + \"|\" + researcherAddr + \"|\" + salt + \"|\" + reportURI\n")
	sb.WriteString("commitHex = lowercase(hex(sha256(utf8(preimage))))\n")
	sb.WriteString("```\n\n")
	sb.WriteString("- Constant-time hex verification via `p/escrowmath.ConstantTimeEqualHex`\n")
	sb.WriteString("- 100-block post-deadline review grace window protects revealed findings against issuer refund rug-pulls\n")
	sb.WriteString("- EOA `IsUserCall()` + `OriginSend()` pairing prevents intermediate realm envelope bypasses\n")
	return sb.String()
}

func renderNotFound(path string) string {
	var sb strings.Builder
	sb.WriteString("# Route Not Found\n\n")
	sb.WriteString(renderNav())
	sb.WriteString("Unknown path: `" + sanitize.InlineText(path) + "`\n")
	return sb.String()
}

type byReputation []*ResearcherStats

func (s byReputation) Len() int { return len(s) }
func (s byReputation) Swap(i, j int) {
	s[i], s[j] = s[j], s[i]
}
func (s byReputation) Less(i, j int) bool {
	if s[i].ReputationScore != s[j].ReputationScore {
		return s[i].ReputationScore > s[j].ReputationScore
	}
	if s[i].TotalEarnedUgnot != s[j].TotalEarnedUgnot {
		return s[i].TotalEarnedUgnot > s[j].TotalEarnedUgnot
	}
	return s[i].Address.String() < s[j].Address.String()
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac < 0 {
		frac = -frac
	}
	return ufmt.Sprintf("%d.%06d GNOT", whole, frac)
}
