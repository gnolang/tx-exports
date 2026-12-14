package agentescrow

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Render serves the realm's web pages on gnoweb:
//
//	""          overview: stats, how it works, task list
//	"task/<id>" one task with every milestone
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "task/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "task/"))
		if err != nil || id < 1 || id > len(tasks) {
			return "# Task not found\n\n[Back to all tasks](" + webPath("") + ")\n"
		}
		return renderTask(tasks[id-1])
	}
	return "# 404\n\n[Back to all tasks](" + webPath("") + ")\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# AgentEscrow\n\n")
	b.WriteString("Milestone escrow for work done by AI agents. The payer locks GNOT, the agent delivers ")
	b.WriteString("a hash per milestone, and the realm pays out by the rules below. Nobody, not even the ")
	b.WriteString("deployer, can move escrowed coins any other way.\n\n")

	locked, released, refunded, held, count := Stats()
	b.WriteString("## Totals\n\n")
	b.WriteString("| Tasks | Locked | Released to agents | Refunded to payers | Still in escrow |\n")
	b.WriteString("|---:|---:|---:|---:|---:|\n")
	b.WriteString("| " + strconv.Itoa(count) + " | " + gnot(locked) + " | " + gnot(released) +
		" | " + gnot(refunded) + " | " + gnot(held) + " |\n\n")
	b.WriteString("Current block height: " + strconv.FormatInt(runtime.ChainHeight(), 10) + "\n\n")

	b.WriteString("## How it works\n\n")
	b.WriteString("1. **CreateTask** (payer): lock GNOT, name an agent and an arbiter, set 1-5 milestones with amounts and deadline heights.\n")
	b.WriteString("2. **Deliver** (agent): submit a deliverable hash and an optional proof link before the deadline.\n")
	b.WriteString("3. **Approve** (payer): the milestone is paid to the agent.\n")
	b.WriteString("4. **RefundExpired** (payer): a milestone not delivered by its deadline goes back to the payer.\n")
	b.WriteString("5. **Dispute** (payer or agent), then **Resolve** (arbiter): the arbiter sends 0-100% to the agent, the rest to the payer.\n")
	b.WriteString("6. **ClaimAutoRelease** (agent): if the payer stays silent for " + strconv.FormatInt(ReviewWindow, 10) +
		" blocks after a delivery, the agent collects the milestone.\n\n")

	b.WriteString("## Tasks\n\n")
	if len(tasks) == 0 {
		b.WriteString("No tasks yet.\n")
		return b.String()
	}
	b.WriteString("| # | Title | Amount | Milestones | State |\n")
	b.WriteString("|---:|---|---:|---|---|\n")
	shown := 0
	for i := len(tasks) - 1; i >= 0 && shown < 50; i-- {
		t := tasks[i]
		b.WriteString("| " + strconv.Itoa(t.ID) +
			" | [" + cell(t.Title) + "](" + webPath("task/"+strconv.Itoa(t.ID)) + ")" +
			" | " + gnot(t.Total) +
			" | " + progress(t) +
			" | " + taskState(t) + " |\n")
		shown++
	}
	if len(tasks) > 50 {
		b.WriteString("\nShowing the 50 most recent tasks.\n")
	}
	return b.String()
}

func renderTask(t *Task) string {
	var b strings.Builder
	b.WriteString("# Task #" + strconv.Itoa(t.ID) + ": " + inline(t.Title) + "\n\n")
	b.WriteString("[Back to all tasks](" + webPath("") + ")\n\n")
	if t.Description != "" {
		b.WriteString("> " + inline(t.Description) + "\n\n")
	}
	b.WriteString("| Role | Address |\n|---|---|\n")
	b.WriteString("| Payer | `" + t.Payer.String() + "` |\n")
	b.WriteString("| Agent | `" + t.Agent.String() + "` |\n")
	b.WriteString("| Arbiter | `" + t.Arbiter.String() + "` |\n\n")
	b.WriteString("- **Total locked:** " + gnot(t.Total) + "\n")
	b.WriteString("- **Created at block:** " + strconv.FormatInt(t.CreatedAt, 10) + "\n")
	b.WriteString("- **State:** " + taskState(t) + "\n")
	b.WriteString("- **Current block:** " + strconv.FormatInt(runtime.ChainHeight(), 10) + "\n\n")

	b.WriteString("## Milestones\n\n")
	b.WriteString("| # | Amount | Share | Deadline | Status | Deliverable hash | To agent | To payer |\n")
	b.WriteString("|---:|---:|---:|---:|---|---|---:|---:|\n")
	for i, m := range t.Milestones {
		hash := "-"
		if m.DeliverableHash != "" {
			hash = "`" + m.DeliverableHash + "`"
		}
		b.WriteString("| " + strconv.Itoa(i+1) +
			" | " + gnot(m.Amount) +
			" | " + share(m.Amount, t.Total) +
			" | " + strconv.FormatInt(m.Deadline, 10) +
			" | " + statusLabel(m) +
			" | " + hash +
			" | " + gnot(m.PaidToAgent) +
			" | " + gnot(m.RefundedToPayer) + " |\n")
	}
	b.WriteString("\n")

	for i, m := range t.Milestones {
		if m.Status == StatusPending {
			continue
		}
		b.WriteString("### Milestone " + strconv.Itoa(i+1) + "\n\n")
		b.WriteString("- Delivered at block " + strconv.FormatInt(m.DeliveredAt, 10))
		if m.Status == StatusDelivered {
			b.WriteString("; payer review window ends at block " + strconv.FormatInt(m.DeliveredAt+ReviewWindow, 10))
		}
		b.WriteString("\n")
		if m.ProofURI != "" {
			b.WriteString("- Proof: <" + m.ProofURI + ">\n")
		}
		if m.DisputedBy != "" {
			who := "agent"
			if m.DisputedBy == t.Payer {
				who = "payer"
			}
			b.WriteString("- Disputed by the " + who)
			if m.DisputeNote != "" {
				b.WriteString(": " + inline(m.DisputeNote))
			}
			b.WriteString("\n")
		}
		if m.Status == StatusResolved {
			b.WriteString("- Arbiter ruling: " + strconv.FormatInt(m.AgentSharePct, 10) + "% to the agent\n")
		}
		if m.Status.IsTerminal() {
			b.WriteString("- Closed at block " + strconv.FormatInt(m.ClosedAt, 10) + "\n")
		}
		b.WriteString("\n")
	}
	return b.String()
}

func statusLabel(m *Milestone) string {
	switch m.Status {
	case StatusPending:
		if runtime.ChainHeight() > m.Deadline {
			return "expired, refundable"
		}
		return "pending"
	case StatusReleased:
		if m.AutoReleased {
			return "released (auto)"
		}
		return "released"
	case StatusResolved:
		return "resolved " + strconv.FormatInt(m.AgentSharePct, 10) + "%"
	}
	return m.Status.String()
}

func taskState(t *Task) string {
	if t.IsClosed() {
		return "closed"
	}
	for _, m := range t.Milestones {
		if m.Status == StatusDisputed {
			return "in dispute"
		}
	}
	return "active"
}

func progress(t *Task) string {
	done := 0
	for _, m := range t.Milestones {
		if m.Status.IsTerminal() {
			done++
		}
	}
	return strconv.Itoa(done) + "/" + strconv.Itoa(len(t.Milestones)) + " settled"
}

// gnot formats ugnot as GNOT with up to 6 decimals, using integers only.
func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac+1_000_000, 10)[1:] // zero-padded to 6 digits
		s += "." + strings.TrimRight(f, "0")
	}
	return s + " GNOT"
}

// share formats part/total as a percentage with one decimal (rounded half
// up), integers only. part <= total <= MaxTaskAmount, so part*1000 fits.
func share(part, total int64) string {
	if total <= 0 {
		return "-"
	}
	permille := (part*1000 + total/2) / total
	return strconv.FormatInt(permille/10, 10) + "." + strconv.FormatInt(permille%10, 10) + "%"
}

// webPath returns the gnoweb link for a Render path of this realm.
func webPath(sub string) string {
	p := realmPath
	if i := strings.Index(p, "/"); i >= 0 {
		p = p[i:] // drop the "gno.land" domain
	}
	if sub == "" {
		return p
	}
	return p + ":" + sub
}

// inline makes user text safe for a single markdown line: newlines are
// flattened and markdown control characters are backslash-escaped.
func inline(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '\n' || c == '\r' || c == '\t':
			b.WriteByte(' ')
		case strings.IndexByte("\\`*_{}[]()<>#+-.!|~&", c) >= 0:
			b.WriteByte('\\')
			b.WriteByte(c)
		default:
			b.WriteByte(c)
		}
	}
	return b.String()
}

// cell is inline() for table cells (inline already escapes '|').
func cell(s string) string {
	return inline(s)
}
