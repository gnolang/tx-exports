package flowrail

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowcurve/v2"
	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

var router *mux.Router

func initRouter() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("stream/{id}", renderStream)
	router.HandleFunc("user/{addr}", renderUser)
	router.HandleFunc("lock/*", renderUnlockCalendar)
	router.HandleFunc("audit", renderAudit)
	router.HandleFunc("json", renderJSON)
}

// Render serves Flowrail's native on-chain gnoweb interface.
func Render(path string) string {
	return router.Render(path)
}

func realmRelPath() string {
	idx := strings.Index(realmPkgPath, "/r/")
	if idx >= 0 {
		return realmPkgPath[idx:]
	}
	return "/r/flowrail/flowrail"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-5:]
}

func renderProgressBar(bps int64, width int) string {
	if bps < 0 {
		bps = 0
	}
	if bps > BpsScale {
		bps = BpsScale
	}
	filled := int(flowcurve.MulDiv(int64(width), bps, BpsScale))
	return "[" + strings.Repeat("█", filled) + strings.Repeat("░", width-filled) + ufmt.Sprintf("] %d.%02d%%", bps/100, bps%100)
}

func renderNav() string {
	base := realmRelPath()
	return ufmt.Sprintf(
		"[Dashboard](%s) · [Unlock Calendar](%s:lock/ugnot) · [Solvency Audit](%s:audit) · [JSON Snapshot](%s:json)\n\n---\n\n",
		base, base, base, base,
	)
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	now := time.Now().Unix()
	base := realmRelPath()

	var b strings.Builder
	b.WriteString("# Flowrail v2 — Programmable Token Streaming, Vesting & DAO Payroll\n\n")
	b.WriteString("Composable multi-asset (`ugnot` + GRC20) streaming, cliff vesting, milestone tranches, cross-realm DAO treasury streams (`banker.IsCanonical`), pull-safe cancellation, and stream splitting on Gno.land.\n\n")
	b.WriteString(renderNav())

	createURL := txlink.NewLink("CreateLinear").
		AddArgs(
			"recipient", "g1...",
			"assetKey", "ugnot",
			"amount", "1000000",
			"start", strconv.FormatInt(now, 10),
			"end", strconv.FormatInt(now+86400, 10),
			"cancelable", "true",
			"pausable", "true",
			"transferable", "true",
			"memo", "Contributor Payroll",
		).
		SetSend("1000000ugnot").
		URL()

	// O(1) Protocol Overview — zero full-table scan
	b.WriteString(ufmt.Sprintf(
		"**Streams:** `%d` total (`%d` active · `%d` paused · `%d` split · `%d` canceled · `%d` depleted) | **Custody:** `%s` | [+ Create Linear Stream](%s)\n\n",
		nextStreamID,
		statusCounts[StatusActive],
		statusCounts[StatusPaused],
		statusCounts[StatusSplit],
		statusCounts[StatusCanceled],
		statusCounts[StatusDepleted],
		realmAddr.String(),
		createURL,
	))

	// Asset TVL summary + Proof-of-Lock calendar links (strictly O(A))
	if assetAudits.Size() > 0 {
		b.WriteString("## Protocol Treasury & Proof-of-Lock\n\n")
		atbl := mdtable.Table{
			Headers: []string{"Asset", "Streams", "Deposited", "Withdrawn", "Active Locked", "Unlock Calendar", "Solvency"},
		}
		assetAudits.Iterate("", "", func(_ string, val any) bool {
			a := val.(*AssetAudit)
			ok, _ := VerifyAccounting(a.AssetKey)
			badge := "PASS"
			if !ok {
				badge = "FAIL"
			}
			atbl.Append([]string{
				a.Symbol,
				strconv.FormatUint(a.StreamCount, 10),
				formatAmount(a.TotalDeposited, a.Decimals, a.Symbol),
				formatAmount(a.TotalWithdrawn, a.Decimals, a.Symbol),
				formatAmount(a.ActiveLocked, a.Decimals, a.Symbol),
				ufmt.Sprintf("[View Schedule](%s:lock/%s)", base, a.AssetKey),
				badge,
			})
			return false
		})
		b.WriteString(atbl.String())
		b.WriteString("\n\n")
	}

	// Recent streams table (bounded O(1) page of 25 newest streams)
	b.WriteString("## Recent Streams\n\n")
	if nextStreamID == 0 {
		b.WriteString("_No streams created yet. Call `CreateLinear`, `CreateLinearFromRealm`, `CreateCliff`, `CreateExponential`, `CreateTranche`, or `BatchCreateLinear` to start streaming._\n")
	} else {
		tbl := mdtable.Table{
			Headers: []string{"ID", "Curve", "Status", "Sender", "Recipient", "Deposit", "Progress", "Claimable"},
		}
		shown := 0
		streams.ReverseIterate("", "", func(_ string, val any) bool {
			if shown >= 25 {
				return true
			}
			s := val.(*Stream)
			idStr := strconv.FormatUint(s.ID, 10)
			tbl.Append([]string{
				ufmt.Sprintf("[#%s](%s:stream/%s)", idStr, base, idStr),
				s.Spec.Kind.String(),
				s.Status.String(),
				ufmt.Sprintf("[%s](%s:user/%s)", shortAddr(s.Sender), base, s.Sender.String()),
				ufmt.Sprintf("[%s](%s:user/%s)", shortAddr(s.Recipient), base, s.Recipient.String()),
				formatAmount(s.Spec.Deposit, s.Decimals, s.Symbol),
				"`" + renderProgressBar(s.ProgressBps(now), 10) + "`",
				formatAmount(s.WithdrawableAt(now), s.Decimals, s.Symbol),
			})
			shown++
			return false
		})
		b.WriteString(tbl.String())
		b.WriteString("\n")
	}

	res.Write(b.String())
}

func renderStream(res *mux.ResponseWriter, req *mux.Request) {
	idStr := req.GetVar("id")
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil {
		res.Write("Invalid stream ID: " + idStr)
		return
	}
	v := streams.Get(padID(id))
	if v == nil {
		res.Write("Stream not found: #" + idStr)
		return
	}
	s := v.(*Stream)
	now := time.Now().Unix()
	base := realmRelPath()

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Stream #%d — %s (%s)\n\n", s.ID, s.Spec.Kind.String(), s.Status.String()))
	b.WriteString(renderNav())

	if s.Memo != "" {
		b.WriteString(ufmt.Sprintf("> %s\n\n", s.Memo))
	}
	if s.ParentID > 0 {
		b.WriteString(ufmt.Sprintf("_Split child (depth %d/%d) of [Stream #%d](%s:stream/%d)_\n\n", s.SplitDepth, MaxSplitDepth, s.ParentID, base, s.ParentID))
	}

	b.WriteString(ufmt.Sprintf("**Progress:** `%s`\n\n", renderProgressBar(s.ProgressBps(now), 24)))

	cancelPolicy := ufmt.Sprintf("Cancelable=%t", s.Cancelable)
	if s.Cancelable && s.CancelDeadline > 0 {
		cancelPolicy = ufmt.Sprintf("Cancelable until `%d`", s.CancelDeadline)
	}

	tbl := mdtable.Table{Headers: []string{"Field", "Value"}}
	tbl.Append([]string{"Sender", ufmt.Sprintf("[%s](%s:user/%s)", s.Sender.String(), base, s.Sender.String())})
	tbl.Append([]string{"Recipient", ufmt.Sprintf("[%s](%s:user/%s)", s.Recipient.String(), base, s.Recipient.String())})
	tbl.Append([]string{"Asset", ufmt.Sprintf("%s (`%s`)", s.Symbol, s.AssetKey)})
	tbl.Append([]string{"Deposit", formatAmount(s.Spec.Deposit, s.Decimals, s.Symbol)})
	tbl.Append([]string{"Vested Now", formatAmount(s.VestedAt(now), s.Decimals, s.Symbol)})
	tbl.Append([]string{"Withdrawn", formatAmount(s.Withdrawn, s.Decimals, s.Symbol)})
	tbl.Append([]string{"Withdrawable Now", "**" + formatAmount(s.WithdrawableAt(now), s.Decimals, s.Symbol) + "**"})
	tbl.Append([]string{"Remaining Locked", formatAmount(s.RemainingLocked(), s.Decimals, s.Symbol)})
	if s.Refunded > 0 {
		tbl.Append([]string{"Refunded", formatAmount(s.Refunded, s.Decimals, s.Symbol)})
	}
	if s.SplitOut > 0 {
		tbl.Append([]string{"Split Reallocated", formatAmount(s.SplitOut, s.Decimals, s.Symbol)})
	}
	tbl.Append([]string{"Schedule", ufmt.Sprintf("Start `%d` → End `%d` (Effective End `%d`)", s.Spec.Start, s.Spec.End, flowcurve.EffectiveEnd(s.Spec, now))})
	tbl.Append([]string{"Policies", ufmt.Sprintf("%s | Pausable=%t | Transferable=%t", cancelPolicy, s.Pausable, s.Transferable)})
	b.WriteString(tbl.String())
	b.WriteString("\n\n")

	// On-chain ASCII Vesting Curve (padded y-axis avoids `||` collision at col 0)
	rawChart := strings.ReplaceAll(flowcurve.RenderASCII(s.Spec, now, 36, 7), "|", "| ")
	b.WriteString("## Live Vesting Curve\n\n```text\n")
	b.WriteString(rawChart)
	b.WriteString("\n```\n\n")

	if s.Spec.Kind == flowcurve.CurveTranche && len(s.Spec.Tranches) > 0 {
		b.WriteString("## Milestone Tranches\n\n")
		ttbl := mdtable.Table{Headers: []string{"#", "Unlock Timestamp", "Amount", "Approval Gate", "Action"}}
		for i, tr := range s.Spec.Tranches {
			gate := "Time-only"
			action := "-"
			if tr.RequireApproval {
				if tr.Approved {
					gate = "Approved"
				} else {
					gate = "Pending Sender Approval"
					approveURL := txlink.NewLink("ApproveMilestone").
						AddArgs("id", idStr, "trancheIndex", strconv.Itoa(i)).URL()
					action = ufmt.Sprintf("[Approve](%s)", approveURL)
				}
			}
			ttbl.Append([]string{
				strconv.Itoa(i),
				strconv.FormatInt(tr.UnlockAt, 10),
				formatAmount(tr.Amount, s.Decimals, s.Symbol),
				gate,
				action,
			})
		}
		b.WriteString(ttbl.String())
		b.WriteString("\n\n")
	}

	// Interactive txlink Actions (includes pull-claim after Cancel & permissionless WithdrawFor)
	if s.Status == StatusActive || s.Status == StatusPaused || (s.Status == StatusCanceled && s.WithdrawableAt(now) > 0) {
		b.WriteString("## On-Chain Actions\n\n")
		availStr := formatAmount(s.WithdrawableAt(now), s.Decimals, s.Symbol)
		b.WriteString(ufmt.Sprintf("- [Withdraw Max — Recipient (%s)](%s)\n", availStr, txlink.NewLink("WithdrawMax").AddArgs("id", idStr).URL()))
		b.WriteString(ufmt.Sprintf("- [Withdraw For Recipient — Permissionless Cranker (%s)](%s)\n", availStr, txlink.NewLink("WithdrawFor").AddArgs("id", idStr).URL()))
		if s.Pausable && s.Status == StatusActive {
			b.WriteString(ufmt.Sprintf("- [Pause Stream (Sender)](%s)\n", txlink.NewLink("Pause").AddArgs("id", idStr).URL()))
		}
		if s.Pausable && s.Status == StatusPaused {
			b.WriteString(ufmt.Sprintf("- [Resume Stream (Sender)](%s)\n", txlink.NewLink("Resume").AddArgs("id", idStr).URL()))
		}
		if s.Cancelable && (s.Status == StatusActive || s.Status == StatusPaused) {
			b.WriteString(ufmt.Sprintf("- [Cancel & Refund Unvested (Pull-Safe, Sender)](%s)\n", txlink.NewLink("Cancel").AddArgs("id", idStr).URL()))
		}
	}

	res.Write(b.String())
}

func renderUser(res *mux.ResponseWriter, req *mux.Request) {
	addrStr := req.GetVar("addr")
	addr := address(addrStr)
	now := time.Now().Unix()
	base := realmRelPath()

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Streams for `%s`\n\n", addrStr))
	b.WriteString(renderNav())

	renderSection := func(title string, ids []uint64) {
		b.WriteString("## " + title + "\n\n")
		if len(ids) == 0 {
			b.WriteString("_None_\n\n")
			return
		}
		tbl := mdtable.Table{Headers: []string{"ID", "Curve", "Status", "Counterparty", "Deposit", "Withdrawable", "Action"}}
		for i := len(ids) - 1; i >= 0; i-- {
			s := mustGetStream(ids[i])
			idStr := strconv.FormatUint(s.ID, 10)
			cp := s.Sender
			if title == "Outgoing (Sender)" {
				cp = s.Recipient
			}
			action := "-"
			if s.WithdrawableAt(now) > 0 {
				fn := "WithdrawFor"
				if title == "Incoming (Recipient)" {
					fn = "WithdrawMax"
				}
				action = ufmt.Sprintf("[%s](%s)", fn, txlink.NewLink(fn).AddArgs("id", idStr).URL())
			}
			tbl.Append([]string{
				ufmt.Sprintf("[#%s](%s:stream/%s)", idStr, base, idStr),
				s.Spec.Kind.String(),
				s.Status.String(),
				shortAddr(cp),
				formatAmount(s.Spec.Deposit, s.Decimals, s.Symbol),
				formatAmount(s.WithdrawableAt(now), s.Decimals, s.Symbol),
				action,
			})
		}
		b.WriteString(tbl.String())
		b.WriteString("\n\n")
	}

	prefix := addr.String() + "/"
	renderSection("Incoming (Recipient)", listStreamIDsByPrefix(recipientIndex, prefix))
	renderSection("Outgoing (Sender)", listStreamIDsByPrefix(senderIndex, prefix))

	res.Write(b.String())
}

func renderUnlockCalendar(res *mux.ResponseWriter, req *mux.Request) {
	assetKey := strings.TrimPrefix(req.Path, "lock/")
	if assetKey == "" || assetKey == "lock" {
		assetKey = NativeDenom
	}
	base := realmRelPath()

	cal := GetUnlockCalendar(assetKey)
	ok, auditMsg := VerifyAccounting(cal.AssetKey)
	badge := "PASS"
	if !ok {
		badge = "FAIL"
	}

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Proof-of-Lock & Unlock Calendar — %s\n\n", cal.Symbol))
	b.WriteString(renderNav())

	// Quick switcher across all tracked assets
	if assetAudits.Size() > 1 {
		b.WriteString("**Switch Asset:** ")
		first := true
		assetAudits.Iterate("", "", func(_ string, val any) bool {
			a := val.(*AssetAudit)
			if !first {
				b.WriteString(" · ")
			}
			first = false
			b.WriteString(ufmt.Sprintf("[%s](%s:lock/%s)", a.Symbol, base, a.AssetKey))
			return false
		})
		b.WriteString("\n\n")
	}

	b.WriteString(ufmt.Sprintf(
		"**Asset Key:** `%s` | **Active Locked Streams:** `%d` | **Total Locked:** **%s** | **Solvency:** `%s` (`%s`)\n\n",
		cal.AssetKey, cal.ActiveStreams, formatAmount(cal.TotalLocked, cal.Decimals, cal.Symbol), badge, auditMsg,
	))

	tbl := mdtable.Table{Headers: []string{"Horizon", "Scheduled Unlock", "Share of Locked"}}
	addRow := func(label string, amt int64) {
		var bps int64
		if cal.TotalLocked > 0 {
			bps = flowcurve.MulDiv(amt, BpsScale, cal.TotalLocked)
		}
		tbl.Append([]string{
			label,
			formatAmount(amt, cal.Decimals, cal.Symbol),
			"`" + renderProgressBar(bps, 12) + "`",
		})
	}
	addRow("Claimable Now", cal.ClaimableNow)
	addRow("Next 24 Hours", cal.Next24h)
	addRow("Days 2 – 7", cal.Next7d)
	addRow("Days 8 – 30", cal.Next30d)
	addRow("Days 31 – 90", cal.Next90d)
	addRow("Beyond 90 Days / Gated", cal.Beyond90d)

	b.WriteString(tbl.String())
	b.WriteString("\n")
	res.Write(b.String())
}

func renderAudit(res *mux.ResponseWriter, _ *mux.Request) {
	var b strings.Builder
	b.WriteString("# Flowrail v2 — Live O(1) Solvency & Conservation Audit\n\n")
	b.WriteString("Verifies `ActiveLocked == TotalDeposited - TotalWithdrawn - TotalRefunded` and `LiveCustodyBalance >= ActiveLocked` in constant `O(1)` gas per asset.\n\n")
	b.WriteString(renderNav())

	if assetAudits.Size() == 0 {
		b.WriteString("_No assets tracked yet._\n")
		res.Write(b.String())
		return
	}

	tbl := mdtable.Table{
		Headers: []string{"Asset", "Deposited", "Withdrawn", "Refunded", "Locked", "Live Balance", "Verification"},
	}
	assetAudits.Iterate("", "", func(_ string, val any) bool {
		a := val.(*AssetAudit)
		_, msg := VerifyAccounting(a.AssetKey)
		liveBal := LiveCustodyBalance(a.AssetKey)
		tbl.Append([]string{
			a.Symbol,
			formatAmount(a.TotalDeposited, a.Decimals, a.Symbol),
			formatAmount(a.TotalWithdrawn, a.Decimals, a.Symbol),
			formatAmount(a.TotalRefunded, a.Decimals, a.Symbol),
			formatAmount(a.ActiveLocked, a.Decimals, a.Symbol),
			formatAmount(liveBal, a.Decimals, a.Symbol),
			msg,
		})
		return false
	})
	b.WriteString(tbl.String())
	b.WriteString("\n")
	res.Write(b.String())
}

func renderJSON(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write("```json\n" + GetStatsJSON() + "\n```\n")
}
