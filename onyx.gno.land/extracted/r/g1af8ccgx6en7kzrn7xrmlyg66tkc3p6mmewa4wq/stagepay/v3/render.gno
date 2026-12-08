package stagepay

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

var (
	webPath    string  // e.g. /r/g1.../stagepay/v3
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
	b.WriteString("Once the review window ends, anyone can release the payment and the client can no longer send the work back. ")
	b.WriteString("If the worker goes quiet, the client takes undelivered milestones back after the deadline. ")
	b.WriteString("An optional arbiter settles disputes with a percentage split; if the arbiter never answers, anyone can split the milestone 50/50 after the dispute window.\n\n")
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
	b.WriteString("  -args \"Sketches:2000000,Final files:3000000\" -args 1440 -args 20160 -args 10080 \\\n")
	b.WriteString("  -send 5000000ugnot -gas-fee 1000000ugnot -gas-wanted 20000000 \\\n")
	b.WriteString("  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n```\n\n")
	b.WriteString("The three numbers are the review window, the delivery deadline and the arbiter's dispute window, all in minutes. ")
	b.WriteString("Then `Accept`, `Submit`, `Approve`, `RequestChanges`, `ReleaseAfterReview`, `Dispute`, `Resolve`, `SettleStaleDispute`, `Reclaim`, `StepDown`. ")
	b.WriteString("Milestone numbers start at 1, in calls and on the page. Each deal page lists the calls that make sense next.\n\n")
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
		b.WriteString(ufmt.Sprintf("- Arbiter: [%s](%s:user/%s), dispute window %s\n", d.Arbiter, webPath, d.Arbiter, fmtDur(d.DisputeSecs)))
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
		case MsPending:
			if m.Rounds > 0 {
				detail = ufmt.Sprintf("sent back %d of %d times", m.Rounds, maxChangeRounds)
				if d.canSubmit(m, now) {
					detail += "; worker can resubmit until " + fmtTime(maxInt64(d.Deadline, m.ReworkUntil))
				} else {
					detail += "; rework period ended"
				}
			}
		case MsSubmitted:
			if now < m.ReviewDue {
				detail = "review until " + fmtTime(m.ReviewDue)
			} else {
				detail = "review ended; anyone can release"
			}
			if m.Rounds > 0 {
				detail += ufmt.Sprintf("; sent back %d of %d times", m.Rounds, maxChangeRounds)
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
			detail = "waiting for the arbiter until " + fmtTime(m.DisputeDue)
		}
		b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %s |\n", i+1, esc(m.Title), fmtGNOT(m.Amount), m.Status, detail))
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
	line := func(format string, args ...any) { b.WriteString("- " + ufmt.Sprintf(format, args...) + "\n") }
	switch d.Status {
	case DealOpen:
		line("Worker: `Accept(%d)`, or `StepDown(%d)` to decline", d.ID, d.ID)
		line("Client: `Cancel(%d)` for a full refund", d.ID)
		if now >= d.Deadline {
			line("Client: `Reclaim(%d)`, the deadline has passed", d.ID)
		}
	case DealActive:
		reclaim := false
		for i, m := range d.Milestones {
			n := i + 1
			switch m.Status {
			case MsPending:
				if d.canSubmit(m, now) {
					line("Worker: `Submit(%d, %d, note)` to deliver %s", d.ID, n, esc(m.Title))
				}
				if m.Rounds > 0 && d.canSubmit(m, now) && d.Arbiter != "" {
					line("Client or worker: `Dispute(%d, %d, reason)` on %s", d.ID, n, esc(m.Title))
				}
				if d.reclaimable(m, now) {
					reclaim = true
				}
			case MsSubmitted:
				if now < m.ReviewDue {
					if m.Rounds < maxChangeRounds {
						line("Client: `Approve(%d, %d)` or `RequestChanges(%d, %d, note)` before %s", d.ID, n, d.ID, n, fmtTime(m.ReviewDue))
					} else {
						line("Client: `Approve(%d, %d)` before %s (no more change requests on this milestone)", d.ID, n, fmtTime(m.ReviewDue))
					}
					if d.Arbiter != "" {
						line("Client or worker: `Dispute(%d, %d, reason)` before %s", d.ID, n, fmtTime(m.ReviewDue))
					}
				} else {
					line("Anyone: `ReleaseAfterReview(%d, %d)` pays the worker", d.ID, n)
				}
			case MsDisputed:
				if now < m.DisputeDue {
					line("Arbiter: `Resolve(%d, %d, workerPercent)` before %s, then anyone can call `SettleStaleDispute(%d, %d)` for a 50/50 split", d.ID, n, fmtTime(m.DisputeDue), d.ID, n)
				} else {
					line("Anyone: `SettleStaleDispute(%d, %d)` splits 50/50; the arbiter can still `Resolve` first", d.ID, n)
				}
			}
		}
		if reclaim {
			line("Client: `Reclaim(%d)` takes back undelivered milestones", d.ID)
		}
		line("Worker: `StepDown(%d)` leaves the deal and refunds the milestones not yet paid or disputed", d.ID)
	}
	return b.String()
}

func maxInt64(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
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
	r := strings.NewReplacer("\\", "\\\\", "\r\n", " ", "\n", " ", "\r", " ", "|", "\\|", "<", "&lt;", ">", "&gt;", "[", "\\[", "]", "\\]", "`", "'", "*", "\\*", "_", "\\_")
	return r.Replace(s)
}

func padLeft(s string, n int) string {
	for len(s) < n {
		s = "0" + s
	}
	return s
}
