package streamkeep

import (
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g13e4z0e3dqmnujt3g5gvdwvt2ewema3wzn3r8fr/streammath"
)

func getRealmAddr() address {
	if realmAddr != "" {
		return realmAddr
	}
	return ""
}

func getRealmPkgPath() string {
	if realmPkgPath != "" {
		return realmPkgPath
	}
	return "gno.land/r/g13e4z0e3dqmnujt3g5gvdwvt2ewema3wzn3r8fr/streamkeep"
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 14 {
		return s
	}
	return s[:6] + "..." + s[len(s)-4:]
}

func Render(path string) string {
	now := time.Now().Unix()

	if strings.HasPrefix(path, "?stream=") || strings.HasPrefix(path, "stream/") {
		raw := strings.TrimPrefix(path, "?stream=")
		raw = strings.TrimPrefix(raw, "stream/")
		id, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || id <= 0 || id > int64(len(streams)) {
			return "# StreamKeep\n\nStream not found. [← Back to StreamKeep](streamkeep)"
		}
		return renderStreamDetail(streams[id-1], now)
	}

	if path == "?tab=events" || path == "events" {
		return renderEventsPage()
	}

	if strings.HasPrefix(path, "?addr=") || strings.HasPrefix(path, "addr/") {
		raw := strings.TrimPrefix(path, "?addr=")
		raw = strings.TrimPrefix(raw, "addr/")
		return renderAddressPage(address(strings.TrimSpace(raw)), now)
	}

	return renderHome(now)
}

func renderHome(now int64) string {
	rb := banker.NewReadonlyBanker()
	vaultBal := rb.GetCoin(getRealmAddr(), "ugnot")

	active := 0
	irrevocable := 0
	for _, s := range streams {
		if !s.Canceled && s.WithdrawnUgnot < s.TotalUgnot {
			active++
		}
		if !s.Canceled && !s.Cancelable {
			irrevocable++
		}
	}

	var sb strings.Builder
	sb.WriteString("# StreamKeep — Real-Time GNOT Payment Streaming & Cliff Vesting\n\n")
	sb.WriteString("On-chain per-second treasury payroll, contributor vesting with cliff locks, and pro-rata cancellation settlement.\n\n")
	sb.WriteString("`Chain: " + runtime.ChainID() + "` · `Vault Locked: " + streammath.FormatGNOT(vaultBal) + "` · ")
	sb.WriteString("[Activity Feed](streamkeep?tab=events) · [Actions (`$help`)](streamkeep$help)\n\n")

	sb.WriteString("## Protocol Metrics\n\n")
	sb.WriteString("| Vault Balance | Total Deposited | Total Streamed | Total Refunded | Active Streams | Irrevocable |\n")
	sb.WriteString("|---|---|---|---|---|---|\n")
	sb.WriteString("| **" + streammath.FormatGNOT(vaultBal) + "** | " + streammath.FormatGNOT(totalDepositedUgnot) + " | " + streammath.FormatGNOT(totalWithdrawnUgnot) + " | " + streammath.FormatGNOT(totalRefundedUgnot) + " | " + strconv.Itoa(active) + " / " + strconv.Itoa(len(streams)) + " | " + strconv.Itoa(irrevocable) + " |\n\n")

	sb.WriteString("## Live Streams\n\n")
	if len(streams) == 0 {
		sb.WriteString("_No streams created yet. Call `CreateStream` via `$help` or `gnokey` with attached `ugnot`._\n\n")
	} else {
		sb.WriteString("| ID | Label | Flow | Total | Progress | Claimable | Status |\n")
		sb.WriteString("|---|---|---|---|---|---|---|\n")
		for i := len(streams) - 1; i >= 0; i-- {
			s := streams[i]
			evalAt := now
			if s.Canceled && s.CanceledAt > 0 {
				evalAt = s.CanceledAt
			}
			vested := streammath.CalcVested(s.TotalUgnot, s.StartTime, s.CliffTime, s.EndTime, evalAt)
			if s.Canceled {
				vested = s.WithdrawnUgnot
			}
			claimable := int64(0)
			if !s.Canceled {
				claimable = streammath.CalcWithdrawable(s.TotalUgnot, s.WithdrawnUgnot, s.StartTime, s.CliffTime, s.EndTime, now)
			}
			bps := streammath.ProgressBps(s.TotalUgnot, vested)
			bar := streammath.RenderBar(bps, 8)
			idStr := strconv.FormatInt(s.ID, 10)
			sb.WriteString("| [#" + idStr + "](streamkeep?stream=" + idStr + ") | " + s.Label + " | `" + shortAddr(s.Sender) + "` → `" + shortAddr(s.Recipient) + "` | " + streammath.FormatGNOT(s.TotalUgnot) + " | `" + bar + "` | " + streammath.FormatGNOT(claimable) + " | **" + streamStatus(s, now) + "** |\n")
		}
		sb.WriteByte('\n')
	}

	sb.WriteString("## Quick CLI Examples\n\n")
	sb.WriteString("```bash\n")
	sb.WriteString("# Create a 2 GNOT 14-day cancelable stream (requires attached ugnot)\n")
	sb.WriteString("gnokey maketx call -pkgpath " + getRealmPkgPath() + " -func CreateStream \\\n")
	sb.WriteString("  -args <recipient_g1> -args \"Payroll\" -args 0 -args 0 -args 1209600 -args true -send 2000000ugnot -broadcast <key>\n\n")
	sb.WriteString("# Claim all vested ugnot (pass 0 for max claimable)\n")
	sb.WriteString("gnokey maketx call -pkgpath " + getRealmPkgPath() + " -func Withdraw -args 1 -args 0 -broadcast <recipient_key>\n")
	sb.WriteString("```\n")
	return sb.String()
}

func renderStreamDetail(s *Stream, now int64) string {
	evalAt := now
	if s.Canceled && s.CanceledAt > 0 {
		evalAt = s.CanceledAt
	}
	vested := streammath.CalcVested(s.TotalUgnot, s.StartTime, s.CliffTime, s.EndTime, evalAt)
	if s.Canceled {
		vested = s.WithdrawnUgnot
	}
	claimable := int64(0)
	if !s.Canceled {
		claimable = streammath.CalcWithdrawable(s.TotalUgnot, s.WithdrawnUgnot, s.StartTime, s.CliffTime, s.EndTime, now)
	}
	bps := streammath.ProgressBps(s.TotalUgnot, vested)

	mode := "Cancelable (sender can terminate with pro-rata split)"
	if !s.Cancelable {
		mode = "Irrevocable (locked guarantee)"
	}

	idStr := strconv.FormatInt(s.ID, 10)
	var sb strings.Builder
	sb.WriteString("# Stream #" + idStr + ": " + s.Label + "\n\n")
	sb.WriteString("[← All Streams](streamkeep) · [Sender Streams](streamkeep?addr=" + string(s.Sender) + ") · [Recipient Streams](streamkeep?addr=" + string(s.Recipient) + ")\n\n")
	sb.WriteString("**Status:** `" + streamStatus(s, now) + "` · **Progress:** `" + streammath.RenderBar(bps, 16) + "`\n\n")
	sb.WriteString("| Field | Value |\n")
	sb.WriteString("|---|---|\n")
	sb.WriteString("| Sender | `" + string(s.Sender) + "` |\n")
	sb.WriteString("| Recipient | `" + string(s.Recipient) + "` |\n")
	sb.WriteString("| Total Locked | **" + streammath.FormatGNOT(s.TotalUgnot) + "** |\n")
	sb.WriteString("| Withdrawn | " + streammath.FormatGNOT(s.WithdrawnUgnot) + " |\n")
	sb.WriteString("| Claimable Now | **" + streammath.FormatGNOT(claimable) + "** |\n")
	sb.WriteString("| Refunded on Cancel | " + streammath.FormatGNOT(s.RefundedUgnot) + " |\n")
	sb.WriteString("| Policy | " + mode + " |\n")
	sb.WriteString("| Window (Unix sec) | Start `" + strconv.FormatInt(s.StartTime, 10) + "` → Cliff `" + strconv.FormatInt(s.CliffTime, 10) + "` → End `" + strconv.FormatInt(s.EndTime, 10) + "` |\n\n")
	return sb.String()
}

func renderAddressPage(target address, now int64) string {
	var sb strings.Builder
	sb.WriteString("# Streams for `" + string(target) + "`\n\n")
	sb.WriteString("[← Back to StreamKeep](streamkeep)\n\n")
	found := 0
	for i := len(streams) - 1; i >= 0; i-- {
		s := streams[i]
		if s.Sender == target || s.Recipient == target {
			role := "Sender"
			if s.Recipient == target {
				role = "Recipient"
			}
			idStr := strconv.FormatInt(s.ID, 10)
			sb.WriteString("- **[#" + idStr + " " + s.Label + "](streamkeep?stream=" + idStr + ")** (" + role + ") — " + streammath.FormatGNOT(s.TotalUgnot) + " · `" + streamStatus(s, now) + "`\n")
			found++
		}
	}
	if found == 0 {
		sb.WriteString("_No streams found for this address._\n")
	}
	return sb.String()
}

func renderEventsPage() string {
	var sb strings.Builder
	sb.WriteString("# StreamKeep Audit Activity\n\n")
	sb.WriteString("[← Back to StreamKeep](streamkeep)\n\n")
	if len(events) == 0 {
		sb.WriteString("_No events recorded yet._\n")
		return sb.String()
	}
	sb.WriteString("| Event | Stream | Actor | Amount | Details |\n")
	sb.WriteString("|---|---|---|---|---|\n")
	for i := len(events) - 1; i >= 0; i-- {
		ev := events[i]
		sid := strconv.FormatInt(ev.StreamID, 10)
		sb.WriteString("| `" + ev.Kind + "` | [#" + sid + "](streamkeep?stream=" + sid + ") | `" + shortAddr(ev.Actor) + "` | " + streammath.FormatGNOT(ev.AmountUgnot) + " | " + ev.Note + " |\n")
	}
	return sb.String()
}
