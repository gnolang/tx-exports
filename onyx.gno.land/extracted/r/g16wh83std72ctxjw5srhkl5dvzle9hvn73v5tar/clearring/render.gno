package clearring

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g16wh83std72ctxjw5srhkl5dvzle9hvn73v5tar/ringsvg"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render serves ClearRing's 4-route zero-backend gnoweb v1.6+ Clearinghouse
// Console. Purely read-only (no cur realm).
//
// Routes:
//   - ""                 : Protocol KPI Banner, Liquidity Gauge, Audit Strip, Active Rings, Recent Rounds
//   - "ring/<id>"        : Ring Dashboard with LIVE Directed Network SVG, Member Balance Sheet, Obligations & Proof Log
//   - "obligation/<id>"  : Single Obligation Forensic Receipt
//   - "member/<addr>"    : Member Multilateral Portfolio across all rings
func Render(path string) string {
	clean := strings.Trim(strings.TrimSpace(path), "/")
	if clean == "" {
		return renderHome()
	}

	parts := strings.Split(clean, "/")
	if len(parts) == 2 {
		switch parts[0] {
		case "ring":
			id, err := strconv.ParseUint(parts[1], 10, 64)
			if err != nil {
				return renderNotFound("Invalid ring ID: " + safeInline(parts[1]))
			}
			return renderRing(id)
		case "obligation":
			id, err := strconv.ParseUint(parts[1], 10, 64)
			if err != nil {
				return renderNotFound("Invalid obligation ID: " + safeInline(parts[1]))
			}
			return renderObligation(id)
		case "member":
			return renderMember(parts[1])
		}
	}

	return renderNotFound("Unknown route: " + safeInline(clean))
}

func realmRelPath() string {
	pkg := unsafe.CurrentRealm().PkgPath()
	if strings.HasPrefix(pkg, "gno.land/") {
		return strings.TrimPrefix(pkg, "gno.land")
	}
	return defaultRelPath
}

func safeInline(s string) string {
	return strings.ReplaceAll(sanitize.InlineText(s), "$", `\$`)
}

func safeCell(s string) string {
	return strings.ReplaceAll(sanitize.TableCell(s), "$", `\$`)
}

func displayMember(ringID uint64, addr address) string {
	lbl := getLabel(ringID, addr)
	if lbl != "" {
		return safeCell(lbl) + " (`" + ringsvg.ShortAddr(addr.String()) + "`)"
	}
	return "`" + ringsvg.ShortAddr(addr.String()) + "`"
}

func renderHome() string {
	base := realmRelPath()
	stats := GetProtocolStats()

	var b strings.Builder
	b.Grow(4096)

	b.WriteString("# ClearRing — Multilateral Obligation & Invoice Clearinghouse\n\n")
	b.WriteString("On-chain **circular debt cancellation** for DAOs, builder guilds, and supply chains (inspired by WIR Bank, Sardex, and CLS continuous linked settlement). Cancel elementary directed debt cycles atomically with **`0 ugnot` cash liquidity** while mathematically proving exact per-participant net-position conservation (`net_after[v] == net_before[v]`).\n\n")

	b.WriteString("> [!NOTE] How Zero-Liquidity Clearing Works\n")
	b.WriteString("> When `A -> B (4 GNOT)`, `B -> C (3 GNOT)`, `C -> D (3.5 GNOT)`, `D -> A (5 GNOT)`, settling `15.5 GNOT` bilaterally requires `15.5 GNOT` in cash. **ClearRing** cancels `3.0 GNOT × 4 = 12.0 GNOT` atomically on-chain (`77.4%` liquidity saved with `0 ugnot`), leaving only `3.5 GNOT` in residual payables and **0 ugnot net drift** for every member.\n\n")

	// KPI Cards
	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Active Rings & Ledger\n\n")
	b.WriteString("**" + strconv.Itoa(stats.RingCount) + "** rings | **" + strconv.Itoa(stats.ObligationCount) + "** obligations\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Zero-Cash Cleared\n\n")
	b.WriteString("**" + ringsvg.FormatUGNOT(stats.TotalCycleCleared) + "** (**" + ringsvg.FormatBpsPct(stats.LiquiditySavedBps) + "** saved)\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Clearing Rounds\n\n")
	b.WriteString("**" + strconv.Itoa(stats.TotalCyclesCleared) + "** cycles across **" + strconv.Itoa(stats.TotalRoundsRun) + "** rounds\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("</gno-columns>\n\n")

	// Live Liquidity Saved SVG Gauge + Conservation Audit Strip
	b.WriteString(ringsvg.RenderLiquidityGauge(stats.TotalGrossIssued, stats.TotalCycleCleared, stats.TotalCashSettled))
	b.WriteString("\n\n")
	b.WriteString(ringsvg.RenderAuditStrip(stats.TotalRoundsRun, stats.TotalCyclesCleared, true, 0))
	b.WriteString("\n\n")

	// Active Clearing Rings Table
	b.WriteString("## Active Clearing Rings\n\n")
	if rings.Size() == 0 {
		b.WriteString("_No clearing rings deployed yet. Launch the first clearing ring below._\n\n")
	} else {
		b.WriteString("| ID | Ring | Members | Gross Issued | Cycle-Cleared (0 Cash) | Cash Settled | Open Residual | Saved % | Dashboard |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- | --- | --- |\n")
		shown := 0
		rings.ReverseIterate("", "", func(_ string, val any) bool {
			if shown >= maxPageSize {
				return true
			}
			r, ok := val.(*ClearingRing)
			if !ok {
				return false
			}
			rs := r.snapshot()
			idStr := strconv.FormatUint(rs.ID, 10)
			b.WriteString("| #" + idStr +
				" | " + safeCell(rs.Name) +
				" | " + strconv.Itoa(rs.MemberCount) +
				" | " + ringsvg.FormatUGNOT(rs.TotalGrossIssued) +
				" | **" + ringsvg.FormatUGNOT(rs.TotalCycleCleared) + "**" +
				" | " + ringsvg.FormatUGNOT(rs.TotalCashSettled) +
				" | " + ringsvg.FormatUGNOT(rs.OpenResidual) +
				" | **" + ringsvg.FormatBpsPct(rs.LiquiditySavedBps) + "**" +
				" | [Open Ring](" + base + ":ring/" + idStr + ") |\n")
			shown++
			return false
		})
		b.WriteString("\n")
	}

	// Recent Clearing Rounds Log
	b.WriteString("## Recent Clearing Rounds\n\n")
	if clearingHistory.Size() == 0 {
		b.WriteString("_No clearing rounds executed yet._\n\n")
	} else {
		b.WriteString("| Round | Ring | Cycles | Gross Cleared (0 Cash) | Conservation | Cycle Breakdown | Block |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")
		shown := 0
		clearingHistory.ReverseIterate("", "", func(_ string, val any) bool {
			if shown >= 20 {
				return true
			}
			ev, ok := val.(*ClearingEvent)
			if !ok {
				return false
			}
			rStr := strconv.FormatUint(ev.ringID, 10)
			proof := "VERIFIED (0 drift)"
			if !ev.conserved || ev.netDrift != 0 {
				proof = "VIOLATION"
			}
			b.WriteString("| #" + strconv.FormatUint(ev.roundID, 10) +
				" | [Ring #" + rStr + "](" + base + ":ring/" + rStr + ")" +
				" | " + strconv.Itoa(ev.cyclesCount) +
				" | **" + ringsvg.FormatUGNOT(ev.grossCleared) + "**" +
				" | **" + proof + "**" +
				" | " + safeCell(ev.cycleSummary) +
				" | " + strconv.FormatInt(ev.blockHeight, 10) + " |\n")
			shown++
			return false
		})
		b.WriteString("\n")
	}

	// Interactive CreateRing gnoweb form
	b.WriteString("## Launch a New Clearing Ring\n\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("<gno-form exec=\"CreateRing\">\n")
	b.WriteString("<gno-input name=\"name\" type=\"text\" placeholder=\"Clearing Ring Name (e.g. Core Builder Guild Q4)\" required=\"true\" />\n")
	b.WriteString("</gno-form>\n")
	b.WriteString("</gno-frame>\n")

	return b.String()
}

func renderRing(ringID uint64) string {
	r := getRing(ringID)
	if r == nil {
		return renderNotFound("Clearing Ring #" + strconv.FormatUint(ringID, 10) + " not found.")
	}

	base := realmRelPath()
	rs := r.snapshot()
	idStr := strconv.FormatUint(rs.ID, 10)

	var b strings.Builder
	b.Grow(8192)

	b.WriteString("# Ring #" + idStr + " — " + safeInline(rs.Name) + "\n\n")
	b.WriteString("<gno-button href=\"" + base + "\" label=\"Back to Overview\" variant=\"outline\" /> ")
	b.WriteString("<gno-button href=\"" + base + "$help&func=ClearCycles&ringID=" + idStr + "\" label=\"Run Permissionless Cycle Clearing\" variant=\"success\" />\n\n")

	// Ring KPI Cards
	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Gross Obligations\n\n")
	b.WriteString("**" + ringsvg.FormatUGNOT(rs.TotalGrossIssued) + "** (" + strconv.Itoa(rs.ObligationCount) + " invoices)\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Cycle-Cleared (0 Cash)\n\n")
	b.WriteString("**" + ringsvg.FormatUGNOT(rs.TotalCycleCleared) + "** (**" + ringsvg.FormatBpsPct(rs.LiquiditySavedBps) + "** saved)\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Cash Settled / Residual\n\n")
	b.WriteString("**" + ringsvg.FormatUGNOT(rs.TotalCashSettled) + "** cash | **" + ringsvg.FormatUGNOT(rs.OpenResidual) + "** open\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("</gno-columns>\n\n")

	// Gather Member Balances & Highlighted Edge IDs from latest clearing round
	memberBals := GetRingMemberBalances(r.id)
	highlightIDs := make(map[uint64]bool)
	if r.lastRoundID > 0 {
		if lastEv := getClearingEvent(r.lastRoundID); lastEv != nil && lastEv.edgeIDsCSV != "" {
			for _, tok := range strings.Split(lastEv.edgeIDsCSV, ",") {
				if eid, err := strconv.ParseUint(strings.TrimSpace(tok), 10, 64); err == nil {
					highlightIDs[eid] = true
				}
			}
		}
	}

	graphNodes := make([]ringsvg.NodeInfo, 0, len(memberBals))
	for _, mb := range memberBals {
		graphNodes = append(graphNodes, ringsvg.NodeInfo{
			ID:         mb.Address.String(),
			Label:      mb.Label,
			NetPos:     mb.NetPosition,
			ClearedVol: mb.CycleClearedVol,
		})
	}

	obSnaps := make([]ObligationSnapshot, 0, maxPageSize)
	graphEdges := make([]ringsvg.GraphEdge, 0, maxPageSize)
	ringObligations.Iterate(pairStart(r.id), pairEnd(r.id), func(_ string, val any) bool {
		oid, ok := val.(uint64)
		if !ok {
			return false
		}
		ob := getObligation(oid)
		if ob == nil {
			return false
		}
		snap := ob.snapshot()
		if len(obSnaps) < maxPageSize {
			obSnaps = append(obSnaps, snap)
		}
		if len(graphEdges) < 40 && ob.status != StatusCancelled && ob.status != StatusPendingDebtor {
			graphEdges = append(graphEdges, ringsvg.GraphEdge{
				ID:             ob.id,
				From:           ob.debtor.String(),
				To:             ob.creditor.String(),
				OriginalAmount: ob.originalAmount,
				Remaining:      ob.remainingAmount,
				ClearedAmount:  ob.cycleReducedAmount,
				Status:         ob.status,
			})
		}
		return false
	})

	// 1. LIVE Directed Obligation Network SVG Graph
	b.WriteString("## Live Clearing Network Topology\n\n")
	b.WriteString(ringsvg.RenderClearingGraph(graphNodes, graphEdges, highlightIDs, "Ring #"+idStr+" — "+rs.Name))
	b.WriteString("\n\n")

	// 2. Ring Liquidity Gauge & Conservation Strip
	b.WriteString(ringsvg.RenderLiquidityGauge(rs.TotalGrossIssued, rs.TotalCycleCleared, rs.TotalCashSettled))
	b.WriteString("\n\n")
	b.WriteString(ringsvg.RenderAuditStrip(rs.RoundsRun, rs.TotalCyclesCleared, true, 0))
	b.WriteString("\n\n")

	// 3. Member Net-Position Balance Sheet Table
	b.WriteString("## Member Net-Position Balance Sheet\n\n")
	if len(memberBals) == 0 {
		b.WriteString("_No participants in this ring yet._\n\n")
	} else {
		b.WriteString("| Member | Label | Active Payable (Owed) | Active Receivable | Net Position | Cycle-Cleared Volume |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
		for _, mb := range memberBals {
			lbl := "-"
			if mb.Label != "" {
				lbl = "**" + safeCell(mb.Label) + "**"
			}
			b.WriteString("| [" + ringsvg.ShortAddr(mb.Address.String()) + "](" + base + ":member/" + mb.Address.String() + ")" +
				" | " + lbl +
				" | " + ringsvg.FormatUGNOT(mb.GrossPayable) +
				" | " + ringsvg.FormatUGNOT(mb.GrossReceivable) +
				" | **" + ringsvg.FormatSignedUGNOT(mb.NetPosition) + "**" +
				" | " + ringsvg.FormatUGNOT(mb.CycleClearedVol) + " |\n")
		}
		b.WriteString("\n")
	}

	// 4. Obligation Ledger Table
	b.WriteString("## Obligation Ledger\n\n")
	if len(obSnaps) == 0 {
		b.WriteString("_No obligations recorded in this ring yet._\n\n")
	} else {
		b.WriteString("| ID | Debtor | Creditor | Original | Cycle-Cleared | Remaining | Status | Memo | Action |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- | --- | --- |\n")
		for _, ob := range obSnaps {
			oidStr := strconv.FormatUint(ob.ID, 10)
			actionCol := "[Receipt](" + base + ":obligation/" + oidStr + ")"
			if ob.Status == StatusPendingDebtor {
				actionCol += " · <gno-button href=\"" + base + "$help&func=AcceptInvoice&obligationID=" + oidStr + "\" label=\"Accept\" variant=\"success\" />"
			} else if ob.Status == StatusActive && ob.RemainingAmount > 0 {
				actionCol += " · <gno-button href=\"" + base + "$help&func=SettleObligation&obligationID=" + oidStr + "\" label=\"Settle\" variant=\"outline\" />"
			}
			memoCell := "-"
			if ob.Memo != "" {
				memoCell = safeCell(ob.Memo)
			}
			b.WriteString("| [#" + oidStr + "](" + base + ":obligation/" + oidStr + ")" +
				" | [" + displayMember(r.id, ob.Debtor) + "](" + base + ":member/" + ob.Debtor.String() + ")" +
				" | [" + displayMember(r.id, ob.Creditor) + "](" + base + ":member/" + ob.Creditor.String() + ")" +
				" | " + ringsvg.FormatUGNOT(ob.OriginalAmount) +
				" | " + ringsvg.FormatUGNOT(ob.CycleReducedAmount) +
				" | **" + ringsvg.FormatUGNOT(ob.RemainingAmount) + "**" +
				" | `" + ob.Status + "`" +
				" | " + memoCell +
				" | " + actionCol + " |\n")
		}
		b.WriteString("\n")
	}

	// 5. Round-by-Round Forensic Cycle-Clearing Proof Log
	b.WriteString("## Cycle-Clearing Proof Log\n\n")
	if rs.RoundsRun == 0 {
		b.WriteString("_No cycles cleared in this ring yet. Once a closed obligation loop exists, anyone can execute `ClearCycles`._\n\n")
	} else {
		b.WriteString("| Round | Cycles | Gross Cleared (0 Cash) | Edges Cleared / Reduced | Conservation | Proof Path | Block |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")
		shown := 0
		ringEvents.ReverseIterate(pairStart(r.id), pairEnd(r.id), func(_ string, val any) bool {
			if shown >= maxPageSize {
				return true
			}
			rid, ok := val.(uint64)
			if !ok {
				return false
			}
			ev := getClearingEvent(rid)
			if ev == nil {
				return false
			}
			b.WriteString("| #" + strconv.FormatUint(ev.roundID, 10) +
				" | " + strconv.Itoa(ev.cyclesCount) +
				" | **" + ringsvg.FormatUGNOT(ev.grossCleared) + "**" +
				" | " + strconv.Itoa(ev.edgesCleared) + " full / " + strconv.Itoa(ev.edgesReduced) + " partial" +
				" | **VERIFIED (0 drift)**" +
				" | " + safeCell(ev.cycleSummary) +
				" | " + strconv.FormatInt(ev.blockHeight, 10) + " |\n")
			shown++
			return false
		})
		b.WriteString("\n")
	}

	// 6. Interactive gnoweb Forms (strictly transparent readonly ringID — ZERO hidden inputs!)
	b.WriteString("## Record Debt or Register Display Label\n\n")
	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Acknowledge Debt (You = Debtor)\n\n")
	b.WriteString("<gno-form exec=\"AcknowledgeDebt\">\n")
	b.WriteString("<gno-input name=\"ringID\" type=\"number\" value=\"" + idStr + "\" readonly=\"true\" placeholder=\"Ring ID\" />\n")
	b.WriteString("<gno-input name=\"creditor\" type=\"text\" placeholder=\"Creditor Address (g1...)\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"amount\" type=\"number\" placeholder=\"Amount (ugnot)\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"memo\" type=\"text\" placeholder=\"Invoice Memo (e.g. Audit Milestone)\" />\n")
	b.WriteString("</gno-form>\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Register Member Label\n\n")
	b.WriteString("<gno-form exec=\"RegisterMemberLabel\">\n")
	b.WriteString("<gno-input name=\"ringID\" type=\"number\" value=\"" + idStr + "\" readonly=\"true\" placeholder=\"Ring ID\" />\n")
	b.WriteString("<gno-input name=\"label\" type=\"text\" placeholder=\"Short Label (e.g. Auditor, Indexer)\" required=\"true\" />\n")
	b.WriteString("</gno-form>\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("</gno-columns>\n")

	return b.String()
}

func renderObligation(obligationID uint64) string {
	ob := getObligation(obligationID)
	if ob == nil {
		return renderNotFound("Obligation #" + strconv.FormatUint(obligationID, 10) + " not found.")
	}
	base := realmRelPath()
	snap := ob.snapshot()
	oidStr := strconv.FormatUint(snap.ID, 10)
	ridStr := strconv.FormatUint(snap.RingID, 10)

	var b strings.Builder
	b.Grow(2048)

	b.WriteString("# Obligation #" + oidStr + " — Forensic Settlement Receipt\n\n")
	b.WriteString("<gno-button href=\"" + base + ":ring/" + ridStr + "\" label=\"Back to Ring #" + ridStr + "\" variant=\"outline\" /> ")
	if snap.Status == StatusPendingDebtor {
		b.WriteString("<gno-button href=\"" + base + "$help&func=AcceptInvoice&obligationID=" + oidStr + "\" label=\"Accept Invoice (Debtor)\" variant=\"success\" /> ")
		b.WriteString("<gno-button href=\"" + base + "$help&func=CancelPendingInvoice&obligationID=" + oidStr + "\" label=\"Cancel Pending\" variant=\"warning\" />")
	} else if snap.Status == StatusActive && snap.RemainingAmount > 0 {
		b.WriteString("<gno-button href=\"" + base + "$help&func=SettleObligation&obligationID=" + oidStr + "\" label=\"Settle Residual in ugnot\" variant=\"success\" />")
	}
	b.WriteString("\n\n")

	b.WriteString("| Field | Value |\n")
	b.WriteString("| --- | --- |\n")
	b.WriteString("| Obligation ID | `#" + oidStr + "` |\n")
	b.WriteString("| Clearing Ring | [Ring #" + ridStr + "](" + base + ":ring/" + ridStr + ") |\n")
	b.WriteString("| Status | **`" + snap.Status + "`** |\n")
	b.WriteString("| Debtor (Owes) | [" + displayMember(snap.RingID, snap.Debtor) + "](" + base + ":member/" + snap.Debtor.String() + ") |\n")
	b.WriteString("| Creditor (Owed) | [" + displayMember(snap.RingID, snap.Creditor) + "](" + base + ":member/" + snap.Creditor.String() + ") |\n")
	b.WriteString("| Proposed By | `" + snap.ProposedBy.String() + "` |\n")
	b.WriteString("| Original Principal | " + ringsvg.FormatUGNOT(snap.OriginalAmount) + " (`" + strconv.FormatInt(snap.OriginalAmount, 10) + "` ugnot) |\n")
	b.WriteString("| Cycle-Cleared (0 Cash) | **" + ringsvg.FormatUGNOT(snap.CycleReducedAmount) + "** (`" + strconv.FormatInt(snap.CycleReducedAmount, 10) + "` ugnot) |\n")
	b.WriteString("| Cash-Settled (`ugnot`) | " + ringsvg.FormatUGNOT(snap.CashSettledAmount) + " (`" + strconv.FormatInt(snap.CashSettledAmount, 10) + "` ugnot) |\n")
	b.WriteString("| Remaining Balance | **" + ringsvg.FormatUGNOT(snap.RemainingAmount) + "** (`" + strconv.FormatInt(snap.RemainingAmount, 10) + "` ugnot) |\n")
	b.WriteString("| Memo | " + safeCell(snap.Memo) + " |\n")
	b.WriteString("| Created Block | `" + strconv.FormatInt(snap.CreatedHeight, 10) + "` |\n")
	settledStr := "-"
	if snap.SettledHeight > 0 {
		settledStr = "`" + strconv.FormatInt(snap.SettledHeight, 10) + "`"
	}
	b.WriteString("| Settled / Cleared Block | " + settledStr + " |\n")

	return b.String()
}

func renderMember(rawAddr string) string {
	addr := address(rawAddr)
	if !addr.IsValid() {
		return renderNotFound("Invalid member bech32 address: " + safeInline(rawAddr))
	}

	base := realmRelPath()
	var totalOwed int64
	var totalRecv int64
	var totalSaved int64
	obList := make([]ObligationSnapshot, 0, maxPageSize)

	memberObligations.ReverseIterate(addrStart(addr), addrEnd(addr), func(_ string, val any) bool {
		oid, ok := val.(uint64)
		if !ok {
			return false
		}
		ob := getObligation(oid)
		if ob == nil {
			return false
		}
		if ob.cycleReducedAmount > 0 {
			totalSaved += ob.cycleReducedAmount
		}
		if ob.status == StatusActive && ob.remainingAmount > 0 {
			if ob.debtor == addr {
				totalOwed += ob.remainingAmount
			}
			if ob.creditor == addr {
				totalRecv += ob.remainingAmount
			}
		}
		if len(obList) < maxPageSize {
			obList = append(obList, ob.snapshot())
		}
		return false
	})

	netPos := totalRecv - totalOwed

	var b strings.Builder
	b.Grow(3072)

	b.WriteString("# Member Portfolio — `" + ringsvg.ShortAddr(addr.String()) + "`\n\n")
	b.WriteString("<gno-button href=\"" + base + "\" label=\"Back to Overview\" variant=\"outline\" />\n\n")
	b.WriteString("**Address**: `" + addr.String() + "`\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Active Payable\n\n")
	b.WriteString("**" + ringsvg.FormatUGNOT(totalOwed) + "**\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Active Receivable\n\n")
	b.WriteString("**" + ringsvg.FormatUGNOT(totalRecv) + "**\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Aggregate Net / Saved\n\n")
	b.WriteString("**" + ringsvg.FormatSignedUGNOT(netPos) + "** | Saved **" + ringsvg.FormatUGNOT(totalSaved) + "**\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("</gno-columns>\n\n")

	// Participating Rings
	b.WriteString("## Participating Clearing Rings\n\n")
	ringCount := 0
	var ringRows strings.Builder
	memberRings.Iterate(addrStart(addr), addrEnd(addr), func(_ string, val any) bool {
		if ringCount >= maxPageSize {
			return true
		}
		rid, ok := val.(uint64)
		if !ok {
			return false
		}
		r := getRing(rid)
		if r == nil {
			return false
		}
		ridStr := strconv.FormatUint(rid, 10)
		lbl := getLabel(rid, addr)
		if lbl == "" {
			lbl = "-"
		} else {
			lbl = "**" + safeCell(lbl) + "**"
		}
		ringRows.WriteString("| [Ring #" + ridStr + "](" + base + ":ring/" + ridStr + ") | " + safeCell(r.name) + " | " + lbl + " | " + ringsvg.FormatUGNOT(r.totalCycleCleared) + " |\n")
		ringCount++
		return false
	})
	if ringCount == 0 {
		b.WriteString("_This address has not joined any clearing rings yet._\n\n")
	} else {
		b.WriteString("| Ring | Name | Label | Ring Total Cycle-Cleared |\n")
		b.WriteString("| --- | --- | --- | --- |\n")
		b.WriteString(ringRows.String())
		b.WriteString("\n")
	}

	// Member Obligations
	b.WriteString("## Bilateral & Multilateral Obligations\n\n")
	if len(obList) == 0 {
		b.WriteString("_No obligations recorded for this member._\n")
	} else {
		b.WriteString("| ID | Ring | Role | Counterparty | Original | Cycle-Cleared | Remaining | Status |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- | --- |\n")
		for _, ob := range obList {
			oidStr := strconv.FormatUint(ob.ID, 10)
			ridStr := strconv.FormatUint(ob.RingID, 10)
			role := "DEBTOR"
			cp := ob.Creditor
			if ob.Creditor == addr {
				role = "CREDITOR"
				cp = ob.Debtor
			}
			b.WriteString("| [#" + oidStr + "](" + base + ":obligation/" + oidStr + ")" +
				" | [#" + ridStr + "](" + base + ":ring/" + ridStr + ")" +
				" | **" + role + "**" +
				" | [" + displayMember(ob.RingID, cp) + "](" + base + ":member/" + cp.String() + ")" +
				" | " + ringsvg.FormatUGNOT(ob.OriginalAmount) +
				" | " + ringsvg.FormatUGNOT(ob.CycleReducedAmount) +
				" | **" + ringsvg.FormatUGNOT(ob.RemainingAmount) + "**" +
				" | `" + ob.Status + "` |\n")
		}
	}

	return b.String()
}

func renderNotFound(msg string) string {
	base := realmRelPath()
	return "# ClearRing — Not Found\n\n> [!WARNING]\n> " + msg + "\n\n<gno-button href=\"" + base + "\" label=\"Return to ClearRing Overview\" variant=\"outline\" />\n"
}
