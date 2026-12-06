package hourglass

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g163vla4kt6wd2aghv0qwyazjuvtw30npuy92yk7/curves"
	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

var router *mux.Router

func initRouter() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("stream/{id}", renderStreamDetail)
	router.HandleFunc("curves", renderCurveGallery)
	router.HandleFunc("address/{addr}", renderAddressPortfolio)
}

// Render serves the native gnoweb interface for Hourglass.
func Render(path string) string {
	return router.Render(path)
}

func relativeRealmPrefix() string {
	idx := strings.Index(realmPath, "/")
	if idx == -1 {
		return ""
	}
	return realmPath[idx:]
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	height, now := runtimeInfo()
	bal := VaultBalance()
	liab := TrackedLiability()
	solvent := bal >= liab
	prefix := relativeRealmPrefix()

	var b strings.Builder
	b.WriteString(md.H1("Hourglass — Programmable Vesting Curves"))
	b.WriteString("Trustless native `ugnot` streaming & multi-shape vesting vault on **Gno.land (`onyx-1`)** powered by reusable integer-exact curve engine `curves`.\n\n")

	if solvent {
		b.WriteString(ufmt.Sprintf("> [!TIP]\n> **Vault Verified Solvent** · Block `#%d` · Vault Balance `%s GNOT` >= Tracked Liability `%s GNOT`\n\n",
			height, curves.FormatGNOT(bal), curves.FormatGNOT(liab)))
	} else {
		b.WriteString(ufmt.Sprintf("> [!WARNING]\n> **Vault Accounting Mismatch** · Balance `%s GNOT` vs Liability `%s GNOT`\n\n",
			curves.FormatGNOT(bal), curves.FormatGNOT(liab)))
	}

	// Quick navigation buttons
	createURL := txlink.NewLink("CreateStream").
		AddArgs("recipient", "g1...", "startOffsetSec", "0", "cliffOffsetSec", "0", "durationSec", "3600", "shape", "linear", "steps", "0", "cancelable", "true", "label", "Contributor Stream").
		SetSend("1000000ugnot").
		URL()
	b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Create Stream" variant="success" /> `, createURL))
	b.WriteString(ufmt.Sprintf(`<gno-button href="%s:curves" label="Compare 4 Curve Shapes" variant="info outline" />`, prefix))
	b.WriteString("\n\n")

	// 3-column KPI overview
	col1 := md.H3("Locked TVL") + "\n" +
		md.Bold(curves.FormatGNOT(liab)+" GNOT") + "\n\n" +
		ufmt.Sprintf("`%d ugnot` tracked\n", liab)
	col2 := md.H3("Streams") + "\n" +
		md.Bold(ufmt.Sprintf("%d Active", activeCount)) + ufmt.Sprintf(" / %d Total\n\n", totalStreams) +
		"4 Shapes: Linear · Stepped · Backloaded · Frontloaded\n"
	col3 := md.H3("Cumulative Flow") + "\n" +
		ufmt.Sprintf("Deposited: **%s GNOT**\n\n", curves.FormatGNOT(totalDeposited)) +
		ufmt.Sprintf("Withdrawn: `%s` · Refunded: `%s`\n", curves.FormatGNOT(totalWithdrawn), curves.FormatGNOT(totalRefunded))

	b.WriteString(md.Columns([]string{col1, col2, col3}, false))
	b.WriteString("\n")

	// Recent streams table
	b.WriteString(md.H2("Active & Recent Streams"))
	if totalStreams == 0 {
		b.WriteString("_No streams created yet. Use the form below or click **Create Stream** to lock your first programmable curve._\n\n")
	} else {
		tbl := mdtable.Table{
			Headers: []string{"ID", "Label", "Curve", "Total (GNOT)", "Progress", "Status", "View"},
		}
		count := 0
		streams.ReverseIterate("", "", func(_ string, v any) bool {
			if count >= 25 {
				return true
			}
			s := v.(*Stream)
			effNow := now
			if s.Canceled {
				effNow = s.CanceledAt
			}
			bps := s.Schedule.ProgressBps(effNow)
			pct := curves.FormatBps(bps)
			status := formatStatusBadge(s.StatusAt(now))
			link := md.Link("Inspect", ufmt.Sprintf("%s:stream/%d", prefix, s.ID))
			tbl.Append([]string{
				ufmt.Sprintf("#%d", s.ID),
				sanitize.TableCell(s.Label),
				curves.ShapeLabel(s.Schedule.Shape, s.Schedule.Steps),
				curves.FormatGNOT(s.Schedule.Total),
				pct,
				status,
				link,
			})
			count++
			return false
		})
		b.WriteString(tbl.String())
		b.WriteString("\n")
	}

	// Interactive gnoweb <gno-form>
	b.WriteString(`<gno-details summary="Create a New Vesting Stream (gnoweb Form)">` + "\n\n")
	b.WriteString("Attach `ugnot` with `-send` when executing the generated `gnokey` command (for example `-send 5000000ugnot` = 5 GNOT).\n\n")
	b.WriteString(`<gno-form exec="CreateStream">` + "\n")
	b.WriteString(`<gno-input name="recipient" type="text" placeholder="g1..." description="Recipient Gno address" required="true" />` + "\n")
	b.WriteString(`<gno-input name="startOffsetSec" type="number" value="0" description="Start delay in seconds (0 = immediately)" required="true" />` + "\n")
	b.WriteString(`<gno-input name="cliffOffsetSec" type="number" value="0" description="Cliff delay in seconds after start (0 = no cliff)" required="true" />` + "\n")
	b.WriteString(`<gno-input name="durationSec" type="number" value="3600" description="Total vesting duration in seconds" required="true" />` + "\n")
	b.WriteString(`<gno-select name="shape" value="linear" selected="true" description="Unlock curve shape" />` + "\n")
	b.WriteString(`<gno-select name="shape" value="stepped" />` + "\n")
	b.WriteString(`<gno-select name="shape" value="backloaded" />` + "\n")
	b.WriteString(`<gno-select name="shape" value="frontloaded" />` + "\n")
	b.WriteString(`<gno-input name="steps" type="number" value="4" description="Tranche count (2-120, used for stepped shape)" />` + "\n")
	b.WriteString(`<gno-input name="cancelable" type="text" value="true" description="true = cancelable payroll, false = irrevocable grant" required="true" />` + "\n")
	b.WriteString(`<gno-input name="label" type="text" placeholder="Core Contributor Q1 Vesting" description="Optional stream label (max 80 chars)" />` + "\n")
	b.WriteString("</gno-form>\n\n")
	b.WriteString("</gno-details>\n")

	res.Write(b.String())
}

func renderStreamDetail(res *mux.ResponseWriter, req *mux.Request) {
	rawID := req.GetVar("id")
	id, err := strconv.ParseUint(rawID, 10, 64)
	if err != nil {
		res.Write(md.H2("Invalid Stream ID") + "\nExpected a numeric stream ID.")
		return
	}
	s, ok := getStream(id)
	if !ok {
		res.Write(md.H2(ufmt.Sprintf("Stream #%d Not Found", id)))
		return
	}

	now := time.Now().Unix()
	prefix := relativeRealmPrefix()
	vested := s.VestedAt(now)
	claimable := s.ClaimableAt(now)
	remaining := s.RemainingLocked()
	refundable := s.RefundableIfCanceledAt(now)
	status := s.StatusAt(now)

	var b strings.Builder
	b.WriteString(md.Link("<- Back to Vault", prefix) + "\n\n")
	b.WriteString(md.H1(ufmt.Sprintf("Stream #%d — %s", s.ID, sanitize.InlineText(s.Label))))
	b.WriteString(ufmt.Sprintf("Status: **%s** · Curve: **%s** · Mode: **%s**\n\n",
		formatStatusBadge(status),
		curves.ShapeLabel(s.Schedule.Shape, s.Schedule.Steps),
		formatCancelMode(s.Cancelable),
	))

	// On-chain vector SVG curve via gno.land/p/nt/svg/v0
	b.WriteString(curves.RenderCurveSVG(s.Schedule, now, s.Withdrawn, s.CanceledAt, ufmt.Sprintf("#%d %s", s.ID, s.Label)))
	b.WriteString("\n\n")

	// Action buttons
	idStr := strconv.FormatUint(s.ID, 10)
	if claimable > 0 {
		wURL := txlink.NewLink("Withdraw").AddArgs("id", idStr).URL()
		b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Withdraw %s GNOT" variant="success" /> `, wURL, curves.FormatGNOT(claimable)))
	}
	if !s.Canceled && now < s.Schedule.End {
		topURL := txlink.NewLink("TopUp").AddArgs("id", idStr).SetSend("1000000ugnot").URL()
		b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Top Up (+1 GNOT)" variant="info outline" /> `, topURL))
	}
	if !s.Settled {
		trURL := txlink.NewLink("TransferRecipient").AddArgs("id", idStr, "newRecipient", "g1...").URL()
		b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Transfer Recipient" variant="outline" /> `, trURL))
	}
	if s.Cancelable && !s.Canceled && now < s.Schedule.End {
		cURL := txlink.NewLink("Cancel").AddArgs("id", idStr).URL()
		b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Cancel Stream" variant="caution outline" />`, cURL))
	}
	b.WriteString("\n\n")

	// Two-column detail cards
	left := md.H3("Accounting") + "\n" +
		ufmt.Sprintf("- **Total Locked:** `%s GNOT` (`%d ugnot`)\n", curves.FormatGNOT(s.Schedule.Total), s.Schedule.Total) +
		ufmt.Sprintf("- **Vested Now:** `%s GNOT`\n", curves.FormatGNOT(vested)) +
		ufmt.Sprintf("- **Withdrawn:** `%s GNOT`\n", curves.FormatGNOT(s.Withdrawn)) +
		ufmt.Sprintf("- **Claimable Now:** **%s GNOT**\n", curves.FormatGNOT(claimable)) +
		ufmt.Sprintf("- **Vault Locked Remainder:** `%s GNOT`\n", curves.FormatGNOT(remaining)) +
		ufmt.Sprintf("- **Refundable if Canceled Now:** `%s GNOT`\n", curves.FormatGNOT(refundable))

	senderLink := md.Link(shortAddr(s.Sender), ufmt.Sprintf("%s:address/%s", prefix, s.Sender.String()))
	recipLink := md.Link(shortAddr(s.Recipient), ufmt.Sprintf("%s:address/%s", prefix, s.Recipient.String()))
	cliffStr := "None"
	if s.Schedule.NormalizedCliff() > s.Schedule.Start {
		cliffStr = time.Unix(s.Schedule.NormalizedCliff(), 0).UTC().Format(time.RFC3339)
	}
	right := md.H3("Schedule & Parties") + "\n" +
		ufmt.Sprintf("- **Sender:** %s (`%s`)\n", senderLink, s.Sender.String()) +
		ufmt.Sprintf("- **Recipient:** %s (`%s`)\n", recipLink, s.Recipient.String()) +
		ufmt.Sprintf("- **Start:** `%s`\n", time.Unix(s.Schedule.Start, 0).UTC().Format(time.RFC3339)) +
		ufmt.Sprintf("- **Cliff:** `%s`\n", cliffStr) +
		ufmt.Sprintf("- **End:** `%s`\n", time.Unix(s.Schedule.End, 0).UTC().Format(time.RFC3339)) +
		ufmt.Sprintf("- **Duration:** `%s`\n", curves.FormatDuration(s.Schedule.End-s.Schedule.Start))
	if s.Canceled {
		right += ufmt.Sprintf("- **Canceled At:** `%s` (Locked `%s GNOT` for recipient)\n",
			time.Unix(s.CanceledAt, 0).UTC().Format(time.RFC3339),
			curves.FormatGNOT(s.VestedAtCancel),
		)
	}

	b.WriteString(md.Columns([]string{left, right}, false))
	res.Write(b.String())
}

func renderCurveGallery(res *mux.ResponseWriter, _ *mux.Request) {
	prefix := relativeRealmPrefix()
	const (
		demoStart int64 = 1_700_000_000
		demoDur   int64 = 30 * 86400
		demoNow   int64 = demoStart + 18*86400 // 60% elapsed
		demoTotal int64 = 10_000_000           // 10 GNOT
	)

	var b strings.Builder
	b.WriteString(md.Link("<- Back to Vault", prefix) + "\n\n")
	b.WriteString(md.H1("Programmable Vesting Curves Gallery"))
	b.WriteString("All four curves below are rendered live on-chain via `gno.land/p/nt/svg/v0` at **60% elapsed time** (`10 GNOT`, 30-day window) using exact 128-bit/192-bit integer arithmetic.\n\n")

	cards := []struct {
		title string
		desc  string
		sched curves.Schedule
		w     int64
	}{
		{
			title: "Linear + 20% Cliff",
			desc:  "Classic continuous payroll stream with a 6-day initial cliff lock.",
			sched: curves.Schedule{Total: demoTotal, Start: demoStart, Cliff: demoStart + 6*86400, End: demoStart + demoDur, Shape: curves.ShapeLinear},
			w:     3_000_000,
		},
		{
			title: "Stepped (6 Tranches)",
			desc:  "Discrete staircase unlock ideal for monthly or milestone-style tranches.",
			sched: curves.Schedule{Total: demoTotal, Start: demoStart, Cliff: demoStart, End: demoStart + demoDur, Shape: curves.ShapeStepped, Steps: 6},
			w:     3_333_333,
		},
		{
			title: "Backloaded (t^2 Convex)",
			desc:  "Slow early release accelerating near completion — strong contributor retention.",
			sched: curves.Schedule{Total: demoTotal, Start: demoStart, Cliff: demoStart, End: demoStart + demoDur, Shape: curves.ShapeBackloaded},
			w:     1_500_000,
		},
		{
			title: "Frontloaded (Concave)",
			desc:  "Faster upfront liquidity tapering smoothly — ideal for grant kickoffs.",
			sched: curves.Schedule{Total: demoTotal, Start: demoStart, Cliff: demoStart, End: demoStart + demoDur, Shape: curves.ShapeFrontloaded},
			w:     5_000_000,
		},
	}

	cols := make([]string, 0, len(cards))
	for _, card := range cards {
		svgImg := curves.RenderCurveSVG(card.sched, demoNow, card.w, 0, card.title)
		cols = append(cols, md.H3(card.title)+"\n"+card.desc+"\n\n"+svgImg+"\n")
	}
	b.WriteString(md.ColumnsN(cols, 2, false))
	res.Write(b.String())
}

func renderAddressPortfolio(res *mux.ResponseWriter, req *mux.Request) {
	rawAddr := strings.TrimSpace(req.GetVar("addr"))
	addr := address(rawAddr)
	prefix := relativeRealmPrefix()

	var b strings.Builder
	b.WriteString(md.Link("<- Back to Vault", prefix) + "\n\n")
	if !addr.IsValid() {
		b.WriteString(md.H2("Invalid Gno Address") + "\nExpected a valid `g1...` address.")
		res.Write(b.String())
		return
	}

	now := time.Now().Unix()
	b.WriteString(md.H1("Portfolio — " + shortAddr(addr)))
	b.WriteString(ufmt.Sprintf("Full address: `%s`\n\n", addr.String()))

	renderList := func(title string, treePrefix string, isRecipient bool) {
		b.WriteString(md.H2(title))
		tbl := mdtable.Table{
			Headers: []string{"ID", "Label", "Curve", "Total (GNOT)", "Claimable", "Status", "Link"},
		}
		targetTree := bySender
		if isRecipient {
			targetTree = byRecipient
		}
		startKey := treePrefix + "/"
		endKey := treePrefix + "0"
		rows := 0
		targetTree.ReverseIterate(startKey, endKey, func(_ string, v any) bool {
			s, ok := getStream(v.(uint64))
			if !ok {
				return false
			}
			tbl.Append([]string{
				ufmt.Sprintf("#%d", s.ID),
				sanitize.TableCell(s.Label),
				curves.ShapeLabel(s.Schedule.Shape, s.Schedule.Steps),
				curves.FormatGNOT(s.Schedule.Total),
				curves.FormatGNOT(s.ClaimableAt(now)),
				formatStatusBadge(s.StatusAt(now)),
				md.Link("Open", ufmt.Sprintf("%s:stream/%d", prefix, s.ID)),
			})
			rows++
			return rows >= 30
		})
		if rows == 0 {
			b.WriteString("_None._\n\n")
		} else {
			b.WriteString(tbl.String() + "\n")
		}
	}

	renderList("Incoming Streams (Recipient)", addr.String(), true)
	renderList("Outgoing Streams (Sender)", addr.String(), false)
	res.Write(b.String())
}

func formatStatusBadge(status string) string {
	switch status {
	case "streaming":
		return "STREAMING"
	case "cliff_locked":
		return "CLIFF LOCKED"
	case "scheduled":
		return "SCHEDULED"
	case "completed":
		return "COMPLETED"
	case "settled":
		return "SETTLED"
	case "canceled_claimable":
		return "CANCELED (CLAIMABLE)"
	case "canceled_settled":
		return "CANCELED (SETTLED)"
	default:
		return strings.ToUpper(status)
	}
}

func formatCancelMode(cancelable bool) string {
	if cancelable {
		return "Cancelable Payroll"
	}
	return "Irrevocable Grant"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}
