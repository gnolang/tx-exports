package streamcask

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/streammath"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

const renderRealm = txlink.Realm(realmPath)

// Render serves native Gno.land gnoweb views:
//   - ""               : Protocol overview dashboard, TVL & latest streams
//   - "stream/<id>"    : Stream detail card, progress bar, sparkline & txlink actions
//   - "address/<addr>" : Portfolio view of incoming & outgoing streams for an address
//   - "json"           : Machine-readable JSON snapshot of stats and latest streams
func Render(path string) string {
	clean := strings.Trim(path, "/")
	if clean == "" {
		return renderHome()
	}
	if clean == "json" {
		return renderJSONSnapshot()
	}

	parts := strings.Split(clean, "/")
	if len(parts) == 2 {
		switch parts[0] {
		case "stream":
			id, err := strconv.ParseUint(parts[1], 10, 64)
			if err != nil {
				return renderNotFound("Invalid stream ID: " + parts[1])
			}
			return renderStreamDetail(id)
		case "address":
			return renderAddressPortfolio(parts[1])
		}
	}

	return renderNotFound("Unknown route: " + clean)
}

func renderHome() string {
	now := time.Now().Unix()
	vaultBal := banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(realmPath), Denom)
	solvency := "SOLVENT"
	if vaultBal < vaultLiability {
		solvency = "DEFICIT"
	}

	var sb strings.Builder
	sb.WriteString("# StreamCask — Per-Second `ugnot` Streaming & Cliff Vesting\n\n")
	sb.WriteString("> Composable payroll, DAO contributor grants, and atomic zero-dust prorated streaming on **Gno.land**.\n")
	sb.WriteString("> Pure math package: `gno.land/p/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/streammath`\n\n")

	sb.WriteString("## Protocol Vault Metrics\n\n")
	sb.WriteString("| Metric | Value |\n")
	sb.WriteString("|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| Active / Total Streams | **%d** active / %d total |\n", activeStreams, totalStreams))
	sb.WriteString(ufmt.Sprintf("| Vault Locked Liability (TVL) | **%s** (`%d ugnot`) |\n", streammath.FormatUgnot(vaultLiability), vaultLiability))
	sb.WriteString(ufmt.Sprintf("| Actual Vault Balance | **%s** (`%d ugnot`) — **%s** |\n", streammath.FormatUgnot(vaultBal), vaultBal, solvency))
	sb.WriteString(ufmt.Sprintf("| Cumulative Stream Volume | %s (`%d ugnot`) |\n", streammath.FormatUgnot(totalVolumeUgnot), totalVolumeUgnot))
	sb.WriteString(ufmt.Sprintf("| Cumulative Withdrawn | %s |\n", streammath.FormatUgnot(totalWithdrawnUgnot)))
	sb.WriteString(ufmt.Sprintf("| Cumulative Refunded on Cancel | %s |\n\n", streammath.FormatUgnot(totalRefundedUgnot)))

	createURL := renderRealm.NewLink("CreateStream").
		AddArgs(
			"recipient", "g1...",
			"startTime", strconv.FormatInt(now, 10),
			"cliffTime", strconv.FormatInt(now, 10),
			"endTime", strconv.FormatInt(now+3600, 10),
			"steps", "0",
			"cancelable", "true",
			"title", "Contributor Payroll",
		).
		SetSend("1000000ugnot").
		URL()
	sb.WriteString(ufmt.Sprintf("[+ Tap New Stream](%s) | [Raw JSON Snapshot](:json)\n\n", createURL))

	sb.WriteString("## Recent Streams\n\n")
	if streamsByID.Size() == 0 {
		sb.WriteString("_No streams created yet. Tap the first cask using `CreateStream` above._\n")
		return sb.String()
	}

	sb.WriteString("| ID | Title | Schedule | Deposit | Progress | Status |\n")
	sb.WriteString("|---:|---|---|---:|---|---|\n")
	streamsByID.ReverseIterateByOffset(0, 25, func(_ string, v any) bool {
		s := v.(*Stream)
		title := s.Title
		if title == "" {
			title = ufmt.Sprintf("Stream #%d", s.ID)
		}
		vested := s.VestedAt(now)
		bar := streammath.RenderBar(vested, s.Deposit, 12)
		kind := streammath.ScheduleKind(s.StartTime, s.CliffTime, s.Steps)
		sb.WriteString(ufmt.Sprintf(
			"| [#%d](:stream/%d) | %s | %s | %s | `%s` | **%s** |\n",
			s.ID, s.ID, title, kind, streammath.FormatUgnot(s.Deposit), bar, s.Status(now),
		))
		return false
	})

	return sb.String()
}

func renderStreamDetail(id uint64) string {
	raw := streamsByID.Get(seqid.ID(id).String())
	if raw == nil {
		return renderNotFound(ufmt.Sprintf("Stream #%d not found.", id))
	}
	s := raw.(*Stream)
	now := time.Now().Unix()
	vested := s.VestedAt(now)
	withdrawable := s.WithdrawableAt(now)
	remaining := s.Remaining()
	bar := streammath.RenderBar(vested, s.Deposit, 24)
	spark := streammath.RenderSparkline(s.Deposit, s.StartTime, s.CliffTime, s.EndTime, s.Steps, now, 20)
	kind := streammath.ScheduleKind(s.StartTime, s.CliffTime, s.Steps)

	title := s.Title
	if title == "" {
		title = ufmt.Sprintf("Stream #%d", s.ID)
	}

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Stream #%d — %s\n\n", s.ID, title))
	sb.WriteString("[← Back to Dashboard](:)\n\n")
	sb.WriteString(ufmt.Sprintf("**Status:** `%s` · **Schedule:** `%s` · **Cancelable:** `%t`\n\n", s.Status(now), kind, s.Cancelable))
	sb.WriteString(ufmt.Sprintf("Vesting Progress: `%s`\n\n", bar))
	sb.WriteString(ufmt.Sprintf("Vesting Curve (`|` = now): `%s`\n\n", spark))

	sb.WriteString("## Accounting\n\n")
	sb.WriteString("| Field | Value |\n")
	sb.WriteString("|---|---|\n")
	sb.WriteString(ufmt.Sprintf("| Sender | [%s](:address/%s) |\n", s.Sender, s.Sender))
	sb.WriteString(ufmt.Sprintf("| Recipient | [%s](:address/%s) |\n", s.Recipient, s.Recipient))
	sb.WriteString(ufmt.Sprintf("| Deposited | **%s** (`%d ugnot`) |\n", streammath.FormatUgnot(s.Deposit), s.Deposit))
	sb.WriteString(ufmt.Sprintf("| Vested Now | %s (`%d ugnot`) |\n", streammath.FormatUgnot(vested), vested))
	sb.WriteString(ufmt.Sprintf("| Already Withdrawn | %s (`%d ugnot`) |\n", streammath.FormatUgnot(s.Withdrawn), s.Withdrawn))
	sb.WriteString(ufmt.Sprintf("| Withdrawable Now | **%s** (`%d ugnot`) |\n", streammath.FormatUgnot(withdrawable), withdrawable))
	sb.WriteString(ufmt.Sprintf("| Locked Remaining | %s (`%d ugnot`) |\n", streammath.FormatUgnot(remaining), remaining))
	if s.Canceled {
		sb.WriteString(ufmt.Sprintf("| Refunded to Sender | %s (`%d ugnot`) |\n", streammath.FormatUgnot(s.Refunded), s.Refunded))
	}
	sb.WriteString(ufmt.Sprintf("| Emission Rate | `%d ugnot/sec` |\n", s.RatePerSecondUgnot()))
	sb.WriteString(ufmt.Sprintf("| Window (Unix) | Start `%d` · Cliff `%d` · End `%d` · Steps `%d` |\n\n", s.StartTime, s.CliffTime, s.EndTime, s.Steps))

	if !s.Canceled && !s.Completed {
		idStr := strconv.FormatUint(s.ID, 10)
		withdrawURL := renderRealm.NewLink("Withdraw").AddArgs("streamID", idStr, "amount", "0").URL()
		topUpURL := renderRealm.NewLink("TopUp").AddArgs("streamID", idStr).SetSend("1000000ugnot").URL()
		transferURL := renderRealm.NewLink("TransferRecipient").AddArgs("streamID", idStr, "newRecipient", "g1...").URL()

		sb.WriteString("## On-Chain Actions (`txlink`)\n\n")
		sb.WriteString(ufmt.Sprintf("- [Withdraw Available (%s)](%s)\n", streammath.FormatUgnot(withdrawable), withdrawURL))
		sb.WriteString(ufmt.Sprintf("- [Top Up Stream (+1 GNOT)](%s)\n", topUpURL))
		sb.WriteString(ufmt.Sprintf("- [Transfer Recipient](%s)\n", transferURL))
		if s.Cancelable {
			cancelURL := renderRealm.NewLink("Cancel").AddArgs("streamID", idStr).URL()
			sb.WriteString(ufmt.Sprintf("- [Cancel & Settle Prorated](%s)\n", cancelURL))
		}
	}

	return sb.String()
}

func renderAddressPortfolio(addr string) string {
	now := time.Now().Unix()

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Portfolio — `%s`\n\n", addr))
	sb.WriteString("[← Back to Dashboard](:)\n\n")

	sb.WriteString("## Incoming Streams (Recipient)\n\n")
	inCount, totalClaimable := renderIndexedTable(&sb, &recipientIndex, addr, now)
	if inCount == 0 {
		sb.WriteString("_No incoming streams for this address._\n\n")
	} else {
		sb.WriteString(ufmt.Sprintf("\n**Total Claimable Now:** %s (`%d ugnot`)\n\n", streammath.FormatUgnot(totalClaimable), totalClaimable))
	}

	sb.WriteString("## Outgoing Streams (Sender)\n\n")
	outCount, _ := renderIndexedTable(&sb, &senderIndex, addr, now)
	if outCount == 0 {
		sb.WriteString("_No outgoing streams for this address._\n")
	}

	return sb.String()
}

func renderIndexedTable(sb *strings.Builder, idx *avl.Tree, addr string, now int64) (int, int64) {
	startKey := addr + "/"
	endKey := addr + "0"

	count := 0
	var totalWithdrawable int64
	var rows strings.Builder

	idx.ReverseIterate(startKey, endKey, func(_ string, v any) bool {
		if count >= 25 {
			return true
		}
		id := v.(uint64)
		raw := streamsByID.Get(seqid.ID(id).String())
		if raw == nil {
			return false
		}
		s := raw.(*Stream)
		w := s.WithdrawableAt(now)
		totalWithdrawable += w
		title := s.Title
		if title == "" {
			title = ufmt.Sprintf("Stream #%d", s.ID)
		}
		rows.WriteString(ufmt.Sprintf(
			"| [#%d](:stream/%d) | %s | %s | %s | `%s` | **%s** |\n",
			s.ID, s.ID, title, streammath.FormatUgnot(s.Deposit),
			streammath.FormatUgnot(w), streammath.RenderBar(s.VestedAt(now), s.Deposit, 10), s.Status(now),
		))
		count++
		return false
	})

	if count > 0 {
		sb.WriteString("| ID | Title | Deposit | Claimable | Progress | Status |\n")
		sb.WriteString("|---:|---|---:|---:|---|---|\n")
		sb.WriteString(rows.String())
	}
	return count, totalWithdrawable
}

func renderJSONSnapshot() string {
	return `{"stats":` + GetStatsJSON() + `,"streams":` + ListStreamsJSON(0, 50) + `}`
}

func renderNotFound(msg string) string {
	return "# StreamCask — 404\n\n" + msg + "\n\n[← Return to Dashboard](:)\n"
}
