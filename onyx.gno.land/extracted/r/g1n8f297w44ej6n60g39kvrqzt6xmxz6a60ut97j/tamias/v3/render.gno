package tamias

import (
	"strconv"
	"strings"
)

// Render serves the realm's pages on gnoweb:
//
//	""                    every job
//	"job/<id>"            one job: money, agents, payees, recent decisions
//	"job/<id>/pay/<seq>"  one decision in full
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "" || path == "/":
		return renderHome()
	case len(parts) == 2 && parts[0] == "job":
		if j := jobFromStr(parts[1]); j != nil {
			return renderJob(j)
		}
	case len(parts) == 4 && parts[0] == "job" && parts[2] == "pay":
		if j := jobFromStr(parts[1]); j != nil {
			if seq, err := strconv.ParseUint(parts[3], 10, 64); err == nil {
				if v := j.Payments.Get(pad(seq)); v != nil {
					return renderPayment(j, v.(*Payment))
				}
			}
		}
	}
	return "# Not found\n\n[Back to Tamias](/r/g1n8f297w44ej6n60g39kvrqzt6xmxz6a60ut97j/tamias/v3)\n"
}

func jobFromStr(s string) *Job {
	id, err := strconv.ParseUint(s, 10, 64)
	if err != nil {
		return nil
	}
	return getJob(id)
}

// esc makes caller-supplied text inert in markdown.
func esc(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '[', ']', '(', ')', '<', '>', '#', '|', '!', '~', '{', '}':
			b.WriteRune('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

func gnot(u int64) string {
	neg := u < 0
	if neg {
		u = -u
	}
	whole := strconv.FormatInt(u/1_000_000, 10)
	frac := strconv.FormatInt(u%1_000_000, 10)
	frac = strings.Repeat("0", 6-len(frac)) + frac
	frac = strings.TrimRight(frac, "0")
	s := whole
	if frac != "" {
		s += "." + frac
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func mark(state string) string {
	switch state {
	case Paid:
		return "✅"
	case Denied, Rejected:
		return "❌"
	case Pending:
		return "⏳"
	case Expired:
		return "⌛"
	}
	return ""
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Tamias\n\nThe treasurer your AI agents answer to. Owners fund a job and set the rules; ")
	b.WriteString("agents ask to pay; every payment and every refusal is recorded here.\n\n")
	bal, owed := Solvency()
	b.WriteString("Realm balance **" + gnot(bal) + "**, owed to jobs **" + gnot(owed) + "**")
	if bal >= owed {
		b.WriteString(" (solvent)\n\n")
	} else {
		b.WriteString(" (**INSOLVENT**)\n\n")
	}
	if jobs.Size() == 0 {
		b.WriteString("No jobs yet.\n")
		return b.String()
	}
	b.WriteString("| Job | Title | Owner | Status | Budget | Spent | Refusals |\n|---|---|---|---|---|---|---|\n")
	jobs.ReverseIterate("", "", func(_ string, v any) bool {
		j := v.(*Job)
		b.WriteString("| [" + idStr(j.ID) + "](:job/" + idStr(j.ID) + ") | " + esc(j.Title) + " | `" + short(j.Owner) + "` | " + j.Status +
			" | " + gnot(j.Params.Budget) + " | " + gnot(j.Spent) + " | " + strconv.Itoa(j.Refusals) + " |\n")
		return false
	})
	return b.String()
}

func renderJob(j *Job) string {
	var b strings.Builder
	b.WriteString("# Job " + idStr(j.ID) + ": " + esc(j.Title) + "\n\n")
	b.WriteString("Owner `" + j.Owner.String() + "` · status **" + j.Status + "** · rules v" +
		strconv.FormatUint(j.PolicyVersion, 10) + "\n\n")
	p := j.Params
	b.WriteString("| Budget | Deposited | Spent | Held | Refunded |\n|---|---|---|---|---|\n")
	b.WriteString("| " + gnot(p.Budget) + " | " + gnot(j.Deposited) + " | " + gnot(j.Spent) + " | " +
		gnot(j.Reserved) + " | " + gnot(j.Refunded) + " |\n\n")
	b.WriteString("Rules: per payment " + capStr(p.PerTxCap))
	if p.WindowSecs > 0 {
		b.WriteString(" · rate " + capStr(p.WindowMax) + " per " + strconv.FormatInt(p.WindowSecs, 10) + "s")
		if p.WindowCount > 0 {
			b.WriteString(", max " + strconv.Itoa(p.WindowCount) + " payments")
		}
	}
	b.WriteString(" · approval: " + p.ApprovalMode)
	if p.ApprovalMode == "above" {
		b.WriteString(" " + gnot(p.Threshold))
	}
	b.WriteString("\n\n## Agents\n\n| Agent | Label | Limit | Used | Spent | |\n|---|---|---|---|---|---|\n")
	j.Agents.Iterate("", "", func(_ string, v any) bool {
		a := v.(*Agent)
		status := ""
		if j.revoked(a) {
			status = "revoked"
		} else if a.Parent != "" {
			status = "helper of " + short(a.Parent)
		}
		b.WriteString("| `" + a.Addr.String() + "` | " + esc(a.Label) + " | " + gnot(a.Lim.Max) + " | " +
			gnot(a.Lim.Used) + " | " + gnot(a.Spent) + " | " + status + " |\n")
		return false
	})
	b.WriteString("\n## Payees\n\n| Payee | Label | Category |\n|---|---|---|\n")
	j.Payees.Iterate("", "", func(_ string, v any) bool {
		py := v.(*Payee)
		if !py.Removed {
			b.WriteString("| `" + py.Addr.String() + "` | " + esc(py.Label) + " | " + esc(py.Category) + " |\n")
		}
		return false
	})
	if j.Categories.Size() > 0 {
		b.WriteString("\n## Categories\n\n| Category | Budget | Used |\n|---|---|---|\n")
		j.Categories.Iterate("", "", func(_ string, v any) bool {
			c := v.(*Category)
			b.WriteString("| " + esc(c.Name) + " | " + capStr(c.Lim.Max) + " | " + gnot(c.Lim.Used) + " |\n")
			return false
		})
	}
	b.WriteString("\n## Latest decisions\n\n| # | | Agent | Payee | Amount | Reason |\n|---|---|---|---|---|---|\n")
	n := 0
	j.Payments.ReverseIterate("", "", func(_ string, v any) bool {
		x := v.(*Payment)
		seq := strconv.FormatUint(x.Seq, 10)
		b.WriteString("| [" + seq + "](:job/" + idStr(j.ID) + "/pay/" + seq + ") | " + mark(x.State) + " | " +
			short(x.Agent) + " | " + short(x.Payee) + " | " + gnot(x.Amount) + " | " + x.Reason + " |\n")
		n++
		return n >= 20
	})
	return b.String()
}

func capStr(v int64) string {
	if v == 0 {
		return "none"
	}
	return gnot(v)
}

func renderPayment(j *Job, p *Payment) string {
	var b strings.Builder
	b.WriteString("# " + mark(p.State) + " " + p.State + "\n\n")
	b.WriteString("[Job " + idStr(j.ID) + "](:job/" + idStr(j.ID) + ") · decision #" + strconv.FormatUint(p.Seq, 10) + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	row := func(k, v string) { b.WriteString("| " + k + " | " + v + " |\n") }
	row("Op", "`"+esc(p.Op)+"`")
	row("Agent", "`"+p.Agent.String()+"`")
	row("Payee", "`"+p.Payee.String()+"`")
	row("Amount", gnot(p.Amount))
	if p.Category != "" {
		row("Category", esc(p.Category))
	}
	if p.Memo != "" {
		row("Memo", esc(p.Memo))
	}
	if p.Reason != "" {
		row("Reason", "**"+p.Reason+"**")
	}
	if p.State == Denied && (p.Max != 0 || p.Left != 0) {
		row("Limit", gnot(p.Max))
		row("Left under it", gnot(p.Left))
	}
	row("Block", strconv.FormatInt(p.Height, 10))
	row("Time (unix)", strconv.FormatInt(p.At, 10))
	row("Rules version", strconv.FormatUint(p.PolicyVersion, 10))
	if p.State == Pending {
		row("Approve before (unix)", strconv.FormatInt(p.ExpiresAt, 10))
	}
	if p.DecidedBy != "" {
		row("Decided by", "`"+p.DecidedBy.String()+"`")
	}
	return b.String()
}
