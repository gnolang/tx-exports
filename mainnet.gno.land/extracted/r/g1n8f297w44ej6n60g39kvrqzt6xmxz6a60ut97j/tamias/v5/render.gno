package tamias

import (
	"strconv"
	"strings"

	"gno.land/p/g1n8f297w44ej6n60g39kvrqzt6xmxz6a60ut97j/tamias/policy/v2"
)

// Render serves the realm's pages on gnoweb:
//
//	""                    totals and every job
//	"job/<id>"            one job: money, agents, payees, recent decisions
//	"job/<id>/pay/<seq>"  one decision in full, with every check's result
//	"agent/<addr>"        one agent's record across jobs
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "" || path == "/":
		return renderHome()
	case len(parts) == 2 && parts[0] == "owner":
		if a := address(parts[1]); a.IsValid() {
			return renderOwner(a)
		}
	case len(parts) == 2 && parts[0] == "agent":
		if a := address(parts[1]); a.IsValid() {
			return renderAgent(a)
		}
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
				if seq >= 1 && seq <= j.Seq {
					return "# Decision #" + strconv.FormatUint(seq, 10) + " (compacted)\n\n[Job " + idStr(j.ID) +
						"](:job/" + idStr(j.ID) + ")\n\nThis older decision was compacted to keep the job's history " +
						"bounded. Its receipt (state, payee, amount) is kept and still answers replays: read it " +
						"with `Receipt(job, agent, op)`.\n"
				}
			}
		}
	}
	return "# Not found\n\n[Back to Tamias](/r/g1n8f297w44ej6n60g39kvrqzt6xmxz6a60ut97j/tamias/v5)\n"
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
	var agents, decisions, refusals int
	var paid int64
	jobs.Iterate("", "", func(_ string, v any) bool {
		j := v.(*Job)
		agents += j.Agents.Size()
		decisions += int(j.Seq)
		refusals += j.Refusals
		paid += j.Spent
		return false
	})
	b.WriteString("**" + strconv.Itoa(jobs.Size()) + "** jobs · **" + strconv.Itoa(agents) + "** agent seats · **" +
		strconv.Itoa(decisions) + "** decisions recorded (**" + strconv.Itoa(refusals) + "** refused) · **" +
		gnot(paid) + "** paid to payees\n\n")
	b.WriteString("Jobs are not listed here. An owner finds theirs at `:owner/<address>`.\n")
	return b.String()
}

// maxOwnerRows bounds the owner page, so its cost doesn't grow with history.
const maxOwnerRows = 50

// renderOwner lists one owner's jobs, newest first, from the byOwner index:
// no other owner's job is read.
func renderOwner(o address) string {
	var b strings.Builder
	b.WriteString("# Jobs of `" + o.String() + "`\n\n")
	prefix := o.String() + "/"
	n := 0
	byOwner.ReverseIterate(prefix, prefix+"~", func(_ string, v any) bool {
		j := v.(*Job)
		if n == 0 {
			b.WriteString("| Job | Title | Status | Budget | Spent | Refusals |\n|---|---|---|---|---|---|\n")
		}
		b.WriteString("| [" + idStr(j.ID) + "](:job/" + idStr(j.ID) + ") | " + esc(j.Title) + " | " + j.Status +
			" | " + gnot(j.Params.Budget) + " | " + gnot(j.Spent) + " | " + strconv.Itoa(j.Refusals) + " |\n")
		n++
		return n >= maxOwnerRows
	})
	if n == 0 {
		b.WriteString("No jobs for this owner.\n")
	}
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
		b.WriteString("| " + agentLink(a.Addr) + " | " + esc(a.Label) + " | " + gnot(a.Lim.Max) + " | " +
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
	b.WriteString("\n## Latest decisions\n\n")
	if j.Seq >= uint64(maxDecisions) {
		b.WriteString("**" + HistoryFull + "**: this job has stored " + strconv.Itoa(maxDecisions) +
			" decisions and takes no new payments. Its owner can still approve held payments and close it " +
			"(the unspent deposit is refunded), then open a new job.\n\n")
	}
	if j.Compacted > 0 {
		b.WriteString(strconv.Itoa(j.Compacted) + " older decisions compacted; receipts kept.\n\n")
	}
	// "When" is last so readers that take the first six columns by position keep working.
	b.WriteString("| # | | Agent | Payee | Amount | Reason | When (unix) |\n|---|---|---|---|---|---|---|\n")
	n := 0
	j.Payments.ReverseIterate("", "", func(_ string, v any) bool {
		x := v.(*Payment)
		seq := strconv.FormatUint(x.Seq, 10)
		b.WriteString("| [" + seq + "](:job/" + idStr(j.ID) + "/pay/" + seq + ") | " + mark(x.State) + " | " +
			short(x.Agent) + " | " + short(x.Payee) + " | " + gnot(x.Amount) + " | " + x.Reason + " | " +
			strconv.FormatInt(x.At, 10) + " |\n")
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
	row("Agent", agentLink(p.Agent))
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
	writeChecks(&b, p)
	return b.String()
}

func agentLink(a address) string { return "[`" + a.String() + "`](:agent/" + a.String() + ")" }

// checkMeaning says what passing each check means. A function, not a
// package map, so it adds no stored realm state.
func checkMeaning(code string) string {
	switch code {
	case policy.JobNotActive:
		return "the job is active (not paused or closed)"
	case policy.JobExpired:
		return "the job has not expired"
	case policy.AgentNotInJob:
		return "the caller is an agent of this job"
	case policy.AgentRevoked:
		return "neither the agent nor any agent above it is revoked"
	case policy.InvalidAmount:
		return "the amount is positive"
	case policy.PayeeNotAllowed:
		return "the payee is on the job's list"
	case policy.PerTxCapExceeded:
		return "within the per-payment cap"
	case policy.AgentLimitExceeded:
		return "within what is left of the agent's limit"
	case policy.CategoryBudgetExceeded:
		return "within what is left of the category budget"
	case policy.JobBudgetExceeded:
		return "within what is left of the job budget"
	case policy.JobUnderfunded:
		return "covered by the deposit not yet committed"
	case policy.RateLimited:
		return "room in the rate window"
	}
	return ""
}

// writeChecks shows every rule's result for a stored decision. Nothing extra
// is stored for this: the checks run in a fixed order and the first failure
// is the reason, so for a refusal every earlier check passed and later ones
// never ran; anything stored that was not refused passed all of them.
func writeChecks(b *strings.Builder, p *Payment) {
	codes := policy.Codes()
	failAt := -1
	if p.State == Denied {
		for i, c := range codes {
			if c == p.Reason {
				failAt = i
			}
		}
	}
	b.WriteString("\n## Checks\n\nRun in this order when the agent asked; the first failure is the reason.\n\n")
	b.WriteString("| # | Result | Check | Means |\n|---|---|---|---|\n")
	for i, c := range codes {
		res := "✅ passed"
		if failAt >= 0 && i == failAt {
			res = "❌ failed"
		} else if failAt >= 0 && i > failAt {
			res = "· not checked"
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + res + " | `" + c + "` | " + checkMeaning(c) + " |\n")
	}
	then := ""
	switch {
	case p.State == Denied && failAt < 0:
		then = "refused with `" + p.Reason + "`: too many payments were already waiting for approval."
	case p.State == Paid && p.DecidedBy == "":
		then = "paid in the same transaction."
	case p.State == Paid:
		then = "held for approval, then approved. Job expiry, revocation, the payee, the rules version, the deposit " +
			"and the rate window were checked again when the coins left."
	case p.State == Pending:
		then = "held, waiting for an approver."
	case p.State == Rejected:
		then = "held, then rejected: `" + p.Reason + "`."
	case p.State == Expired:
		then = "held, then not approved in time."
	}
	if then != "" {
		b.WriteString("\nThen: " + then + "\n")
	}
}

// agentScan bounds how many of each job's latest decisions the agent page
// reads, so the page stays cheap however long a job's history is.
const agentScan = 200

func renderAgent(a address) string {
	var b strings.Builder
	b.WriteString("# Agent `" + a.String() + "`\n\n")
	var rows strings.Builder
	var spent int64
	n := 0
	jobs.ReverseIterate("", "", func(_ string, v any) bool {
		j := v.(*Job)
		ag := j.agent(a)
		if ag == nil {
			return false
		}
		n++
		spent += ag.Spent
		role := "added by the owner"
		if ag.Parent != "" {
			role = "helper of `" + short(ag.Parent) + "`"
		}
		status := j.Status
		if j.revoked(ag) {
			status = "revoked"
		}
		rows.WriteString("| [" + idStr(j.ID) + "](:job/" + idStr(j.ID) + ") | " + esc(j.Title) + " | " + esc(ag.Label) +
			" | " + role + " | " + gnot(ag.Lim.Max) + " | " + gnot(ag.Lim.Used) + " | " + gnot(ag.Spent) + " | " + status + " |\n")
		return false
	})
	if n == 0 {
		b.WriteString("This address is not an agent of any job. Refusals of callers that are not agents are not stored.\n")
		return b.String()
	}
	b.WriteString("Agent of **" + strconv.Itoa(n) + "** job(s) · paid out **" + gnot(spent) + "** in total\n\n")
	b.WriteString("| Job | Title | Label | Role | Limit | Used | Spent | Status |\n|---|---|---|---|---|---|---|---|\n")
	b.WriteString(rows.String())
	b.WriteString("\n## Latest decisions\n\n| Job | # | | Payee | Amount | Reason | When (unix) |\n|---|---|---|---|---|---|---|\n")
	shown := 0
	jobs.ReverseIterate("", "", func(_ string, v any) bool {
		j := v.(*Job)
		if j.agent(a) == nil {
			return false
		}
		read := 0
		j.Payments.ReverseIterate("", "", func(_ string, pv any) bool {
			x := pv.(*Payment)
			read++
			if x.Agent == a {
				seq := strconv.FormatUint(x.Seq, 10)
				b.WriteString("| " + idStr(j.ID) + " | [" + seq + "](:job/" + idStr(j.ID) + "/pay/" + seq + ") | " +
					mark(x.State) + " | " + short(x.Payee) + " | " + gnot(x.Amount) + " | " + x.Reason + " | " +
					strconv.FormatInt(x.At, 10) + " |\n")
				shown++
			}
			return shown >= 20 || read >= agentScan
		})
		return shown >= 20
	})
	b.WriteString("\nThe latest 20, from each job's latest " + strconv.Itoa(agentScan) + " decisions.\n")
	return b.String()
}
