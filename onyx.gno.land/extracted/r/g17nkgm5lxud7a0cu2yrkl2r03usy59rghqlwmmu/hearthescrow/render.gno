package hearthescrow

import (
	"strconv"
	"strings"

	"gno.land/p/nt/mdalert/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g17nkgm5lxud7a0cu2yrkl2r03usy59rghqlwmmu/escrowkit"
)

var router *mux.Router

func initRouter() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("quest/{id}", renderQuestDetail)
	router.HandleFunc("builder/{addr}", renderBuilderPassport)
	router.HandleFunc("leaderboard", renderLeaderboard)
	router.HandleFunc("arbiter/{addr}", renderArbiterDocket)
	router.HandleFunc("stats", renderStatsAudit)
	router.SetNotFoundHandler(renderNotFound)
}

// Render serves the full GnoWeb Markdown + on-chain SVG application UI.
func Render(path string) string {
	return router.Render(path)
}

func renderNav(active string) string {
	links := []struct {
		key   string
		label string
		href  string
	}{
		{"home", "Tavern Hall", RealmURLPath},
		{"leaderboard", "Guild Leaderboard", RealmURLPath + ":leaderboard"},
		{"stats", "Solvency Audit", RealmURLPath + ":stats"},
	}
	parts := make([]string, 0, len(links)+1)
	for _, l := range links {
		if l.key == active {
			parts = append(parts, "**["+l.label+"]("+l.href+")**")
		} else {
			parts = append(parts, "["+l.label+"]("+l.href+")")
		}
	}
	parts = append(parts, "[+ Create Quest]("+escrowkit.TxLink(RealmURLPath, "CreateQuest")+")")
	return strings.Join(parts, " &nbsp;|&nbsp; ") + "\n\n---\n\n"
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# HearthEscrow — Gnome Tavern Milestone Vault & Guild Ledger\n\n")
	b.WriteString(renderNav("home"))

	vaultBal, accounted, solvent := VerifySolvency()
	if !solvent {
		b.WriteString(mdalert.Alert{
			Type:    mdalert.TypeCaution,
			Title:   "Vault Solvency Mismatch",
			Message: ufmt.Sprintf("Vault balance (%s) is below accounted escrow (%s).", escrowkit.FormatGNOT(vaultBal), escrowkit.FormatGNOT(accounted)),
		}.String() + "\n")
	}

	b.WriteString(escrowkit.RenderTVLBreakdownSVG(
		totalEscrowedUgnot,
		totalReleasedUgnot,
		totalRefundedUgnot,
		openQuestCount,
		activeQuestCount,
		completedQuestCount,
	) + "\n\n")

	// Filter query params
	statusFilter := strings.ToLower(strings.TrimSpace(req.Query.Get("status")))
	catFilter := strings.ToLower(strings.TrimSpace(req.Query.Get("category")))
	page := 1
	if pStr := req.Query.Get("page"); pStr != "" {
		if parsed, err := strconv.Atoi(pStr); err == nil && parsed > 0 {
			page = parsed
		}
	}

	b.WriteString("**Filter by Status:** ")
	b.WriteString("[All](" + RealmURLPath + ") · ")
	b.WriteString("[Open](" + RealmURLPath + ":?status=open) · ")
	b.WriteString("[Active](" + RealmURLPath + ":?status=active) · ")
	b.WriteString("[Completed](" + RealmURLPath + ":?status=completed) · ")
	b.WriteString("[Cancelled](" + RealmURLPath + ":?status=cancelled)\n\n")

	b.WriteString("**Filter by Category:** ")
	cats := []string{"realms", "defi", "tooling", "frontend", "security", "community", "ai"}
	for i, c := range cats {
		if i > 0 {
			b.WriteString(" · ")
		}
		b.WriteString("[" + c + "](" + RealmURLPath + ":?category=" + c + ")")
	}
	b.WriteString("\n\n")

	// Collect matching quests reverse-chronologically
	matched := make([]*Quest, 0)
	quests.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		if statusFilter != "" && strings.ToLower(q.Status.String()) != statusFilter {
			return false
		}
		if catFilter != "" && q.Category != catFilter {
			return false
		}
		matched = append(matched, q)
		return false
	})

	b.WriteString("## Quest Ledger\n\n")
	if len(matched) == 0 {
		b.WriteString(mdalert.Alert{
			Type:    mdalert.TypeInfo,
			Title:   "No Matching Quests",
			Message: "No quests match the current filter. Lock ugnot into a milestone escrow using the [+ Create Quest](" + escrowkit.TxLink(RealmURLPath, "CreateQuest") + ") action link.",
		}.String() + "\n")
		res.Write(b.String())
		return
	}

	start := (page - 1) * MaxQuestsPerPage
	if start >= len(matched) {
		start = 0
		page = 1
	}
	end := start + MaxQuestsPerPage
	if end > len(matched) {
		end = len(matched)
	}

	b.WriteString("| ID | Quest | Category | Status | Funded | Remaining | Milestones | Builder |\n")
	b.WriteString("|---:|---|---|---|---:|---:|---:|---|\n")
	for _, q := range matched[start:end] {
		settled := 0
		for _, m := range q.Milestones {
			if m.Status == MilestonePaid || m.Status == MilestoneResolved {
				settled++
			}
		}
		builderCol := "_Open for bids_"
		if q.Builder != "" {
			builderCol = ufmt.Sprintf("[%s](%s:builder/%s)", escrowkit.ShortAddr(q.Builder.String()), RealmURLPath, q.Builder.String())
		}
		b.WriteString(ufmt.Sprintf(
			"| [#%d](%s:quest/%d) | [%s](%s:quest/%d) | `%s` | **%s** | %s | %s | %d/%d | %s |\n",
			q.ID, RealmURLPath, q.ID,
			escrowkit.SafeCell(q.Title), RealmURLPath, q.ID,
			q.Category,
			q.Status.String(),
			escrowkit.FormatGNOT(q.TotalFundedUgnot),
			escrowkit.FormatGNOT(q.RemainingEscrowUgnot),
			settled, len(q.Milestones),
			builderCol,
		))
	}
	b.WriteString("\n")

	if len(matched) > MaxQuestsPerPage {
		totalPages := (len(matched) + MaxQuestsPerPage - 1) / MaxQuestsPerPage
		b.WriteString(ufmt.Sprintf("Page %d of %d", page, totalPages))
		if page > 1 {
			b.WriteString(ufmt.Sprintf(" · [Previous](%s:?page=%d)", RealmURLPath, page-1))
		}
		if page < totalPages {
			b.WriteString(ufmt.Sprintf(" · [Next](%s:?page=%d)", RealmURLPath, page+1))
		}
		b.WriteString("\n\n")
	}

	b.WriteString("---\n")
	b.WriteString(ufmt.Sprintf("_Vault Address: %s · Zero happy-path protocol fee · Built by WebinStudio for Gnome Tavern Hackathon_\n", escrowkit.SafeCode(VaultAddress().String())))
	res.Write(b.String())
}

func renderQuestDetail(res *mux.ResponseWriter, req *mux.Request) {
	idStr := req.GetVar("id")
	idVal, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil || idVal == 0 {
		renderNotFound(res, req)
		return
	}
	q, ok := quests.Get(questKey(idVal)).(*Quest)
	if !ok || q == nil {
		renderNotFound(res, req)
		return
	}

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Quest #%d — %s\n\n", q.ID, escrowkit.SafeInline(q.Title)))
	b.WriteString(renderNav("quest"))

	if q.Summary != "" {
		b.WriteString(escrowkit.SafeInline(q.Summary) + "\n\n")
	}

	// Render on-chain SVG Milestone Timeline
	amounts := make([]int64, len(q.Milestones))
	statuses := make([]string, len(q.Milestones))
	for i, m := range q.Milestones {
		amounts[i] = m.EscrowUgnot
		statuses[i] = m.Status.String()
	}
	b.WriteString(escrowkit.RenderMilestoneTimelineSVG(q.Title, amounts, statuses) + "\n\n")

	// Core metadata table
	builderLink := "_Unassigned (Open)_"
	if q.Builder != "" {
		builderLink = ufmt.Sprintf("[%s](%s:builder/%s)", escrowkit.ShortAddr(q.Builder.String()), RealmURLPath, q.Builder.String())
	}
	b.WriteString("| Field | Value |\n|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Status | **%s** (`%s`) |\n", q.Status.String(), q.Category))
	b.WriteString(ufmt.Sprintf("| Patron | %s |\n", escrowkit.SafeCode(q.Patron.String())))
	b.WriteString(ufmt.Sprintf("| Assigned Builder | %s |\n", builderLink))
	b.WriteString(ufmt.Sprintf("| Independent Arbiter | [%s](%s:arbiter/%s) (Dispute fee: %d bps) |\n", escrowkit.ShortAddr(q.Arbiter.String()), RealmURLPath, q.Arbiter.String(), q.ArbiterFeeBps))
	b.WriteString(ufmt.Sprintf("| Total Funded / Remaining | **%s** / **%s** |\n", escrowkit.FormatGNOT(q.TotalFundedUgnot), escrowkit.FormatGNOT(q.RemainingEscrowUgnot)))
	b.WriteString(ufmt.Sprintf("| Review Window / Deadline | %d blocks / Block #%d |\n\n", q.ReviewWindowBlocks, q.DeadlineHeight))

	// Quick GnoWeb Transaction Actions
	idParam := strconv.FormatUint(q.ID, 10)
	b.WriteString("### Quick On-Chain Actions\n\n")
	actions := make([]string, 0)
	if q.Status == QuestOpen || q.Status == QuestActive {
		actions = append(actions, "[Co-Sponsor / Top Up]("+escrowkit.TxLink(RealmURLPath, "TopUpQuest", "questID", idParam)+")")
	}
	if q.Status == QuestOpen {
		actions = append(actions, "[Apply as Builder]("+escrowkit.TxLink(RealmURLPath, "ApplyForQuest", "questID", idParam)+")")
		actions = append(actions, "[Assign Builder (Patron)]("+escrowkit.TxLink(RealmURLPath, "AssignBuilder", "questID", idParam)+")")
		actions = append(actions, "[Cancel Open Quest (Patron)]("+escrowkit.TxLink(RealmURLPath, "CancelOpenQuest", "questID", idParam)+")")
	}
	if q.Status == QuestOpen || q.Status == QuestActive {
		actions = append(actions, "[Reclaim Expired Pending]("+escrowkit.TxLink(RealmURLPath, "ReclaimExpiredQuest", "questID", idParam)+")")
	}
	if len(actions) > 0 {
		b.WriteString(strings.Join(actions, " &nbsp;|&nbsp; ") + "\n\n")
	}

	// Milestones table
	b.WriteString("## Milestones\n\n")
	b.WriteString("| # | Milestone | Weight | Escrowed | Status | Deliverable Proof | Actions |\n")
	b.WriteString("|---:|---|---:|---:|---|---|---|\n")
	for _, m := range q.Milestones {
		idxStr := strconv.Itoa(m.Index)
		proofCol := "—"
		if m.ProofURL != "" {
			proofCol = "[Evidence](" + m.ProofURL + ")"
			if m.CommitHash != "" {
				proofCol += " " + escrowkit.SafeCode(m.CommitHash)
			}
		}
		mActions := "—"
		switch m.Status {
		case MilestonePending:
			if q.Status == QuestActive {
				mActions = "[Submit](" + escrowkit.TxLink(RealmURLPath, "SubmitMilestone", "questID", idParam, "milestoneIdx", idxStr) + ")"
			}
		case MilestoneSubmitted:
			mActions = "[Approve](" + escrowkit.TxLink(RealmURLPath, "ApproveMilestone", "questID", idParam, "milestoneIdx", idxStr) + ") · " +
				"[Dispute](" + escrowkit.TxLink(RealmURLPath, "OpenDispute", "questID", idParam, "milestoneIdx", idxStr) + ") · " +
				"[Timeout Claim](" + escrowkit.TxLink(RealmURLPath, "ClaimTimeoutPayout", "questID", idParam, "milestoneIdx", idxStr) + ")"
		case MilestoneDisputed:
			mActions = "[Resolve (Arbiter)](" + escrowkit.TxLink(RealmURLPath, "ResolveDispute", "questID", idParam, "milestoneIdx", idxStr) + ")"
		case MilestonePaid:
			mActions = ufmt.Sprintf("Paid %s", escrowkit.FormatGNOT(m.BuilderPaidUgnot))
		case MilestoneResolved:
			mActions = ufmt.Sprintf("B:%s / P:%s", escrowkit.FormatGNOT(m.BuilderPaidUgnot), escrowkit.FormatGNOT(m.PatronRefundedUgnot))
		case MilestoneRefunded:
			mActions = ufmt.Sprintf("Refunded %s", escrowkit.FormatGNOT(m.PatronRefundedUgnot))
		}

		b.WriteString(ufmt.Sprintf(
			"| %d | %s | %d bps | %s | **%s** | %s | %s |\n",
			m.Index+1,
			escrowkit.SafeCell(m.Title),
			m.Bps,
			escrowkit.FormatGNOT(m.EscrowUgnot),
			m.Status.String(),
			proofCol,
			mActions,
		))
	}
	b.WriteString("\n")

	// Dispute notices if any
	for _, m := range q.Milestones {
		if m.Status == MilestoneDisputed {
			b.WriteString(mdalert.Alert{
				Type:  mdalert.TypeWarning,
				Title: ufmt.Sprintf("Active Dispute on Milestone #%d", m.Index+1),
				Message: ufmt.Sprintf("Opened by %s — Reason: %s",
					escrowkit.SafeCode(m.DisputeBy.String()), escrowkit.SafeInline(m.DisputeReason)),
			}.String() + "\n")
		} else if m.Status == MilestoneResolved && m.ArbiterRuling != "" {
			b.WriteString(mdalert.Alert{
				Type:  mdalert.TypeNote,
				Title: ufmt.Sprintf("Arbiter Ruling on Milestone #%d", m.Index+1),
				Message: ufmt.Sprintf("Ruling: %s (Builder: %s, Refunded: %s, Arbiter Fee: %s)",
					escrowkit.SafeInline(m.ArbiterRuling),
					escrowkit.FormatGNOT(m.BuilderPaidUgnot),
					escrowkit.FormatGNOT(m.PatronRefundedUgnot),
					escrowkit.FormatGNOT(m.ArbiterPaidUgnot)),
			}.String() + "\n")
		}
	}

	// Co-Sponsors table
	b.WriteString("## Funding Sponsors\n\n")
	b.WriteString("| Sponsor | Contributed | Block |\n|---|---:|---:|\n")
	for _, c := range q.Contributors {
		b.WriteString(ufmt.Sprintf("| %s | %s | #%d |\n", escrowkit.SafeCode(c.Sponsor.String()), escrowkit.FormatGNOT(c.AmountUgnot), c.Height))
	}
	b.WriteString("\n")

	// Applicants table
	if len(q.Applications) > 0 {
		b.WriteString("## Builder Applications\n\n")
		b.WriteString("| Builder | Pitch | Portfolio / Repo | Action |\n|---|---|---|---|\n")
		for _, app := range q.Applications {
			repoCol := "—"
			if app.RepoURL != "" {
				repoCol = "[Repository](" + app.RepoURL + ")"
			}
			assignLink := "—"
			if q.Status == QuestOpen {
				assignLink = "[Assign](" + escrowkit.TxLink(RealmURLPath, "AssignBuilder", "questID", idParam, "builderAddr", app.Builder.String()) + ")"
			}
			b.WriteString(ufmt.Sprintf(
				"| [%s](%s:builder/%s) | %s | %s | %s |\n",
				escrowkit.ShortAddr(app.Builder.String()), RealmURLPath, app.Builder.String(),
				escrowkit.SafeCell(app.Pitch),
				repoCol,
				assignLink,
			))
		}
		b.WriteString("\n")
	}

	res.Write(b.String())
}

func renderBuilderPassport(res *mux.ResponseWriter, req *mux.Request) {
	addrStr := req.GetVar("addr")
	var b strings.Builder
	b.WriteString("# Builder Guild Passport\n\n")
	b.WriteString(renderNav("builder"))

	bp, ok := builders.Get(addrStr).(*BuilderProfile)
	if !ok || bp == nil {
		b.WriteString(mdalert.Alert{
			Type:    mdalert.TypeInfo,
			Title:   "Unranked Builder",
			Message: ufmt.Sprintf("Address %s has no settled milestones on HearthEscrow yet.", escrowkit.SafeCode(addrStr)),
		}.String() + "\n")
		res.Write(b.String())
		return
	}
	rank := GuildRank(bp.XP)

	b.WriteString(escrowkit.RenderGuildCrestSVG(
		bp.Address.String(),
		rank,
		bp.XP,
		bp.MilestonesShipped,
		bp.QuestsCompleted,
		bp.TotalEarnedUgnot,
	) + "\n\n")

	b.WriteString("| Metric | Verified On-Chain Value |\n|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Address | %s |\n", escrowkit.SafeCode(bp.Address.String())))
	b.WriteString(ufmt.Sprintf("| Guild Tier | **%s** (%d XP) |\n", rank, bp.XP))
	b.WriteString(ufmt.Sprintf("| Milestones Shipped | %d |\n", bp.MilestonesShipped))
	b.WriteString(ufmt.Sprintf("| Quests Completed | %d |\n", bp.QuestsCompleted))
	b.WriteString(ufmt.Sprintf("| Total Verified Earnings | **%s** |\n", escrowkit.FormatGNOT(bp.TotalEarnedUgnot)))
	b.WriteString(ufmt.Sprintf("| Dispute Record (Won / Partial / Lost) | %d / %d / %d |\n\n", bp.DisputesWon, bp.DisputesPartial, bp.DisputesLost))

	if len(bp.RecentProofs) > 0 {
		b.WriteString("## Verified Milestone Delivery Receipts\n\n")
		b.WriteString("| Quest | Milestone | Evidence | Paid | Block |\n|---|---|---|---:|---:|\n")
		for i := len(bp.RecentProofs) - 1; i >= 0; i-- {
			rec := bp.RecentProofs[i]
			ev := "[Proof](" + rec.ProofURL + ")"
			if rec.CommitHash != "" {
				ev += " " + escrowkit.SafeCode(rec.CommitHash)
			}
			b.WriteString(ufmt.Sprintf(
				"| [#%d %s](%s:quest/%d) | %s | %s | %s | #%d |\n",
				rec.QuestID, escrowkit.SafeCell(rec.QuestTitle), RealmURLPath, rec.QuestID,
				escrowkit.SafeCell(rec.MilestoneTitle),
				ev,
				escrowkit.FormatGNOT(rec.PaidUgnot),
				rec.SettledHeight,
			))
		}
	}

	res.Write(b.String())
}

func renderLeaderboard(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# HearthEscrow Guild Hall of Fame\n\n")
	b.WriteString(renderNav("leaderboard"))

	sorted := sortedBuilders()
	if len(sorted) == 0 {
		b.WriteString(mdalert.Alert{
			Type:    mdalert.TypeInfo,
			Title:   "Hall of Fame Awaits First Settled Milestone",
			Message: "Ship and settle a milestone on any HearthEscrow quest to earn soulbound Guild XP and appear on the leaderboard.",
		}.String() + "\n")
		res.Write(b.String())
		return
	}

	b.WriteString("| Rank | Builder | Guild Tier | XP | Milestones | Quests | Total Earned |\n")
	b.WriteString("|---:|---|---|---:|---:|---:|---:|\n")
	for i, bp := range sorted {
		if i >= 50 {
			break
		}
		b.WriteString(ufmt.Sprintf(
			"| #%d | [%s](%s:builder/%s) | **%s** | %d | %d | %d | %s |\n",
			i+1,
			escrowkit.ShortAddr(bp.Address.String()), RealmURLPath, bp.Address.String(),
			GuildRank(bp.XP),
			bp.XP,
			bp.MilestonesShipped,
			bp.QuestsCompleted,
			escrowkit.FormatGNOT(bp.TotalEarnedUgnot),
		))
	}
	res.Write(b.String())
}

func renderArbiterDocket(res *mux.ResponseWriter, req *mux.Request) {
	addrStr := req.GetVar("addr")
	var b strings.Builder
	b.WriteString("# Independent Arbiter Docket\n\n")
	b.WriteString(renderNav("arbiter"))

	b.WriteString(ufmt.Sprintf("Arbiter: %s\n\n", escrowkit.SafeCode(addrStr)))
	if ap, ok := arbiters.Get(addrStr).(*ArbiterProfile); ok && ap != nil {
		b.WriteString(ufmt.Sprintf("- **Active Disputes:** %d\n- **Cases Resolved:** %d\n- **Total Arbitration Fees Earned:** %s\n\n",
			ap.ActiveDisputes, ap.CasesResolved, escrowkit.FormatGNOT(ap.TotalFeesUgnot)))
	}

	b.WriteString("## Active & Historical Cases\n\n")
	found := false
	b.WriteString("| Quest | Milestone | Status | Amount | Detail |\n|---|---|---|---:|---|\n")
	quests.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		if q.Arbiter.String() != addrStr {
			return false
		}
		for _, m := range q.Milestones {
			if m.Status == MilestoneDisputed || (m.Status == MilestoneResolved && m.ArbiterRuling != "") {
				found = true
				detail := escrowkit.SafeCell(m.DisputeReason)
				if m.Status == MilestoneResolved {
					detail = "Ruling: " + escrowkit.SafeCell(m.ArbiterRuling)
				}
				b.WriteString(ufmt.Sprintf(
					"| [#%d %s](%s:quest/%d) | #%d %s | **%s** | %s | %s |\n",
					q.ID, escrowkit.SafeCell(q.Title), RealmURLPath, q.ID,
					m.Index+1, escrowkit.SafeCell(m.Title),
					m.Status.String(),
					escrowkit.FormatGNOT(m.EscrowUgnot),
					detail,
				))
			}
		}
		return false
	})
	if !found {
		b.WriteString("| — | — | None | 0.00 GNOT | No disputes assigned to this arbiter yet. |\n")
	}
	res.Write(b.String())
}

func renderStatsAudit(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# HearthEscrow Live Solvency & Security Audit\n\n")
	b.WriteString(renderNav("stats"))

	vaultBal, accounted, _ := VerifySolvency()
	b.WriteString(escrowkit.RenderSolvencyBadgeSVG(vaultBal, accounted) + "\n\n")

	b.WriteString("## On-Chain Accounting Breakdown\n\n")
	b.WriteString("| Invariant / Metric | Value |\n|---|---:|\n")
	b.WriteString(ufmt.Sprintf("| Vault Address | %s |\n", escrowkit.SafeCode(VaultAddress().String())))
	b.WriteString(ufmt.Sprintf("| Live Bank Balance (`ugnot`) | %s (`%d ugnot`) |\n", escrowkit.FormatGNOT(vaultBal), vaultBal))
	b.WriteString(ufmt.Sprintf("| Accounted Active Escrows (`totalEscrowedUgnot`) | %s (`%d ugnot`) |\n", escrowkit.FormatGNOT(accounted), accounted))
	b.WriteString(ufmt.Sprintf("| Cumulative Builder Payouts | %s (`%d ugnot`) |\n", escrowkit.FormatGNOT(totalReleasedUgnot), totalReleasedUgnot))
	b.WriteString(ufmt.Sprintf("| Cumulative Contributor Refunds | %s (`%d ugnot`) |\n", escrowkit.FormatGNOT(totalRefundedUgnot), totalRefundedUgnot))
	b.WriteString(ufmt.Sprintf("| Cumulative Arbiter Dispute Fees | %s (`%d ugnot`) |\n", escrowkit.FormatGNOT(totalArbiterFeesUgnot), totalArbiterFeesUgnot))
	b.WriteString(ufmt.Sprintf("| Quests (Total / Open / Active / Completed / Cancelled / Expired) | %d / %d / %d / %d / %d / %d |\n\n",
		quests.Size(), openQuestCount, activeQuestCount, completedQuestCount, cancelledQuestCount, expiredQuestCount))

	b.WriteString("## Enforced Gno Interrealm v2 Security Guarantees\n\n")
	b.WriteString("1. **Live Realm Capability Guard:** Every mutating entrypoint checks `cur.IsCurrent()` before reading authority or moving coins.\n")
	b.WriteString("2. **Confused-Deputy Deposit Guard:** `CreateQuest` and `TopUpQuest` require `cur.Previous().IsUserCall()` before reading `unsafe.OriginSend()` and accept strictly `ugnot`.\n")
	b.WriteString("3. **Checks-Effects-Interactions (CEI):** All milestone statuses, escrow balances, and reputation entries finalize before `BankerTypeRealmSend.SendCoins`.\n")
	b.WriteString("4. **Exact Conservation Math:** Integer BPS splitting & pro-rata co-sponsor refunds preserve every single `1 ugnot` with zero rounding loss and zero int64 overflow.\n")
	b.WriteString("5. **Dual-Sided Liveness:** Builders are protected from patron ghosting via `ClaimTimeoutPayout`; patrons & co-sponsors are protected from abandonment via `ReclaimExpiredQuest`.\n")
	b.WriteString("6. **Sanitized Output:** All dynamic text passes `p/nt/markdown/sanitize/v0` + XML escaping; deliverable URLs allow strictly `https://` and `ipfs://`.\n")

	res.Write(b.String())
}

func renderNotFound(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# 404 — HearthEscrow Route Not Found\n\n")
	b.WriteString(renderNav(""))
	b.WriteString("Requested path " + escrowkit.SafeCode(req.Path) + " does not match any HearthEscrow route.\n\n")
	b.WriteString("Return to the [Tavern Hall](" + RealmURLPath + ").\n")
	res.Write(b.String())
}
