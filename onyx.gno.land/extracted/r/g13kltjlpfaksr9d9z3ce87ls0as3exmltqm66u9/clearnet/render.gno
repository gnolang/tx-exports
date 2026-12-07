package clearnet

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

const realmBasePath = "/r/g13kltjlpfaksr9d9z3ce87ls0as3exmltqm66u9/clearnet"

var router *mux.Router

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("circles", renderCircles)
	router.HandleFunc("circle/{id}", renderCircleDetail)
	router.HandleFunc("account/{addr}", renderAccount)
	router.HandleFunc("iou/{id}", renderIOU)
	router.HandleFunc("receipts", renderReceipts)
	router.HandleFunc("how", renderHowItWorks)
}

// Render serves the interactive ClearNet web UI in gnoweb.
func Render(path string) string {
	return router.Render(path)
}

func writeHeader(b *strings.Builder, active string) {
	b.WriteString("# ClearNet — Multilateral Debt Clearinghouse\n\n")
	b.WriteString("*Erase circular obligations on Gno.land with zero liquidity while mathematically preserving every participant's net balance.*\n\n")
	b.WriteString(ufmt.Sprintf(
		"[Overview](%s) · [Circles](%s:circles) · [Clearing Receipts](%s:receipts) · [How It Works](%s:how)\n\n---\n\n",
		realmBasePath, realmBasePath, realmBasePath, realmBasePath,
	))
	_ = active
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	writeHeader(&b, "home")

	var activeGross int64
	activeCount := 0
	pendingCount := 0
	obligations.Iterate("", "", func(_ string, v any) bool {
		o := v.(*Obligation)
		switch o.Status {
		case StatusActive:
			activeCount++
			activeGross += o.RemainingAmount
		case StatusPendingCreditor, StatusPendingDebtor:
			pendingCount++
		}
		return false
	})

	totalProcessed := totalLiquiditySaved + totalSettledGNOT
	effStr := "0.0%"
	if totalProcessed > 0 {
		effBps := (totalLiquiditySaved * 1000) / totalProcessed
		effStr = ufmt.Sprintf("%d.%d%%", effBps/10, effBps%10)
	}

	b.WriteString("## Protocol Snapshot\n\n")
	b.WriteString("| Metric | Value |\n")
	b.WriteString("| :--- | :--- |\n")
	b.WriteString(ufmt.Sprintf("| **Liquidity Saved (0 GNOT spent)** | **%s** (`%d ugnot`) |\n", formatUgnot(totalLiquiditySaved), totalLiquiditySaved))
	b.WriteString(ufmt.Sprintf("| **Multilateral Cycles Cleared** | **%d** |\n", totalCyclesCleared))
	b.WriteString(ufmt.Sprintf("| **Active Gross Obligations** | **%s** (%d active, %d pending) |\n", formatUgnot(activeGross), activeCount, pendingCount))
	b.WriteString(ufmt.Sprintf("| **Settled in Native GNOT** | %s |\n", formatUgnot(totalSettledGNOT)))
	b.WriteString(ufmt.Sprintf("| **Clearing Efficiency** | **%s** of closed debt settled without cash |\n", effStr))
	b.WriteString(ufmt.Sprintf("| **Active Circles** | %d |\n\n", circles.Size()))

	// Quick actions using txlink
	proposeLink := txlink.NewLink("ProposeIOU").AddArgs("circleID", DefaultCircleID).URL()
	requestLink := txlink.NewLink("RequestIOU").AddArgs("circleID", DefaultCircleID).URL()
	circleLink := txlink.NewLink("CreateCircle").URL()
	clearDefaultLink := txlink.NewLink("ClearCircle").AddArgs("circleID", DefaultCircleID, "maxCycles", "10").URL()

	b.WriteString("## Quick Actions\n\n")
	b.WriteString(ufmt.Sprintf(
		"- [Propose IOU (I owe someone)](%s)\n- [Request IOU (Someone owes me)](%s)\n- [Run Multilateral Clear (`%s`)](%s)\n- [Create New Circle](%s)\n\n",
		proposeLink, requestLink, DefaultCircleID, clearDefaultLink, circleLink,
	))

	// Live clearable-cycle radar across all circles
	b.WriteString("## Live Clearable-Cycle Radar\n\n")
	foundAny := false
	circles.Iterate("", "", func(cid string, _ any) bool {
		cyc, ok := PreviewBestCycle(cid)
		if !ok {
			return false
		}
		foundAny = true
		cta := txlink.NewLink("ClearCircle").AddArgs("circleID", cid, "maxCycles", "10").URL()
		b.WriteString(ufmt.Sprintf(
			"> **Cycle Ready in [`%s`](%s:circle/%s)!** %d-party loop can erase **%s** (`%d ugnot` bottleneck) with **0 GNOT spent**.\n>\n> ```\n> %s\n> ```\n>\n> **[Clear This Cycle Now](%s)**\n\n",
			cid, realmBasePath, cid, len(cyc.Nodes), formatUgnot(cyc.LiquiditySaved), cyc.Bottleneck, formatCycleDiagram(cyc.Nodes), cta,
		))
		return false
	})
	if !foundAny {
		b.WriteString("*No clearable cycles pending right now — all active circles are acyclic. Propose and confirm circular IOUs to watch multilateral netting in action!*\n\n")
	}

	// Default circle obligations preview
	if defCircle, ok := getCircle(DefaultCircleID); ok {
		b.WriteString(ufmt.Sprintf("## Featured Circle: [%s](%s:circle/%s)\n\n", defCircle.Name, realmBasePath, defCircle.ID))
		writeObligationTable(&b, defCircle, 12)
	}

	// Recent clearing receipts
	b.WriteString("## Recent Clearing Receipts\n\n")
	writeRecentReceipts(&b, "", 5)

	res.Write(b.String())
}

func renderCircles(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	writeHeader(&b, "circles")

	b.WriteString("## Clearing Circles\n\n")
	b.WriteString(ufmt.Sprintf("[+ Create New Circle](%s)\n\n", txlink.NewLink("CreateCircle").URL()))
	b.WriteString("| Circle | Active IOUs | Active Gross Debt | Cycles Cleared | Liquidity Saved | Radar |\n")
	b.WriteString("| :--- | :---: | :--- | :---: | :--- | :--- |\n")

	circles.Iterate("", "", func(cid string, _ any) bool {
		st := GetCircleStats(cid)
		radar := "Acyclic"
		if cyc, ok := PreviewBestCycle(cid); ok {
			cta := txlink.NewLink("ClearCircle").AddArgs("circleID", cid, "maxCycles", "10").URL()
			radar = ufmt.Sprintf("[Clear %s](%s)", formatUgnot(cyc.LiquiditySaved), cta)
		}
		b.WriteString(ufmt.Sprintf(
			"| [`%s`](%s:circle/%s) — %s | %d | %s | %d | **%s** | %s |\n",
			st.ID, realmBasePath, st.ID, st.Name, st.ActiveIOUs, formatUgnot(st.ActiveGrossDebt),
			st.ClearedCycles, formatUgnot(st.TotalLiquiditySaved), radar,
		))
		return false
	})

	res.Write(b.String())
}

func renderCircleDetail(res *mux.ResponseWriter, req *mux.Request) {
	cid := req.GetVar("id")
	circle, ok := getCircle(cid)
	if !ok {
		res.Write("# Circle Not Found\n\nNo circle with ID `" + cid + "`.")
		return
	}

	var b strings.Builder
	writeHeader(&b, "circles")

	st := GetCircleStats(cid)
	b.WriteString(ufmt.Sprintf("## Circle: %s (`%s`)\n\n", st.Name, st.ID))
	if st.Description != "" {
		b.WriteString(st.Description + "\n\n")
	}

	proposeLink := txlink.NewLink("ProposeIOU").AddArgs("circleID", cid).URL()
	requestLink := txlink.NewLink("RequestIOU").AddArgs("circleID", cid).URL()
	clearLink := txlink.NewLink("ClearCircle").AddArgs("circleID", cid, "maxCycles", "10").URL()

	b.WriteString(ufmt.Sprintf(
		"[Propose IOU](%s) · [Request IOU](%s) · [Run Auto-Clear](%s)\n\n",
		proposeLink, requestLink, clearLink,
	))

	b.WriteString("| Metric | Value |\n")
	b.WriteString("| :--- | :--- |\n")
	b.WriteString(ufmt.Sprintf("| Active Gross Debt | **%s** (%d active, %d pending) |\n", formatUgnot(st.ActiveGrossDebt), st.ActiveIOUs, st.PendingIOUs))
	b.WriteString(ufmt.Sprintf("| Cycles Cleared | %d |\n", st.ClearedCycles))
	b.WriteString(ufmt.Sprintf("| Liquidity Saved | **%s** |\n", formatUgnot(st.TotalLiquiditySaved)))
	b.WriteString(ufmt.Sprintf("| Settled in GNOT | %s |\n", formatUgnot(st.TotalSettledGNOT)))
	b.WriteString(ufmt.Sprintf("| Forgiven | %s |\n\n", formatUgnot(st.TotalForgiven)))

	if cyc, ok := PreviewBestCycle(cid); ok {
		b.WriteString(ufmt.Sprintf(
			"> **Clearable Cycle Detected!** %d participants, bottleneck **%s**, total debt erased **%s**.\n>\n> ```\n> %s\n> ```\n>\n> **[Clear Now (Permissionless)](%s)**\n\n",
			len(cyc.Nodes), formatUgnot(cyc.Bottleneck), formatUgnot(cyc.LiquiditySaved), formatCycleDiagram(cyc.Nodes), clearLink,
		))
	}

	b.WriteString("### Obligations\n\n")
	writeObligationTable(&b, circle, 50)

	b.WriteString("### Circle Clearing Receipts\n\n")
	writeRecentReceipts(&b, cid, 10)

	res.Write(b.String())
}

func renderAccount(res *mux.ResponseWriter, req *mux.Request) {
	rawAddr := req.GetVar("addr")
	addr := address(rawAddr)

	var b strings.Builder
	writeHeader(&b, "account")

	sum := GetAccountSummary(addr)
	netSign := ""
	if sum.NetPosition > 0 {
		netSign = "+"
	}

	b.WriteString(ufmt.Sprintf("## Account Balance Sheet: `%s`\n\n", addr.String()))
	b.WriteString("| Position | Amount |\n")
	b.WriteString("| :--- | :--- |\n")
	b.WriteString(ufmt.Sprintf("| Owed to Account (Receivables) | %s |\n", formatUgnot(sum.TotalOwedTo)))
	b.WriteString(ufmt.Sprintf("| Account Owes (Payables) | %s |\n", formatUgnot(sum.TotalOwes)))
	b.WriteString(ufmt.Sprintf("| **Net Position** | **%s%s** |\n", netSign, formatSignedUgnot(sum.NetPosition)))
	b.WriteString(ufmt.Sprintf("| **Liquidity Saved via Clearing** | **%s** |\n\n", formatUgnot(sum.LiquiditySaved)))

	v := accountIOUs.Get(addr.String())
	if v == nil {
		b.WriteString("*No obligations recorded for this address yet.*\n")
		res.Write(b.String())
		return
	}

	ids := v.([]uint64)
	b.WriteString("### Obligations\n\n")
	b.WriteString("| ID | Circle | Role | Counterparty | Remaining / Original | Status | Action |\n")
	b.WriteString("| :---: | :--- | :---: | :--- | :--- | :---: | :--- |\n")

	for i := len(ids) - 1; i >= 0; i-- {
		o, ok := getObligationInternal(ids[i])
		if !ok {
			continue
		}
		role := "Debtor"
		cp := o.Creditor
		if o.Creditor == addr {
			role = "Creditor"
			cp = o.Debtor
		}
		action := obligationActionLink(o)
		b.WriteString(ufmt.Sprintf(
			"| [#%d](%s:iou/%d) | [`%s`](%s:circle/%s) | %s | [%s](%s:account/%s) | %s / %s | `%s` | %s |\n",
			o.ID, realmBasePath, o.ID, o.CircleID, realmBasePath, o.CircleID,
			role, shortAddr(cp), realmBasePath, cp.String(),
			formatUgnot(o.RemainingAmount), formatUgnot(o.OriginalAmount), o.Status, action,
		))
	}

	res.Write(b.String())
}

func renderIOU(res *mux.ResponseWriter, req *mux.Request) {
	idStr := req.GetVar("id")
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil {
		res.Write("# Invalid Obligation ID\n")
		return
	}
	o, ok := getObligationInternal(id)
	if !ok {
		res.Write("# Obligation Not Found\n")
		return
	}

	var b strings.Builder
	writeHeader(&b, "iou")

	b.WriteString(ufmt.Sprintf("## Obligation #%d (`%s`)\n\n", o.ID, o.Status))
	b.WriteString("| Field | Value |\n")
	b.WriteString("| :--- | :--- |\n")
	b.WriteString(ufmt.Sprintf("| Circle | [`%s`](%s:circle/%s) |\n", o.CircleID, realmBasePath, o.CircleID))
	b.WriteString(ufmt.Sprintf("| Debtor | [%s](%s:account/%s) |\n", o.Debtor.String(), realmBasePath, o.Debtor.String()))
	b.WriteString(ufmt.Sprintf("| Creditor | [%s](%s:account/%s) |\n", o.Creditor.String(), realmBasePath, o.Creditor.String()))
	b.WriteString(ufmt.Sprintf("| Original Amount | %s (`%d ugnot`) |\n", formatUgnot(o.OriginalAmount), o.OriginalAmount))
	b.WriteString(ufmt.Sprintf("| Remaining Amount | **%s** (`%d ugnot`) |\n", formatUgnot(o.RemainingAmount), o.RemainingAmount))
	if o.Memo != "" {
		b.WriteString(ufmt.Sprintf("| Memo | %s |\n", o.Memo))
	}
	b.WriteString(ufmt.Sprintf("| Created / Updated Block | #%d / #%d |\n\n", o.CreatedHeight, o.UpdatedHeight))

	// Contextual action buttons
	b.WriteString("### Actions\n\n")
	idArg := strconv.FormatUint(o.ID, 10)
	switch o.Status {
	case StatusPendingCreditor, StatusPendingDebtor:
		b.WriteString(ufmt.Sprintf("- [Confirm IOU](%s)\n", txlink.NewLink("ConfirmIOU").AddArgs("iouID", idArg).URL()))
		b.WriteString(ufmt.Sprintf("- [Cancel IOU](%s)\n\n", txlink.NewLink("CancelIOU").AddArgs("iouID", idArg).URL()))
	case StatusActive:
		settleURL := txlink.NewLink("SettleIOU").AddArgs("iouID", idArg).SetSend(strconv.FormatInt(o.RemainingAmount, 10) + "ugnot").URL()
		forgiveURL := txlink.NewLink("ForgiveIOU").AddArgs("iouID", idArg, "amount", "0").URL()
		clearURL := txlink.NewLink("ClearCircle").AddArgs("circleID", o.CircleID, "maxCycles", "10").URL()
		b.WriteString(ufmt.Sprintf("- [Settle Remaining Balance in GNOT (%s)](%s)\n", formatUgnot(o.RemainingAmount), settleURL))
		b.WriteString(ufmt.Sprintf("- [Check & Clear Cycles in `%s`](%s)\n", o.CircleID, clearURL))
		b.WriteString(ufmt.Sprintf("- [Forgive Full Balance (Creditor Only)](%s)\n\n", forgiveURL))
	default:
		b.WriteString("*This obligation is closed.*\n\n")
	}

	b.WriteString("### Immutable Audit Trail\n\n")
	for _, entry := range o.History {
		b.WriteString("- " + entry + "\n")
	}

	res.Write(b.String())
}

func renderReceipts(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	writeHeader(&b, "receipts")

	b.WriteString("## Multilateral Clearing Receipts\n\n")
	b.WriteString("Every receipt below is an on-chain proof of circular debt eliminated atomically with **0 GNOT spent** and verified net-position conservation.\n\n")
	writeRecentReceipts(&b, "", 50)

	res.Write(b.String())
}

func renderHowItWorks(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	writeHeader(&b, "how")

	b.WriteString("## Why Multilateral Clearing?\n\n")
	b.WriteString("Suppose **Alice owes Bob 2 GNOT**, **Bob owes Carol 2 GNOT**, and **Carol owes Alice 1.5 GNOT**:\n\n")
	b.WriteString("```\n")
	b.WriteString("Before clearing (5.5 GNOT gross debt):\n")
	b.WriteString("  Alice ──(2.0 GNOT)──▶ Bob ──(2.0 GNOT)──▶ Carol ──(1.5 GNOT)──▶ Alice\n\n")
	b.WriteString("ClearCircle detects bottleneck = 1.5 GNOT (saves 3 × 1.5 = 4.5 GNOT with 0 cash!):\n")
	b.WriteString("  Alice ──(0.5 GNOT)──▶ Bob ──(0.5 GNOT)──▶ Carol\n")
	b.WriteString("```\n\n")
	b.WriteString("### Mathematical Invariant (Verified On-Chain)\n\n")
	b.WriteString("For every participant $v$, subtracting bottleneck $b$ from every edge in a closed cycle subtracts $b$ from both outgoing debt and incoming credit, so:\n\n")
	b.WriteString("- `NetPosition(v) = Incoming(v) - Outgoing(v)` is **strictly unchanged** for every participant.\n")
	b.WriteString("- Total gross debt drops by `k × b` with **0 ugnot** liquidity required.\n")
	b.WriteString("- `ClearCircle` asserts `cleargraph.VerifyConservation(beforeNet, afterNet)` on-chain before committing.\n\n")
	b.WriteString("### Reusable Package (`cleargraph`)\n\n")
	b.WriteString("Other Gno.land DAOs, guilds, and realms can import the pure clearing library directly:\n\n")
	b.WriteString("```go\nimport \"gno.land/p/g13kltjlpfaksr9d9z3ce87ls0as3exmltqm66u9/cleargraph\"\n```\n")

	res.Write(b.String())
}

func writeObligationTable(b *strings.Builder, circle *Circle, limit int) {
	if len(circle.IOUIDs) == 0 {
		b.WriteString("*No obligations in this circle yet.*\n\n")
		return
	}

	b.WriteString("| ID | Debtor | Creditor | Remaining / Original | Memo | Status | Action |\n")
	b.WriteString("| :---: | :--- | :--- | :--- | :--- | :---: | :--- |\n")

	shown := 0
	for i := len(circle.IOUIDs) - 1; i >= 0 && shown < limit; i-- {
		o, ok := getObligationInternal(circle.IOUIDs[i])
		if !ok {
			continue
		}
		shown++
		memo := o.Memo
		if memo == "" {
			memo = "—"
		}
		b.WriteString(ufmt.Sprintf(
			"| [#%d](%s:iou/%d) | [%s](%s:account/%s) | [%s](%s:account/%s) | %s / %s | %s | `%s` | %s |\n",
			o.ID, realmBasePath, o.ID,
			shortAddr(o.Debtor), realmBasePath, o.Debtor.String(),
			shortAddr(o.Creditor), realmBasePath, o.Creditor.String(),
			formatUgnot(o.RemainingAmount), formatUgnot(o.OriginalAmount),
			memo, o.Status, obligationActionLink(o),
		))
	}
	b.WriteString("\n")
}

func writeRecentReceipts(b *strings.Builder, filterCircle string, limit int) {
	if receipts.Size() == 0 {
		b.WriteString("*No clearing receipts recorded yet.*\n\n")
		return
	}

	b.WriteString("| Receipt | Circle | Cycle Path | Bottleneck | Liquidity Saved | Keeper | Block |\n")
	b.WriteString("| :---: | :--- | :--- | :--- | :--- | :--- | :---: |\n")

	shown := 0
	receipts.ReverseIterate("", "", func(_ string, v any) bool {
		if shown >= limit {
			return true
		}
		r := v.(*ClearingReceipt)
		if filterCircle != "" && r.CircleID != filterCircle {
			return false
		}
		shown++
		nodesStr := make([]string, len(r.Nodes))
		for i, a := range r.Nodes {
			nodesStr[i] = a.String()
		}
		b.WriteString(ufmt.Sprintf(
			"| #%d | [`%s`](%s:circle/%s) | `%s` | %s | **%s** | [%s](%s:account/%s) | #%d |\n",
			r.ID, r.CircleID, realmBasePath, r.CircleID,
			formatCycleDiagram(nodesStr), formatUgnot(r.Bottleneck), formatUgnot(r.LiquiditySaved),
			shortAddr(r.Keeper), realmBasePath, r.Keeper.String(), r.BlockHeight,
		))
		return false
	})
	if shown == 0 {
		b.WriteString("*No clearing receipts in this circle yet.*\n")
	}
	b.WriteString("\n")
}

func obligationActionLink(o *Obligation) string {
	idArg := strconv.FormatUint(o.ID, 10)
	switch o.Status {
	case StatusPendingCreditor, StatusPendingDebtor:
		return ufmt.Sprintf("[Confirm](%s)", txlink.NewLink("ConfirmIOU").AddArgs("iouID", idArg).URL())
	case StatusActive:
		url := txlink.NewLink("SettleIOU").AddArgs("iouID", idArg).SetSend(strconv.FormatInt(o.RemainingAmount, 10) + "ugnot").URL()
		return ufmt.Sprintf("[Settle](%s)", url)
	default:
		return "—"
	}
}

func formatCycleDiagram(nodes []string) string {
	if len(nodes) == 0 {
		return ""
	}
	parts := make([]string, 0, len(nodes)+1)
	for _, n := range nodes {
		parts = append(parts, shortAddr(address(n)))
	}
	parts = append(parts, shortAddr(address(nodes[0])))
	return strings.Join(parts, " -> ")
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		if s == "" {
			return "system"
		}
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func formatUgnot(amount int64) string {
	if amount < 0 {
		return "-" + formatUgnot(-amount)
	}
	whole := amount / UgnotPerGnot
	frac := amount % UgnotPerGnot
	if frac == 0 {
		return ufmt.Sprintf("%d GNOT", whole)
	}
	fracStr := ufmt.Sprintf("%06d", frac)
	fracStr = strings.TrimRight(fracStr, "0")
	return ufmt.Sprintf("%d.%s GNOT", whole, fracStr)
}

func formatSignedUgnot(amount int64) string {
	if amount < 0 {
		return "-" + formatUgnot(-amount)
	}
	return formatUgnot(amount)
}
