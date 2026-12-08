package stagepay

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

var (
	webPath    string  // e.g. /r/g1.../stagepay/v2
	escrowAddr address // this realm's address, which holds the escrow
)

func init(cur realm) {
	webPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
	escrowAddr = cur.Address()
}

// Render serves the gnoweb pages:
//
//	""            overview and latest deals
//	"deal/<id>"   one deal with its milestones and history
//	"user/<addr>" every deal an address takes part in
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "deal/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "deal/"))
		if err != nil {
			return "# Not found\n\nDeal ids are numbers."
		}
		v := deals.Get(dealKey(id))
		if v == nil {
			return ufmt.Sprintf("# Not found\n\nThere is no deal %d.", id)
		}
		return renderDeal(v.(*Deal))
	case strings.HasPrefix(path, "user/"):
		return renderUser(address(strings.TrimPrefix(path, "user/")))
	}
	return "# Not found"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Stagepay\n\n")
	b.WriteString("Milestone escrow for freelance work, paid in GNOT.\n\n")
	b.WriteString("A client funds every milestone up front. The worker delivers and submits each one. ")
	b.WriteString("The client approves it, asks for changes or opens a dispute. ")
	b.WriteString("If the client goes quiet, payment releases itself when the review window ends. ")
	b.WriteString("If the worker goes quiet, the client takes undelivered milestones back after the deadline. ")
	b.WriteString("An optional arbiter settles disputes with a percentage split.\n\n")
	b.WriteString(ufmt.Sprintf("**Deals:** %d | **In escrow:** %s | **Paid to workers:** %s | **Refunded to clients:** %s\n\n",
		lastID, fmtGNOT(escrowed), fmtGNOT(paidOut), fmtGNOT(refunded)))
	b.WriteString("## Latest deals\n\n")
	if lastID == 0 {
		b.WriteString("No deals yet.\n\n")
	} else {
		b.WriteString("| Deal | Title | Status | Milestones | Value |\n|---|---|---|---|---|\n")
		shown := 0
		for id := lastID; id >= 1 && shown < 20; id-- {
			v := deals.Get(dealKey(id))
			if v == nil {
				continue
			}
			b.WriteString(dealRow(v.(*Deal)))
			shown++
		}
		b.WriteString("\n")
	}
	b.WriteString("## How to use it\n\n")
	b.WriteString("Open a deal (client), attaching the total with `-send`:\n\n")
	b.WriteString("```\ngnokey maketx call -pkgpath gno.land" + webPath + " -func OpenDeal \\\n")
	b.WriteString("  -args <worker> -args <arbiter or empty> -args \"Logo design\" \\\n")
	b.WriteString("  -args \"Sketches:2000000,Final files:3000000\" -args 1440 -args 20160 \\\n")
	b.WriteString("  -send 5000000ugnot -gas-fee 1000000ugnot -gas-wanted 20000000 \\\n")
	b.WriteString("  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n```\n\n")
	b.WriteString("Then `Accept`, `Submit`, `Approve`, `RequestChanges`, `ReleaseAfterReview`, `Dispute`, `Resolve`, `Reclaim`, `StepDown`. ")
	b.WriteString("Milestone numbers in calls start at 0. Each deal page lists the calls that make sense next.\n\n")
	b.WriteString("Look up your deals at `" + webPath + ":user/<your address>`.\n")
	return b.String()
}

func dealRow(d *Deal) string {
	var total int64
	settled := 0
	for _, m := range d.Milestones {
		total += m.Amount
		if m.Status == MsPaid || m.Status == MsSplit || m.Status == MsRefunded {
			settled++
		}
	}
	return ufmt.Sprintf("| [#%d](%s:deal/%d) | %s | %s | %d/%d settled | %s |\n",
		d.ID, webPath, d.ID, esc(d.Title), d.Status, settled, len(d.Milestones), fmtGNOT(total))
}

func renderDeal(d *Deal) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Deal #%d: %s\n\n", d.ID, esc(d.Title)))
	b.WriteString(ufmt.Sprintf("**Status:** %s\n\n", d.Status))
	b.WriteString(ufmt.Sprintf("- Client: [%s](%s:user/%s)\n", d.Client, webPath, d.Client))
	b.WriteString(ufmt.Sprintf("- Worker: [%s](%s:user/%s)\n", d.Worker, webPath, d.Worker))
	if d.Arbiter != "" {
		b.WriteString(ufmt.Sprintf("- Arbiter: [%s](%s:user/%s)\n", d.Arbiter, webPath, d.Arbiter))
	} else {
		b.WriteString("- Arbiter: none (disputes are off)\n")
	}
	b.WriteString(ufmt.Sprintf("- Review window: %s\n", fmtDur(d.ReviewWindow)))
	b.WriteString(ufmt.Sprintf("- Deadline for delivery: %s\n", fmtTime(d.Deadline)))
	b.WriteString(ufmt.Sprintf("- Opened: %s\n\n", fmtTime(d.Created)))

	b.WriteString("## Milestones\n\n| # | Milestone | Amount | Status | Detail |\n|---|---|---|---|---|\n")
	now := time.Now().Unix()
	for i, m := range d.Milestones {
		detail := ""
		switch m.Status {
		case MsSubmitted:
			if now < m.ReviewDue {
				detail = "review until " + fmtTime(m.ReviewDue)
			} else {
				detail = "review ended; anyone can release"
			}
			if m.Note != "" {
				detail += "; note: " + esc(m.Note)
			}
		case MsPaid:
			detail = "paid " + fmtGNOT(m.ToWorker)
		case MsSplit:
			detail = ufmt.Sprintf("%s to worker, %s to client", fmtGNOT(m.ToWorker), fmtGNOT(m.ToClient))
		case MsRefunded:
			detail = "refunded " + fmtGNOT(m.ToClient)
		case MsDisputed:
			detail = "waiting for the arbiter"
		}
		b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %s |\n", i, esc(m.Title), fmtGNOT(m.Amount), m.Status, detail))
	}
	b.WriteString("\n")

	if next := nextSteps(d, now); next != "" {
		b.WriteString("## What can happen next\n\n" + next + "\n")
	}

	b.WriteString("## History\n\n")
	for _, e := range d.History {
		who := ""
		if e.By != "" {
			who = " (" + shortAddr(e.By) + ")"
		}
		b.WriteString(ufmt.Sprintf("- %s%s: %s\n", fmtTime(e.At), who, esc(e.Text)))
	}
	return b.String()
}

func nextSteps(d *Deal, now int64) string {
	var b strings.Builder
	switch d.Status {
	case DealOpen:
		b.WriteString(ufmt.Sprintf("- Worker: `Accept(%d)`\n- Client: `Cancel(%d)` for a full refund\n", d.ID, d.ID))
	case DealActive:
		for i, m := range d.Milestones {
			switch m.Status {
			case MsPending:
				b.WriteString(ufmt.Sprintf("- Worker: `Submit(%d, %d, note)` to deliver %s\n", d.ID, i, esc(m.Title)))
			case MsSubmitted:
				if now < m.ReviewDue {
					b.WriteString(ufmt.Sprintf("- Client: `Approve(%d, %d)` or `RequestChanges(%d, %d, note)`\n", d.ID, i, d.ID, i))
				} else {
					b.WriteString(ufmt.Sprintf("- Anyone: `ReleaseAfterReview(%d, %d)` pays the worker\n", d.ID, i))
				}
			case MsDisputed:
				b.WriteString(ufmt.Sprintf("- Arbiter: `Resolve(%d, %d, workerPercent)`\n", d.ID, i))
			}
		}
		if now >= d.Deadline {
			b.WriteString(ufmt.Sprintf("- Client: `Reclaim(%d)` takes back undelivered milestones\n", d.ID))
		}
	}
	return b.String()
}

func renderUser(addr address) string {
	if !addr.IsValid() {
		return "# Not found\n\nThat is not a valid address."
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Deals for %s\n\n", addr))
	v := byUser.Get(addr.String())
	if v == nil {
		b.WriteString("No deals yet.\n")
		return b.String()
	}
	b.WriteString("| Deal | Title | Role | Status | Milestones | Value |\n|---|---|---|---|---|---|\n")
	ids := v.([]int)
	for i := len(ids) - 1; i >= 0; i-- {
		d := mustGet(ids[i])
		role := "arbiter"
		if d.Client == addr {
			role = "client"
		} else if d.Worker == addr {
			role = "worker"
		}
		row := dealRow(d)
		// insert the role column after the title
		cells := strings.SplitN(row, " | ", 3)
		b.WriteString(cells[0] + " | " + cells[1] + " | " + role + " | " + cells[2])
	}
	return b.String()
}

// fmtGNOT renders ugnot as GNOT with up to 6 decimals.
func fmtGNOT(u int64) string {
	whole := u / 1_000_000
	frac := u % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := padLeft(strconv.FormatInt(frac, 10), 6)
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func fmtTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}

// fmtDur renders a window given in seconds.
func fmtDur(secs int64) string {
	mins := secs / 60
	switch {
	case mins%(60*24) == 0:
		return ufmt.Sprintf("%d day(s)", mins/(60*24))
	case mins%60 == 0:
		return ufmt.Sprintf("%d hour(s)", mins/60)
	}
	return ufmt.Sprintf("%d minute(s)", mins)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// esc keeps user text from breaking tables or injecting markup.
func esc(s string) string {
	r := strings.NewReplacer("|", "\\|", "<", "&lt;", ">", "&gt;", "[", "\\[", "]", "\\]", "`", "'", "*", "\\*", "_", "\\_")
	return r.Replace(s)
}

func padLeft(s string, n int) string {
	for len(s) < n {
		s = "0" + s
	}
	return s
}
