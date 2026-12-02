package flowrail

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowcurve"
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
	router.HandleFunc("audit", renderAudit)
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
	return "[" + strings.Repeat("#", filled) + strings.Repeat("-", width-filled) + ufmt.Sprintf("] %d.%02d%%", bps/100, bps%100)
}

func renderNav() string {
	base := realmRelPath()
	return ufmt.Sprintf("[Dashboard](%s) · [Solvency Audit](%s:audit)\n\n---\n\n", base, base)
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	now := time.Now().Unix()
	base := realmRelPath()

	var b strings.Builder
	b.WriteString("# Flowrail — Programmable Token Streaming & Vesting\n\n")
	b.WriteString("Multi-asset (`ugnot` + GRC20) continuous streaming, cliff vesting, milestone tranches, DAO batch payroll, and composable stream splitting on Gno.land.\n\n")
	b.WriteString(renderNav())

	// Protocol Overview
	var activeCount int
	streams.Iterate("", "", func(_ string, val any) bool {
		if val.(*Stream).Status == StatusActive {
			activeCount++
		}
		return false
	})

	b.WriteString(ufmt.Sprintf(
		"**Total Streams:** `%d` | **Active:** `%d` | **Custody Address:** `%s` | **Block Time:** `%d`\n\n",
		nextStreamID, activeCount, realmAddr.String(), now,
	))

	// Asset TVL summary
	if assetAudits.Size() > 0 {
		b.WriteString("## Protocol Treasury & Live Solvency\n\n")
		atbl := mdtable.Table{
			Headers: []string{"Asset", "Streams", "Total Deposited", "Total Withdrawn", "Active Locked", "Solvency"},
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
				badge,
			})
			return false
		})
		b.WriteString(atbl.String())
		b.WriteString("\n\n")
	}

	// Recent streams table
	b.WriteString("## Recent Streams\n\n")
	if nextStreamID == 0 {
		b.WriteString("_No streams created yet. Call `CreateLinear`, `CreateCliff`, `CreateExponential`, `CreateTranche`, or `BatchCreateLinear` to start streaming._\n")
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
				ufmt.Sprintf("%d.%02d%%", s.ProgressBps(now)/100, s.ProgressBps(now)%100),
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
		b.WriteString(ufmt.Sprintf("_Split child of [Stream #%d](%s:stream/%d)_\n\n", s.ParentID, base, s.ParentID))
	}

	b.WriteString(ufmt.Sprintf("**Progress:** `%s`\n\n", renderProgressBar(s.ProgressBps(now), 24)))

	// Metadata table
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
	tbl.Append([]string{"Policies", ufmt.Sprintf("Cancelable=%t | Pausable=%t | Transferable=%t", s.Cancelable, s.Pausable, s.Transferable)})
	b.WriteString(tbl.String())
	b.WriteString("\n\n")

	// On-chain ASCII Vesting Curve
	b.WriteString("## Live Vesting Curve\n\n```text\n")
	b.WriteString(flowcurve.RenderASCII(s.Spec, now, 36, 7))
	b.WriteString("\n```\n\n")

	// Milestone tranches table if CurveTranche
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

	// Interactive txlink Actions
	if s.Status == StatusActive || s.Status == StatusPaused {
		b.WriteString("## On-Chain Actions\n\n")
		withdrawURL := txlink.NewLink("WithdrawMax").AddArgs("id", idStr).URL()
		b.WriteString(ufmt.Sprintf("- [Withdraw Max (%s)](%s)\n", formatAmount(s.WithdrawableAt(now), s.Decimals, s.Symbol), withdrawURL))
		if s.Pausable && s.Status == StatusActive {
			b.WriteString(ufmt.Sprintf("- [Pause Stream (Sender)](%s)\n", txlink.NewLink("Pause").AddArgs("id", idStr).URL()))
		}
		if s.Pausable && s.Status == StatusPaused {
			b.WriteString(ufmt.Sprintf("- [Resume Stream (Sender)](%s)\n", txlink.NewLink("Resume").AddArgs("id", idStr).URL()))
		}
		if s.Cancelable {
			b.WriteString(ufmt.Sprintf("- [Cancel & Settle Stream (Sender)](%s)\n", txlink.NewLink("Cancel").AddArgs("id", idStr).URL()))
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
			if title == "Incoming (Recipient)" && s.WithdrawableAt(now) > 0 {
				action = ufmt.Sprintf("[Withdraw](%s)", txlink.NewLink("WithdrawMax").AddArgs("id", idStr).URL())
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

func renderAudit(res *mux.ResponseWriter, _ *mux.Request) {
	var b strings.Builder
	b.WriteString("# Flowrail — Live On-Chain Solvency & Accounting Audit\n\n")
	b.WriteString("Verifies `ActiveLocked == TotalDeposited - TotalWithdrawn - TotalRefunded == Sum(stream.RemainingLocked)` and `LiveCustodyBalance >= ActiveLocked` for every asset.\n\n")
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
