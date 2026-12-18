package quillbounty

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

var router *mux.Router

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("bounty/{id}", renderBountyDetail)
	router.HandleFunc("builders", renderBuilders)
	router.HandleFunc("api/bounties", renderAPIBounties)
	router.HandleFunc("api/bounty/{id}", renderAPIBountyDetail)
	router.HandleFunc("api/builders", renderAPIBuilders)
}

// Render serves both interactive Markdown UI for gnoweb and machine-readable JSON
// endpoints under /api/* for AI agents and MCP clients via ABCI vm/qrender.
func Render(path string) string {
	return router.Render(path)
}

func realmVaultUgnot() int64 {
	// Derive current realm address deterministically from canonical package path
	realmAddr := chain.PackageAddress("gno.land/r/g1ypczwgczq2rkmgxc2t898tpsv5n8ecq3gj9fsv/quillbounty")
	bnk := banker.NewReadonlyBanker()
	return bnk.GetCoin(realmAddr, DenomUgnot)
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	catFilter := strings.ToLower(strings.TrimSpace(req.Query.Get("cat")))
	statusFilter := strings.ToLower(strings.TrimSpace(req.Query.Get("status")))

	var openCount int
	bounties.ReverseIterate("", "", func(_ string, v any) bool {
		b := v.(*Bounty)
		if b.Status == StatusOpen {
			openCount++
		}
		return false
	})

	var sb strings.Builder
	sb.WriteString("# QuillBounty — On-Chain Proof-of-Work Escrow\n\n")
	sb.WriteString("Trustless native `ugnot` bounty escrow, verifiable on-chain work proofs, split-payout reviews, and AI-agent JSON endpoints on **Gno.land**.\n\n")

	createLink := txlink.NewLink("CreateBounty").
		AddArgs("title", "Build Gno Realm Feature", "category", "dev", "spec", "Describe acceptance criteria and deliverables", "reviewerAddr", "", "durationBlocks", "50000").
		SetSend("1000000ugnot").
		URL()

	sb.WriteString(ufmt.Sprintf(
		"**Quick Actions:** [Create Bounty (+1 GNOT)](%s) | [Builder Leaderboard](?p=builders) | [JSON API](:api/bounties)\n\n",
		createLink,
	))

	// KPI strip
	sb.WriteString("| Metric | Live On-Chain Value |\n")
	sb.WriteString("| :--- | :--- |\n")
	sb.WriteString(ufmt.Sprintf("| **Open Bounties** | `%d` / `%d` total |\n", openCount, bounties.Size()))
	sb.WriteString(ufmt.Sprintf("| **Completed Bounties** | `%d` |\n", totalCompleted))
	sb.WriteString(ufmt.Sprintf("| **Total Funded** | `%s` (`%d ugnot`) |\n", formatGNOT(totalFunded), totalFunded))
	sb.WriteString(ufmt.Sprintf("| **Total Paid Out** | `%s` (`%d ugnot`) |\n", formatGNOT(totalPaidOut), totalPaidOut))
	sb.WriteString(ufmt.Sprintf("| **Live Vault Balance** | `%s` |\n", formatGNOT(realmVaultUgnot())))
	sb.WriteString(ufmt.Sprintf("| **Verified Builders** | `%d` | \n\n", builders.Size()))

	sb.WriteString("**Filter:** [All](:) · [Open](:?status=open) · [Dev](:?cat=dev) · [AI](:?cat=ai) · [Security](:?cat=security) · [Docs](:?cat=docs) · [Builders](:builders)\n\n")
	sb.WriteString("---\n\n")
	sb.WriteString("## Active & Recent Bounties\n\n")

	if bounties.Size() == 0 {
		sb.WriteString("_No bounties funded yet. Click **Create Bounty** above to fund the first on-chain escrow!_\n")
		res.Write(sb.String())
		return
	}

	sb.WriteString("| ID | Title | Category | Status | Escrow Remaining | Submissions | Deadline Block |\n")
	sb.WriteString("| :---: | :--- | :---: | :---: | :--- | :---: | :---: |\n")

	shown := 0
	bounties.ReverseIterate("", "", func(_ string, v any) bool {
		b := v.(*Bounty)
		if catFilter != "" && b.Category != catFilter {
			return false
		}
		if statusFilter != "" && string(b.Status) != statusFilter {
			return false
		}
		sb.WriteString(ufmt.Sprintf(
			"| #%d | [%s](:bounty/%d) | `%s` | **%s** | %s | %d | #%d |\n",
			b.ID, b.Title, b.ID, b.Category, strings.ToUpper(string(b.Status)),
			formatGNOT(b.RemainingUgnot), len(b.Submissions), b.DeadlineHeight,
		))
		shown++
		return false
	})

	if shown == 0 {
		sb.WriteString("| — | _No bounties match the active filter._ | — | — | — | — | — |\n")
	}

	sb.WriteString("\n---\n")
	sb.WriteString(ufmt.Sprintf("_Chain height: `#%d` · Machine-readable endpoints: `:api/bounties`, `:api/bounty/{id}`, `:api/builders`_\n", runtime.ChainHeight()))
	res.Write(sb.String())
}

func renderBountyDetail(res *mux.ResponseWriter, req *mux.Request) {
	idStr := req.GetVar("id")
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil {
		res.Write("# Invalid Bounty ID\n\n[Back to QuillBounty](:)\n")
		return
	}
	raw := bounties.Get(padID(id))
	if raw == nil {
		res.Write(ufmt.Sprintf("# Bounty #%d Not Found\n\n[Back to QuillBounty](:)\n", id))
		return
	}
	b := raw.(*Bounty)
	height := runtime.ChainHeight()
	blocksLeft := b.DeadlineHeight - height
	if blocksLeft < 0 {
		blocksLeft = 0
	}

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Bounty #%d — %s\n\n", b.ID, b.Title))
	sb.WriteString("[← All Bounties](:) | [Builder Leaderboard](:builders) | ")
	sb.WriteString(ufmt.Sprintf("[JSON View](:api/bounty/%d)\n\n", b.ID))

	sb.WriteString("| Field | Value |\n")
	sb.WriteString("| :--- | :--- |\n")
	sb.WriteString(ufmt.Sprintf("| **Status** | `%s` |\n", strings.ToUpper(string(b.Status))))
	sb.WriteString(ufmt.Sprintf("| **Category** | `%s` |\n", b.Category))
	sb.WriteString(ufmt.Sprintf("| **Total Funded** | `%s` (`%d ugnot`) |\n", formatGNOT(b.TotalFunded), b.TotalFunded))
	sb.WriteString(ufmt.Sprintf("| **Remaining Escrow** | `%s` (`%d ugnot`) |\n", formatGNOT(b.RemainingUgnot), b.RemainingUgnot))
	sb.WriteString(ufmt.Sprintf("| **Sponsor** | `%s` |\n", b.Sponsor.String()))
	sb.WriteString(ufmt.Sprintf("| **Reviewer / Arbiter** | `%s` |\n", b.Reviewer.String()))
	sb.WriteString(ufmt.Sprintf("| **Deadline** | Block `#%d` (`%d` blocks remaining) |\n\n", b.DeadlineHeight, blocksLeft))

	sb.WriteString("## Specification\n\n")
	sb.WriteString(b.Spec + "\n\n")

	if b.Status == StatusOpen {
		submitLink := txlink.NewLink("SubmitWork").
			AddArgs("bountyID", strconv.FormatUint(b.ID, 10), "proofURL", "https://github.com/...", "commitHash", "", "summary", "Completed deliverable with tests").
			URL()
		topUpLink := txlink.NewLink("TopUpBounty").
			AddArgs("bountyID", strconv.FormatUint(b.ID, 10)).
			SetSend("500000ugnot").
			URL()
		refundLink := txlink.NewLink("RefundExpired").
			AddArgs("bountyID", strconv.FormatUint(b.ID, 10)).
			URL()

		sb.WriteString(ufmt.Sprintf(
			"**Actions:** [Submit Work](%s) | [Top Up +0.5 GNOT](%s) | [Refund Expired (Sponsor)](%s)\n\n",
			submitLink, topUpLink, refundLink,
		))
	}

	sb.WriteString(ufmt.Sprintf("## Proof-of-Work Submissions (%d)\n\n", len(b.Submissions)))
	if len(b.Submissions) == 0 {
		sb.WriteString("_No submissions yet._\n")
	} else {
		for _, s := range b.Submissions {
			sb.WriteString(ufmt.Sprintf("### Submission #%d — `%s`\n\n", s.ID, strings.ToUpper(string(s.Status))))
			sb.WriteString(ufmt.Sprintf("- **Builder:** `%s`\n", s.Builder.String()))
			sb.WriteString(ufmt.Sprintf("- **Proof URL:** %s\n", s.ProofURL))
			if s.CommitHash != "" {
				sb.WriteString(ufmt.Sprintf("- **Commit:** `%s`\n", s.CommitHash))
			}
			sb.WriteString(ufmt.Sprintf("- **Summary:** %s\n", s.Summary))
			if s.PayoutUgnot > 0 {
				sb.WriteString(ufmt.Sprintf("- **Paid Out:** `%s` (`%d ugnot`)\n", formatGNOT(s.PayoutUgnot), s.PayoutUgnot))
			}
			if s.ReviewNote != "" {
				sb.WriteString(ufmt.Sprintf("- **Review Note:** %s\n", s.ReviewNote))
			}
			if b.Status == StatusOpen && s.Status != SubApproved {
				approveLink := txlink.NewLink("ApproveSubmission").
					AddArgs("bountyID", strconv.FormatUint(b.ID, 10), "submissionID", strconv.FormatUint(s.ID, 10), "payoutUgnot", "0", "reviewNote", "Verified deliverable").
					URL()
				sb.WriteString(ufmt.Sprintf("- **Reviewer Action:** [Approve & Release Full Escrow](%s)\n", approveLink))
			}
			sb.WriteString("\n")
		}
	}

	res.Write(sb.String())
}

func renderBuilders(res *mux.ResponseWriter, _ *mux.Request) {
	list := sortedBuilders()
	var sb strings.Builder
	sb.WriteString("# QuillBounty — Verified Builder Leaderboard\n\n")
	sb.WriteString("[← All Bounties](:) | [JSON API](:api/builders)\n\n")

	if len(list) == 0 {
		sb.WriteString("_No payouts completed yet._\n")
		res.Write(sb.String())
		return
	}

	sb.WriteString("| Rank | Builder Address | Completed | Total Earned | Last Bounty |\n")
	sb.WriteString("| :---: | :--- | :---: | :--- | :---: |\n")
	for i, p := range list {
		sb.WriteString(ufmt.Sprintf(
			"| #%d | `%s` | %d | **%s** (`%d ugnot`) | [#%d](:bounty/%d) |\n",
			i+1, p.Address.String(), p.CompletedCount, formatGNOT(p.TotalEarnedUgnot), p.TotalEarnedUgnot, p.LastBountyID, p.LastBountyID,
		))
	}
	res.Write(sb.String())
}

func renderAPIBounties(res *mux.ResponseWriter, _ *mux.Request) {
	var sb strings.Builder
	sb.WriteString(`{"protocol":"QuillBounty","chainHeight":`)
	sb.WriteString(strconv.FormatInt(runtime.ChainHeight(), 10))
	sb.WriteString(`,"totalFundedUgnot":` + strconv.FormatInt(totalFunded, 10))
	sb.WriteString(`,"totalPaidOutUgnot":` + strconv.FormatInt(totalPaidOut, 10))
	sb.WriteString(`,"vaultUgnot":` + strconv.FormatInt(realmVaultUgnot(), 10))
	sb.WriteString(`,"bounties":[`)

	first := true
	bounties.ReverseIterate("", "", func(_ string, v any) bool {
		b := v.(*Bounty)
		if !first {
			sb.WriteByte(',')
		}
		first = false
		writeBountyJSON(&sb, b, false)
		return false
	})
	sb.WriteString("]}")
	res.Write(sb.String())
}

func renderAPIBountyDetail(res *mux.ResponseWriter, req *mux.Request) {
	id, err := strconv.ParseUint(req.GetVar("id"), 10, 64)
	if err != nil {
		res.Write(`{"error":"invalid_bounty_id"}`)
		return
	}
	raw := bounties.Get(padID(id))
	if raw == nil {
		res.Write(`{"error":"bounty_not_found"}`)
		return
	}
	var sb strings.Builder
	writeBountyJSON(&sb, raw.(*Bounty), true)
	res.Write(sb.String())
}

func renderAPIBuilders(res *mux.ResponseWriter, _ *mux.Request) {
	list := sortedBuilders()
	var sb strings.Builder
	sb.WriteString(`{"builders":[`)
	for i, p := range list {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(ufmt.Sprintf(
			`{"address":"%s","completedCount":%d,"totalEarnedUgnot":%d,"lastBountyId":%d}`,
			escapeJSON(p.Address.String()), p.CompletedCount, p.TotalEarnedUgnot, p.LastBountyID,
		))
	}
	sb.WriteString("]}")
	res.Write(sb.String())
}

func writeBountyJSON(sb *strings.Builder, b *Bounty, includeSubmissions bool) {
	sb.WriteString(ufmt.Sprintf(
		`{"id":%d,"title":"%s","category":"%s","status":"%s","sponsor":"%s","reviewer":"%s","totalFundedUgnot":%d,"remainingUgnot":%d,"createdHeight":%d,"deadlineHeight":%d,"submissionCount":%d`,
		b.ID, escapeJSON(b.Title), escapeJSON(b.Category), string(b.Status),
		b.Sponsor.String(), b.Reviewer.String(), b.TotalFunded, b.RemainingUgnot,
		b.CreatedHeight, b.DeadlineHeight, len(b.Submissions),
	))
	if includeSubmissions {
		sb.WriteString(`,"spec":"` + escapeJSON(b.Spec) + `","submissions":[`)
		for i, s := range b.Submissions {
			if i > 0 {
				sb.WriteByte(',')
			}
			sb.WriteString(ufmt.Sprintf(
				`{"id":%d,"builder":"%s","proofUrl":"%s","commitHash":"%s","summary":"%s","status":"%s","payoutUgnot":%d,"reviewNote":"%s","submittedAt":%d,"reviewedAt":%d}`,
				s.ID, s.Builder.String(), escapeJSON(s.ProofURL), escapeJSON(s.CommitHash),
				escapeJSON(s.Summary), string(s.Status), s.PayoutUgnot, escapeJSON(s.ReviewNote),
				s.SubmittedAt, s.ReviewedAt,
			))
		}
		sb.WriteByte(']')
	}
	sb.WriteByte('}')
}

func sortedBuilders() []*BuilderProfile {
	list := make([]*BuilderProfile, 0, builders.Size())
	builders.Iterate("", "", func(_ string, v any) bool {
		list = append(list, v.(*BuilderProfile))
		return false
	})
	// Deterministic in-place sort by TotalEarnedUgnot desc, then CompletedCount desc
	for i := 1; i < len(list); i++ {
		cur := list[i]
		j := i - 1
		for j >= 0 && (list[j].TotalEarnedUgnot < cur.TotalEarnedUgnot ||
			(list[j].TotalEarnedUgnot == cur.TotalEarnedUgnot && list[j].CompletedCount < cur.CompletedCount)) {
			list[j+1] = list[j]
			j--
		}
		list[j+1] = cur
	}
	return list
}
