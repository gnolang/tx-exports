package mandate

import (
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/realmpath/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-terrakin009/policy"
)

// Render serves the multi-route native gnoweb UI for Mandate.
// Routes:
//   - ""              -> Protocol overview & vaults index
//   - "vault/<id>"    -> Vault detail, agent mandates, budget bars & owner actions
//   - "queue/<id>"    -> Human-in-the-loop escalation approval queue
//   - "audit/<id>"    -> Filterable immutable audit log (?outcome=...&agent=...)
//   - "docs"          -> Cross-realm integration & security architecture
func Render(path string) string {
	req := realmpath.Parse(path)
	part0 := req.PathPart(0)
	part1 := req.PathPart(1)

	switch part0 {
	case "", "overview":
		return renderOverview()
	case "vault":
		return renderVault(part1)
	case "queue":
		return renderQueue(part1)
	case "audit":
		return renderAudit(part1, req.Query.Get("outcome"), req.Query.Get("agent"))
	case "docs":
		return renderDocs()
	default:
		return renderNotFound(path)
	}
}

func renderHeader(active string, vaultID string) string {
	rlmPath := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())
	demoPath := rlmPath + "_demo"
	var nav []string
	nav = append(nav, md.Link("Overview", rlmPath))
	if vaultID != "" {
		nav = append(nav,
			md.Link("Vault "+vaultID, rlmPath+":vault/"+vaultID),
			md.Link("Escalation Queue", rlmPath+":queue/"+vaultID),
			md.Link("Audit Ledger", rlmPath+":audit/"+vaultID),
		)
	}
	nav = append(nav,
		md.Link("Cross-Realm Bounty Demo", demoPath),
		md.Link("Integration Docs", rlmPath+":docs"),
	)

	var sb strings.Builder
	sb.WriteString(md.H1("Mandate — Agent Policy & Custody Protocol"))
	sb.WriteString("Deterministic spending caps, rolling block-window budgets, human escalation queues, and 1-tx kill switches for autonomous agents.\n\n")
	sb.WriteString(strings.Join(nav, " | "))
	sb.WriteString("\n\n")
	sb.WriteString(md.HorizontalRule())
	return sb.String()
}

func renderOverview() string {
	bnk := banker.NewReadonlyBanker()
	realmBal := bnk.GetCoin(unsafe.CurrentRealm().Address(), "ugnot")
	rlmPath := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())

	var sb strings.Builder
	sb.WriteString(renderHeader("overview", ""))

	sb.WriteString(md.H2("Protocol Snapshot"))
	sb.WriteString(md.BulletList([]string{
		ufmt.Sprintf("**Block Height:** `%d`", runtime.ChainHeight()),
		ufmt.Sprintf("**Total Custody Balance:** `%s` (`%d ugnot`)", policy.FormatUGNOT(realmBal), realmBal),
		ufmt.Sprintf("**Active Vaults:** `%d`", vaults.Size()),
		ufmt.Sprintf("**Audit Receipts Recorded:** `%d`", totalAuditCount),
		ufmt.Sprintf("**Escalations Triggered:** `%d`", totalEscalations),
		ufmt.Sprintf("**Emergency Freeze Events:** `%d`", totalFrozenEvents),
	}))
	sb.WriteString("\n")

	createURL := txlink.NewLink("CreateVault").AddArgs("label", "Operations Treasury").SetSend("5000000ugnot").URL()
	sb.WriteString(md.Paragraph(md.Link("+ Create Funded Vault (5 GNOT)", createURL) + " · " + md.Link("Try Cross-Realm Bounty Demo", rlmPath+"_demo") + " · " + md.Link("Read Integration Docs", rlmPath+":docs")))

	sb.WriteString(md.H2("Custody Vaults"))
	if len(vaultOrder) == 0 {
		sb.WriteString(md.Blockquote("No vaults created yet. Use CreateVault above or via gnokey to initialize your first agent treasury."))
		return sb.String()
	}

	sb.WriteString("| Vault | Status | Balance | Spent | Agents | Pending | Inspect |\n")
	sb.WriteString("|---|---|---|---|---|---|---|\n")
	for _, vid := range vaultOrder {
		raw := vaults.Get(vid)
		if raw == nil {
			continue
		}
		v := raw.(*Vault)
		status := "`ACTIVE`"
		if v.Frozen {
			status = "`FROZEN`"
		}
		inspectLink := md.Link("Vault", rlmPath+":vault/"+v.ID) + " · " +
			md.Link("Queue ("+strconv.FormatInt(v.PendingCount, 10)+")", rlmPath+":queue/"+v.ID) + " · " +
			md.Link("Audit", rlmPath+":audit/"+v.ID)

		sb.WriteString(ufmt.Sprintf(
			"| `%s` %s | %s | `%s` | `%s` | `%d` | `%d` | %s |\n",
			v.ID, safeMD(v.Label), status, policy.FormatUGNOT(v.Balance), policy.FormatUGNOT(v.TotalSpent),
			v.Mandates.Size(), v.PendingCount, inspectLink,
		))
	}
	return sb.String()
}

func renderVault(vaultID string) string {
	if vaultID == "" {
		return renderOverview()
	}
	raw := vaults.Get(vaultID)
	if raw == nil {
		return renderNotFound("vault/" + vaultID)
	}
	v := raw.(*Vault)
	h := runtime.ChainHeight()
	rlmPath := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())

	var sb strings.Builder
	sb.WriteString(renderHeader("vault", v.ID))

	statusBadge := "ACTIVE"
	if v.Frozen {
		statusBadge = "FROZEN — ALL AGENT SPENDS BLOCKED"
	}

	guardianDisplay := "Not set (owner-only freeze)"
	if v.Guardian != "" {
		guardianDisplay = "`" + v.Guardian.String() + "` (freeze-only watchtower)"
	}
	ttlDisplay := "No expiry"
	if v.EscalationTTLBlocks > 0 {
		ttlDisplay = ufmt.Sprintf("%d blocks", v.EscalationTTLBlocks)
	}

	sb.WriteString(md.H2(ufmt.Sprintf("Vault `%s` — %s", v.ID, safeMD(v.Label))))
	sb.WriteString(md.BulletList([]string{
		ufmt.Sprintf("**Status:** `%s`", statusBadge),
		ufmt.Sprintf("**Owner:** `%s`", v.Owner.String()),
		ufmt.Sprintf("**Watchtower Guardian:** %s", guardianDisplay),
		ufmt.Sprintf("**Available Balance:** `%s` (`%d ugnot`)", policy.FormatUGNOT(v.Balance), v.Balance),
		ufmt.Sprintf("**Total Deposited:** `%s`", policy.FormatUGNOT(v.TotalDeposited)),
		ufmt.Sprintf("**Total Executed Spend:** `%s`", policy.FormatUGNOT(v.TotalSpent)),
		ufmt.Sprintf("**Pending Escalations:** `%d / %d` (TTL: `%s`) — %s", v.PendingCount, MaxPendingEscalations, ttlDisplay, md.Link("Open Queue", rlmPath+":queue/"+v.ID)),
	}))
	sb.WriteString("\n")

	// Owner control bar via txlink
	depositURL := txlink.NewLink("Deposit").AddArgs("vaultID", v.ID).SetSend("1000000ugnot").URL()
	issueURL := txlink.NewLink("IssueMandate").AddArgs("vaultID", v.ID).URL()
	guardianURL := txlink.NewLink("SetGuardian").AddArgs("vaultID", v.ID).URL()
	withdrawURL := txlink.NewLink("Withdraw").AddArgs("vaultID", v.ID).URL()
	var toggleURL, toggleLabel string
	if v.Frozen {
		toggleURL = txlink.NewLink("UnfreezeVault").AddArgs("vaultID", v.ID).URL()
		toggleLabel = "Unfreeze Vault"
	} else {
		toggleURL = txlink.NewLink("EmergencyFreeze").AddArgs("vaultID", v.ID).URL()
		toggleLabel = "Emergency Freeze (1-Tx Kill Switch)"
	}

	sb.WriteString(md.H3("Owner Controls"))
	sb.WriteString(md.BulletList([]string{
		md.Link("Deposit +1 GNOT", depositURL),
		md.Link("Issue / Update Agent Mandate", issueURL),
		md.Link("Set / Clear Watchtower Guardian", guardianURL),
		md.Link("Withdraw Funds", withdrawURL),
		md.Link(toggleLabel, toggleURL),
	}))
	sb.WriteString("\n")

	sb.WriteString(md.H3("Active Agent Mandates"))
	if v.Mandates.Size() == 0 {
		sb.WriteString(md.Blockquote("No agent mandates issued yet for this vault."))
	} else {
		v.Mandates.Iterate("", "", func(_ string, val any) bool {
			m := val.(*AgentMandate)
			mStatus := "ACTIVE"
			if v.Frozen {
				mStatus = "PAUSED (VAULT FROZEN)"
			}
			if m.Revoked {
				mStatus = "REVOKED"
			} else if m.Policy.ExpiryHeight > 0 && h > m.Policy.ExpiryHeight {
				mStatus = "EXPIRED"
			}

			used, _ := m.Tracker.SpentInWindow(h, m.Policy.WindowBlocks)
			bar := renderBar(used, m.Policy.WindowBudget, 18)

			sb.WriteString(md.H4(ufmt.Sprintf("%s (`%s`) — `%s`", safeMD(m.Label), shortAddr(m.Agent), mStatus)))
			sb.WriteString(md.BulletList([]string{
				ufmt.Sprintf("**Agent Address:** `%s`", m.Agent.String()),
				ufmt.Sprintf("**Auto-Approve Cap:** `%s` / tx · **Hard Cap:** `%s` / tx", policy.FormatUGNOT(m.Policy.AutoApproveMax), policy.FormatUGNOT(m.Policy.HardCapMax)),
				ufmt.Sprintf("**Rolling Window:** `%s` used of `%s` over `%d` blocks — `%s`", policy.FormatUGNOT(used), policy.FormatUGNOT(m.Policy.WindowBudget), m.Policy.WindowBlocks, bar),
				ufmt.Sprintf("**Allowed Actions:** `%s`", formatListOrAny(m.Policy.AllowedActions)),
				ufmt.Sprintf("**Allowed Recipients:** `%s` (Escalate new: `%t`)", formatAddrsOrAny(m.Policy.AllowedRecipients), m.Policy.EscalateNewRecipient),
				ufmt.Sprintf("**Lifetime Executed:** `%s` across `%d` txs", policy.FormatUGNOT(m.TotalExecuted), m.TxCount),
			}))

			if !m.Revoked {
				revURL := txlink.NewLink("RevokeMandate").AddArgs("vaultID", v.ID, "agent", m.Agent.String()).URL()
				sb.WriteString(md.Paragraph(md.Link("Revoke This Agent Mandate", revURL)))
			}
			sb.WriteString("\n")
			return false
		})
	}

	sb.WriteString(md.H3("Latest Audit Events"))
	sb.WriteString(renderAuditTable(v, "", "", 8))
	sb.WriteString("\n" + md.Link("View Full Filterable Audit Ledger", rlmPath+":audit/"+v.ID) + "\n")
	return sb.String()
}

func renderQueue(vaultID string) string {
	if vaultID == "" {
		return renderOverview()
	}
	raw := vaults.Get(vaultID)
	if raw == nil {
		return renderNotFound("queue/" + vaultID)
	}
	v := raw.(*Vault)

	var sb strings.Builder
	sb.WriteString(renderHeader("queue", v.ID))
	sb.WriteString(md.H2(ufmt.Sprintf("Escalation Queue — Vault `%s`", v.ID)))

	if v.Frozen {
		sb.WriteString(md.Blockquote("**Vault is FROZEN.** Pending approvals cannot execute until the owner runs UnfreezeVault."))
	}

	var pending []*Escalation
	var resolved []*Escalation
	v.Escalations.ReverseIterate("", "", func(_ string, val any) bool {
		e := val.(*Escalation)
		if e.Status == StatusPending {
			pending = append(pending, e)
		} else if len(resolved) < 50 {
			resolved = append(resolved, e)
		} else if int64(len(pending)) >= v.PendingCount {
			return true
		}
		return false
	})

	sb.WriteString(md.H3(ufmt.Sprintf("Pending Review (%d / %d max)", len(pending), MaxPendingEscalations)))
	h := runtime.ChainHeight()
	if len(pending) == 0 {
		sb.WriteString(md.Blockquote("No pending escalations."))
	} else {
		sb.WriteString("| ID | Agent | Recipient | Amount | Tag | Reason | Expires | Source | Actions |\n")
		sb.WriteString("|---|---|---|---|---|---|---|---|---|\n")
		for _, e := range pending {
			appURL := txlink.NewLink("ApproveEscalation").AddArgs("vaultID", v.ID, "escID", e.ID).URL()
			rejURL := txlink.NewLink("RejectEscalation").AddArgs("vaultID", v.ID, "escID", e.ID, "note", "declined by owner").URL()
			canURL := txlink.NewLink("CancelEscalation").AddArgs("vaultID", v.ID, "escID", e.ID).URL()
			src := "Direct"
			if e.CallerRealm != "" {
				src = "`" + e.CallerRealm + "`"
			}
			expStr := "None"
			actions := md.Link("Approve", appURL) + " / " + md.Link("Reject", rejURL) + " / " + md.Link("Cancel", canURL)
			if e.ExpiresHeight > 0 {
				if h > e.ExpiresHeight {
					expStr = ufmt.Sprintf("`#%d` (EXPIRED)", e.ExpiresHeight)
					pruneURL := txlink.NewLink("PruneExpiredEscalation").AddArgs("vaultID", v.ID, "escID", e.ID).URL()
					actions = md.Link("Prune Expired", pruneURL)
				} else {
					expStr = ufmt.Sprintf("`#%d`", e.ExpiresHeight)
				}
			}
			sb.WriteString(ufmt.Sprintf(
				"| `%s` | `%s` | `%s` | `%s` | `%s` | `%s` | %s | %s | %s |\n",
				e.ID, shortAddr(e.Agent), shortAddr(e.Recipient), policy.FormatUGNOT(e.Amount),
				safeMD(e.ActionTag), e.ReasonCode, expStr, src, actions,
			))
		}
	}
	sb.WriteString("\n")

	sb.WriteString(md.H3(ufmt.Sprintf("Resolved Escalations (%d)", len(resolved))))
	if len(resolved) == 0 {
		sb.WriteString("None yet.\n")
	} else {
		sb.WriteString("| ID | Status | Agent | Recipient | Amount | Height | Note |\n")
		sb.WriteString("|---|---|---|---|---|---|---|\n")
		for _, e := range resolved {
			sb.WriteString(ufmt.Sprintf(
				"| `%s` | `%s` | `%s` | `%s` | `%s` | `%d` | %s |\n",
				e.ID, e.Status, shortAddr(e.Agent), shortAddr(e.Recipient),
				policy.FormatUGNOT(e.Amount), e.ResolvedHeight, safeMD(e.ResolutionNote),
			))
		}
	}
	return sb.String()
}

func renderAudit(vaultID, outcomeFilter, agentFilter string) string {
	if vaultID == "" {
		return renderOverview()
	}
	raw := vaults.Get(vaultID)
	if raw == nil {
		return renderNotFound("audit/" + vaultID)
	}
	v := raw.(*Vault)
	rlmPath := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())

	var sb strings.Builder
	sb.WriteString(renderHeader("audit", v.ID))
	sb.WriteString(md.H2(ufmt.Sprintf("Immutable Audit Ledger — Vault `%s`", v.ID)))

	filters := []string{
		md.Link("All", rlmPath+":audit/"+v.ID),
		md.Link("ALLOW_INSTANT", rlmPath+":audit/"+v.ID+"?outcome=ALLOW_INSTANT"),
		md.Link("ESCALATE_PENDING", rlmPath+":audit/"+v.ID+"?outcome=ESCALATE_PENDING"),
		md.Link("DENY", rlmPath+":audit/"+v.ID+"?outcome=DENY"),
		md.Link("APPROVED_EXECUTED", rlmPath+":audit/"+v.ID+"?outcome=APPROVED_EXECUTED"),
	}
	sb.WriteString("**Filter:** " + strings.Join(filters, " · ") + "\n\n")
	if outcomeFilter != "" || agentFilter != "" {
		sb.WriteString(ufmt.Sprintf("Active filter: `outcome=%s` `agent=%s`\n\n", safeMD(outcomeFilter), safeMD(agentFilter)))
	}

	sb.WriteString(renderAuditTable(v, outcomeFilter, agentFilter, 100))
	return sb.String()
}

func renderAuditTable(v *Vault, outcomeFilter, agentFilter string, limit int) string {
	if v.AuditLog.Size() == 0 {
		return "_No audit receipts yet._\n"
	}
	var rows []string
	v.AuditLog.ReverseIterate("", "", func(_ string, val any) bool {
		if len(rows) >= limit {
			return true
		}
		a := val.(*AuditReceipt)
		if outcomeFilter != "" && a.Outcome != outcomeFilter {
			return false
		}
		if agentFilter != "" && a.Actor.String() != agentFilter {
			return false
		}
		src := "direct"
		if a.CallerRealm != "" {
			src = a.CallerRealm
		}
		rows = append(rows, ufmt.Sprintf(
			"| `%s` | `%d` | `%s` | `%s` | `%s` | `%s` | `%s` | `%s` | %s |",
			a.ID, a.Height, a.Outcome, a.ReasonCode, shortAddr(a.Actor),
			shortAddr(a.Recipient), policy.FormatUGNOT(a.Amount), safeMD(a.ActionTag), safeMD(src+" — "+a.Memo),
		))
		return false
	})
	if len(rows) == 0 {
		return "_No matching audit entries._\n"
	}
	header := "| Receipt | Block | Outcome | Reason | Actor | Recipient | Amount | Tag | Context |\n|---|---|---|---|---|---|---|---|---|\n"
	return header + strings.Join(rows, "\n") + "\n"
}

func renderDocs() string {
	var sb strings.Builder
	sb.WriteString(renderHeader("docs", ""))
	sb.WriteString(md.H2("Cross-Realm Integration (3 Lines of Go)"))
	sb.WriteString("Any Gno realm can enforce an agent's Mandate spending policy before executing state changes or payouts:\n\n")
	sb.WriteString(md.LanguageCodeBlock("go", `import "gno.land/r/nym-terrakin009/mandate"

allowed, outcome, detail := mandate.AuthorizeAction(
    cross(cur), vaultID, agent, recipient, amount, "bounty_payout", "bounty:"+id,
)
if !allowed {
    panic("mandate blocked: " + outcome + " (" + detail + ")")
}`))
	sb.WriteString("\n")
	sb.WriteString(md.H2("Agent Pre-Flight Dry Run (Zero Gas)"))
	sb.WriteString("Agents (including `gnomcp` tool runners) should query `SimulateSpend` via `vm/qeval` before broadcasting a transaction:\n\n")
	sb.WriteString(md.LanguageCodeBlock("text", `abci_query path="vm/qeval" data="gno.land/r/nym-terrakin009/mandate.SimulateSpend(\"v1\",\"g1agent...\",\"g1dest...\",250000,\"ops_spend\")"`))
	sb.WriteString("\n")
	sb.WriteString(md.H2("Security Invariants"))
	sb.WriteString(md.BulletList([]string{
		"**No Phantom Funding:** `CreateVault` and `Deposit` require `cur.Previous().IsUserCall()` before reading `unsafe.OriginSend()`.",
		"**No Caller Spoofing:** `ExecuteSpend` derives the agent strictly from `cur.Previous().Address()`; `AuthorizeAction` verifies `agent == unsafe.OriginCaller()` or `caller.Address()`.",
		"**Least-Privilege Watchtower Guardian:** An optional `Guardian` address may trigger `EmergencyFreeze` in 1 tx, but can never withdraw funds, unfreeze, approve escalations, or modify policies.",
		"**Bounded Escalation Queue & TTL:** Active pending escalations are capped at `25` per vault (`DENY:QUEUE_FULL`) and expire after `EscalationTTLBlocks` (default `17280`), with permissionless `PruneExpiredEscalation` and agent/owner `CancelEscalation`.",
		"**Tracker Preservation:** Updating a mandate via `IssueMandate` preserves the agent's `WindowTracker` so rolling spend cannot be reset.",
		"**Checks-Effects-Interactions:** Vault balances and window trackers mutate before `banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(...)`.",
		"**Owner Custody Escape Hatch:** `Withdraw` stays enabled even while a vault is frozen so owners can always recover funds.",
	}))
	return sb.String()
}

func renderNotFound(path string) string {
	var sb strings.Builder
	sb.WriteString(renderHeader("", ""))
	sb.WriteString(md.H2("Route Not Found"))
	sb.WriteString(ufmt.Sprintf("Path `%s` does not match an active Mandate route or vault ID.\n", safeMD(path)))
	return sb.String()
}

func renderBar(used, total int64, width int) string {
	if total <= 0 {
		return "[no rolling cap]"
	}
	if used < 0 {
		used = 0
	}
	filled := int((used * int64(width)) / total)
	if filled > width {
		filled = width
	}
	pct := (used * 100) / total
	if pct > 100 {
		pct = 100
	}
	var sb strings.Builder
	sb.WriteByte('[')
	for i := 0; i < width; i++ {
		if i < filled {
			sb.WriteRune('█')
		} else {
			sb.WriteRune('░')
		}
	}
	sb.WriteString("] ")
	sb.WriteString(strconv.FormatInt(pct, 10))
	sb.WriteByte('%')
	return sb.String()
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func formatListOrAny(items []string) string {
	if len(items) == 0 {
		return "* (any)"
	}
	return strings.Join(items, ", ")
}

func formatAddrsOrAny(items []address) string {
	if len(items) == 0 {
		return "* (any)"
	}
	out := make([]string, len(items))
	for i, a := range items {
		out[i] = shortAddr(a)
	}
	return strings.Join(out, ", ")
}

func safeMD(s string) string {
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return s
}
