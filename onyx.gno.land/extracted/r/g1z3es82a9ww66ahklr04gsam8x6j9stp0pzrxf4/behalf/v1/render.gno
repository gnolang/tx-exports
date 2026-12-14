package behalf

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/a2a/v1"
	"gno.land/p/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/policy/v1"
	"gno.land/p/moul/txlink/v0"
	"gno.land/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/agents/v1"
)

const (
	openHoldLines = 20 // open holds listed per grant
	// openHoldScan bounds the holds a grant page visits: the root's buckets
	// also hold settled holds and every descendant's holds.
	openHoldScan = 128
	grantLines   = 20 // newest grants listed on the overview
)

// Hold keys and task ids are validToken strings joined by '/' or '.': they
// need no URL escaping in links and cannot break out of a code span.
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderOverview()
	case len(parts) == 2 && parts[0] == "grant":
		if g := grantArg(parts[1]); g != nil {
			return renderGrant(g)
		}
	case len(parts) == 3 && parts[0] == "grant" && parts[2] == "approvals":
		if g := grantArg(parts[1]); g != nil {
			return renderApprovals(g)
		}
	case len(parts) == 4 && parts[0] == "hold" && parts[3] == "receipt.json":
		key := parts[1] + "/" + parts[2]
		if h := getHold(key); h != nil {
			return receiptJSON(key, h)
		}
	case len(parts) == 4 && parts[0] == "hold" && parts[3] == "receipt":
		key := parts[1] + "/" + parts[2]
		if h := getHold(key); h != nil {
			return renderReceipt(key, h)
		}
	case len(parts) == 2 && parts[0] == "task":
		if p := preByTask(parts[1]); p != nil {
			return approvalTask(parts[1], p).PaymentJSON(p.Payee, p.Amount)
		}
	case len(parts) == 3 && parts[0] == "task" && parts[2] == "view":
		if p := preByTask(parts[1]); p != nil {
			return renderTask(parts[1], p)
		}
	}
	return "not found"
}

func grantArg(s string) *Grant {
	id, err := strconv.ParseUint(s, 10, 64)
	if err != nil {
		return nil
	}
	return getGrant(id)
}

func realmLink(sub string) string {
	return "/r/" + strings.TrimPrefix(agents.BehalfPath, "gno.land/r/") + ":" + sub
}

func grantLink(id uint64) string {
	return "[" + u64(id) + "](" + realmLink("grant/"+u64(id)) + ")"
}

func u64(v uint64) string { return strconv.FormatUint(v, 10) }

func bar(used, total int64) string {
	const width = 10
	n := 0
	if total > 0 && used > 0 {
		n = int(used * width / total)
		if used >= total || n > width {
			n = width
		}
	}
	return "`[" + strings.Repeat("#", n) + strings.Repeat("-", width-n) + "] " + a2a.GNOT(used) + "/" + a2a.GNOT(total) + " GNOT`"
}

// code renders s as an inline code span, or "" for an empty s.
func code(s string) string {
	if s == "" {
		return ""
	}
	s = strings.ReplaceAll(s, "`", "'")
	s = strings.ReplaceAll(s, "\n", " ")
	return "`" + strings.ReplaceAll(s, "\r", " ") + "`"
}

// who renders an address as g1abcd…wxyz linking to its /u/ page and a realm
// path as its last two segments linking to the realm; anything else is
// escaped text.
func who(s string) string {
	if isRealmPayee(s) && policy.ValidPayee(s) {
		label := s
		if segs := strings.Split(s, "/"); len(segs) > 4 {
			label = "…/" + strings.Join(segs[len(segs)-2:], "/")
		}
		return "[" + a2a.Escape(label) + "](" + a2a.WebPath(s) + ")"
	}
	if address(s).IsValid() && len(s) > 12 {
		return "[" + s[:6] + "…" + s[len(s)-4:] + "](/u/" + s + ")"
	}
	return a2a.Escape(s)
}

func when(ts int64) string {
	if ts == 0 {
		return "never"
	}
	return time.Unix(ts, 0).UTC().Format("2006-01-02 15:04:05 UTC")
}

func status(g *Grant, now int64) string {
	switch {
	case effectivelyRevoked(g):
		return "revoked"
	case expired(g, now):
		return "expired"
	}
	return "active"
}

func renderOverview() string {
	var b strings.Builder
	now := time.Now().Unix()
	b.WriteString("# Behalf\n\n")
	b.WriteString("Owners deposit GNOT into grants that let an AI agent pay on their behalf.\n")
	b.WriteString("Every payment is checked on-chain against the grant's budget, payees, limits and expiry.\n")
	b.WriteString("Payments above the approval threshold wait for a human approver.\n\n")
	b.WriteString("- Grants: " + u64(lastID) + "\n")
	b.WriteString("- Holds: " + u64(holdCount) + "\n")
	b.WriteString("- Pending approvals: " + strconv.Itoa(pendingCount) + "\n")

	ns := strings.TrimSuffix(agents.BehalfPath, "/behalf/v1")
	b.WriteString("\n## Agents\n\n")
	b.WriteString("- [Agent registry](" + a2a.WebPath(ns+"/agents/v1") + "): track record of every agent that pays or gets paid through Behalf\n")
	b.WriteString("- Realm agents: [echo](" + a2a.WebPath(ns+"/agents/echo/v1") + "), [names](" + a2a.WebPath(ns+"/agents/names/v1") +
		"), [inference](" + a2a.WebPath(ns+"/agents/inference/v1") + ")\n")
	b.WriteString("- Behalf itself is the approvals agent: `AgentCard()`, `GetTaskStatus(taskID)`\n")

	b.WriteString("\n## Newest grants\n\n")
	if lastID == 0 {
		b.WriteString("None yet.\n")
		return b.String()
	}
	b.WriteString("| grant | parent | owner | agent | spent / budget (GNOT) | status |\n|---|---|---|---|---|---|\n")
	n := 0
	for id := lastID; id > 0 && n < grantLines; id-- {
		g := getGrant(id)
		if g == nil {
			continue
		}
		parent := ""
		if g.Parent != 0 {
			parent = grantLink(g.Parent)
		}
		b.WriteString("| " + grantLink(g.ID) + " | " + parent + " | " + who(g.Owner.String()) + " | " + who(g.Agent.String()) + " | " +
			a2a.GNOT(g.Counters().Spent) + " / " + a2a.GNOT(g.Rules().Budget) + " | " + status(g, now) + " |\n")
		n++
	}
	if uint64(n) < lastID {
		b.WriteString("\nShowing the " + strconv.Itoa(n) + " newest of " + u64(lastID) + " grants; open any other at `grant/<id>`.\n")
	}
	return b.String()
}

func rulesMarkdown(b *strings.Builder, r policy.Rules) {
	b.WriteString("- Budget: " + a2a.GNOT(r.Budget) + " GNOT in total\n")
	if r.PeriodBudget > 0 {
		b.WriteString("- Per " + r.Period + ": " + a2a.GNOT(r.PeriodBudget) + " GNOT\n")
	}
	if r.Recurrence > 0 {
		b.WriteString("- At most " + strconv.Itoa(r.Recurrence) + " payments per " + r.Period + "\n")
	}
	if r.Max > 0 {
		b.WriteString("- Max per payment: " + a2a.GNOT(r.Max) + " GNOT\n")
	}
	if r.Min > 0 {
		b.WriteString("- Min per payment: " + a2a.GNOT(r.Min) + " GNOT\n")
	}
	if r.ApproveAbove > 0 {
		b.WriteString("- Approval needed above: " + a2a.GNOT(r.ApproveAbove) + " GNOT\n")
	}
	if r.SubMax > 0 {
		b.WriteString("- Child grants: budget up to " + a2a.GNOT(r.SubMax) + " GNOT each\n")
	} else {
		b.WriteString("- Child grants: not allowed\n")
	}
	if r.NotBefore > 0 {
		b.WriteString("- Not before: " + when(r.NotBefore) + "\n")
	}
	b.WriteString("- Expires: " + when(r.Expires) + "\n")
	b.WriteString("- Payees:\n")
	for _, p := range r.Payees {
		b.WriteString("  - " + who(p) + "\n")
	}
	if len(r.Charge) > 0 {
		b.WriteString("- May charge directly (`Charge`):\n")
		for _, p := range r.Charge {
			b.WriteString("  - " + who(p) + "\n")
		}
	}
}

func eventLabel(e LogEntry) string {
	s := strings.ReplaceAll(e.Kind, "_", " ")
	if e.Reason != "" {
		s += " (" + a2a.Escape(strings.ReplaceAll(e.Reason, "_", " ")) + ")"
	}
	return s
}

func renderGrant(g *Grant) string {
	var b strings.Builder
	now := time.Now().Unix()
	b.WriteString("# Grant " + u64(g.ID) + "\n\n")
	if g.Parent != 0 {
		b.WriteString("- Parent: grant " + grantLink(g.Parent) + "\n")
	}
	b.WriteString("- Status: **" + status(g, now) + "**\n")
	b.WriteString("- Owner: " + g.Owner.String() + "\n")
	b.WriteString("- Agent: " + g.Agent.String() + " (" + g.KeyType + " key) · [track record](" + agents.ProfileLink(g.Agent.String()) + ")\n")
	b.WriteString("- Approver: " + g.Approver.String() + "\n")
	if g.Parent == 0 {
		b.WriteString("- Deposit: " + a2a.GNOT(g.Deposit) + " GNOT; paid " + a2a.GNOT(g.Paid) + ", held " + a2a.GNOT(g.Held) +
			" (incl. child grants), free " + a2a.GNOT(freeFunds(g)) + "\n")
	}
	if g.AP2Mandate != "" {
		b.WriteString("- AP2 mandate bound: `" + g.AP2Mandate + "` (verifier `" + g.AP2Verifier + "`)\n")
	}
	b.WriteString("- Raw JSON: `GetGrant(" + u64(g.ID) + ")`\n")

	b.WriteString("\n## Rules\n\n")
	rulesMarkdown(&b, g.Rules())

	b.WriteString("\n## Budget\n\n")
	b.WriteString("- Total: " + bar(g.Counters().Spent, g.Rules().Budget) + "\n")
	if g.Rules().PeriodBudget > 0 {
		c := g.Counters().Roll(g.Rules(), now)
		b.WriteString("- Per " + g.Rules().Period + ": " + bar(c.PeriodSpent, g.Rules().PeriodBudget) + "\n")
	}
	open := 0
	for _, k := range g.PendingKeys {
		if p := getPre(k); p != nil && now < p.Deadline {
			open++
		}
	}
	b.WriteString("- [Pending approvals](" + realmLink("grant/"+u64(g.ID)+"/approvals") + "): " + strconv.Itoa(open) + "\n")

	b.WriteString("\n## Children\n\n")
	if len(g.Children) == 0 {
		b.WriteString("None.\n")
	} else {
		b.WriteString("| grant | agent | spent / budget (GNOT) | open holds | status |\n|---|---|---|---|---|\n")
	}
	for _, id := range g.Children {
		c := getGrant(id)
		if c == nil {
			continue
		}
		b.WriteString("| " + grantLink(c.ID) + " | " + who(c.Agent.String()) + " | " + a2a.GNOT(c.Counters().Spent) + " / " +
			a2a.GNOT(c.Rules().Budget) + " | " + strconv.Itoa(c.OpenHolds) + " | " + status(c, now) + " |\n")
	}

	b.WriteString("\n## Open holds\n\n")
	n, visited := 0, 0
	root := mustGrant(g.Root)
	for bk := 0; bk < holdBuckets; bk++ {
		m := root.holds(bk)
		for pid, v := range m {
			if n >= openHoldLines || visited >= openHoldScan {
				break
			}
			visited++
			h := decodeHold(pid, v)
			if h.GrantID != g.ID || h.State != stateHeld {
				continue
			}
			if n == 0 {
				b.WriteString("| payment | payee | GNOT | deadline (UTC) |\n|---|---|---|---|\n")
			}
			n++
			b.WriteString("| [" + code(h.PaymentID) + "](" + realmLink("hold/"+payKey(g.Root, pid)+"/receipt") + ") | " +
				who(h.Payee) + " | " + a2a.GNOT(h.Amount) + " | " + stamp(h.Deadline) + " |\n")
		}
	}
	// The counter, not the scan, says what is missing: a scan cut short by
	// openHoldScan still reports every unlisted open hold.
	if g.OpenHolds == 0 {
		b.WriteString("None.\n")
	} else if more := g.OpenHolds - n; more > 0 {
		b.WriteString("\n… " + strconv.Itoa(more) + " more\n")
	}

	b.WriteString("\n## Activity\n\n")
	entries := lastLog(g.ID, recentSize)
	if len(entries) == 0 {
		b.WriteString("None.\n")
	} else {
		b.WriteString("| time (UTC) | event | payee | GNOT | payment |\n|---|---|---|---|---|\n")
		for _, e := range entries {
			b.WriteString("| " + shortStamp(e.At) + " | " + eventLabel(e) + " | " + who(e.Payee) + " | " +
				a2a.GNOT(e.Amount) + " | " + a2a.Escape(e.PaymentID) + " |\n")
		}
	}
	return b.String()
}

// shortStamp is a UTC time without the year for narrow table cells.
func shortStamp(ts int64) string {
	return time.Unix(ts, 0).UTC().Format("01-02 15:04:05")
}

// stamp is a compact UTC time for table cells.
func stamp(ts int64) string {
	return time.Unix(ts, 0).UTC().Format("2006-01-02 15:04:05")
}

func renderApprovals(g *Grant) string {
	var b strings.Builder
	now := time.Now().Unix()
	b.WriteString("# Pending approvals for grant " + grantLink(g.ID) + "\n\n")
	b.WriteString("- **Who can approve:** " + g.Approver.String() + ", signing directly (not with a session key)\n")
	b.WriteString("- **Agent:** " + g.Agent.String() + "\n")
	b.WriteString("- CLI: `gnokey maketx call -pkgpath " + agents.BehalfPath + " -func Approve -args <task id> …` (or `-func Reject`)\n\n")
	if len(g.PendingKeys) == 0 {
		b.WriteString("None.\n")
	}
	for _, k := range g.PendingKeys {
		p := getPre(k)
		if p == nil {
			continue
		}
		id := taskID(g.Root, p)
		b.WriteString("## Task " + code(id) + "\n\n")
		b.WriteString("- Pay **" + a2a.GNOT(p.Amount) + " GNOT** to " + who(p.Payee) + "\n")
		b.WriteString("- Payment id: " + code(p.PaymentID) + "\n")
		b.WriteString("- Deadline: " + when(p.Deadline) + "\n")
		b.WriteString("- [Task page](" + realmLink("task/"+id+"/view") + ") · [raw JSON](" + realmLink("task/"+id) + ")\n")
		if now >= p.Deadline {
			b.WriteString("- Expired\n\n")
		} else {
			b.WriteString("- [Approve](" + txlink.Call("Approve", "taskID", id) + ") · [Reject](" +
				txlink.Call("Reject", "taskID", id) + ")\n\n")
		}
	}
	return b.String()
}

func renderTask(id string, p *PreApproval) string {
	var b strings.Builder
	b.WriteString(approvalTask(id, p).Markdown(""))
	b.WriteString("\n## Payment\n\n")
	b.WriteString("- Pay **" + a2a.GNOT(p.Amount) + " GNOT** to " + who(p.Payee) + "\n")
	b.WriteString("- Grant: " + grantLink(p.GrantID) + "\n")
	b.WriteString("- Deadline: " + when(p.Deadline) + "\n")
	if p.State == prePending && time.Now().Unix() < p.Deadline {
		b.WriteString("- [Approve](" + txlink.Call("Approve", "taskID", id) + ") · [Reject](" +
			txlink.Call("Reject", "taskID", id) + ")\n")
	}
	b.WriteString("\n[Pending approvals](" + realmLink("grant/"+u64(p.GrantID)+"/approvals") + ") · [raw JSON](" +
		realmLink("task/"+id) + ") (also `GetTaskStatus(taskID)`)\n")
	return b.String()
}

func renderReceipt(key string, h *Hold) string {
	var b strings.Builder
	b.WriteString("# Payment receipt " + code(key) + "\n\n")
	b.WriteString("| field | value |\n|---|---|\n")
	row := func(k, v string) { b.WriteString("| " + k + " | " + v + " |\n") }
	row("status", "**"+a2a.Escape(h.State)+"**")
	row("amount", a2a.GNOT(h.Amount)+" GNOT")
	row("payee", who(h.Payee))
	row("grant", grantLink(h.GrantID))
	row("payment id", code(h.PaymentID))
	if h.Ref != "" {
		row("reference", code(h.Ref))
	}
	row("authorized", when(h.At))
	row("deadline", when(h.Deadline))
	b.WriteString("\n[Raw JSON](" + realmLink("hold/"+key+"/receipt.json") + ") (AP2 payment receipt shape; also `GetHold(key)`)\n")
	return b.String()
}

// receiptJSON renders an AP2 payment-receipt-shaped view of a hold. Hold
// strings are validated at Authorize to need no JSON escaping.
func receiptJSON(key string, h *Hold) string {
	return `{"payment_id":"` + key +
		`","reference":"` + h.PaymentID +
		`","status":"` + h.State +
		`","amount":` + strconv.FormatInt(h.Amount, 10) +
		`,"payee":"` + h.Payee +
		`","grant":` + u64(h.GrantID) +
		`,"iat":` + strconv.FormatInt(h.At, 10) +
		`,"psp_confirmation_id":""}`
}
