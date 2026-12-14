package agentpermit

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Render serves:
//
//	""               overview and recent permits
//	"permit/<id>"    one permit: status, limits, audit log
//	"owner/<addr>"   permits granted by an owner
//	"agent/<addr>"   permits held by an agent
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "permit/"):
		return renderPermit(strings.TrimPrefix(path, "permit/"))
	case strings.HasPrefix(path, "owner/"):
		return renderList("Permits granted by", byOwner, strings.TrimPrefix(path, "owner/"))
	case strings.HasPrefix(path, "agent/"):
		return renderList("Permits held by agent", byAgent, strings.TrimPrefix(path, "agent/"))
	}
	return "# Not found\n\n[Back]("+base()+")"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Agent Permit\n\n")
	b.WriteString("Give an AI agent a narrow, revocable, expiring permission to act for you, and see everything it did or tried to do.\n\n")
	b.WriteString("| Permits | Active | Spent by agents | Denied attempts |\n|---|---|---|---|\n")
	active := 0
	permits.Iterate("", "", func(_ string, v any) bool {
		if status(v.(*Permit)) == "active" {
			active++
		}
		return false
	})
	b.WriteString("| " + strconv.Itoa(permits.Size()) + " | " + strconv.Itoa(active) + " | " + gnot(totalSpent) + " | " + strconv.Itoa(totalDeny) + " |\n\n")
	h := base() + "$help&func="
	b.WriteString("## Get started\n\n")
	b.WriteString("1. [Deposit GNOT](" + h + "Deposit) that your agents may spend (send ugnot with the call).\n")
	b.WriteString("2. Grant a permit in one click:\n")
	b.WriteString("   - [Allowance](" + h + "GrantAllowance): up to N GNOT per window, e.g. per day\n")
	b.WriteString("   - [One-time payment](" + h + "GrantOneTime): one payment to one recipient\n")
	b.WriteString("   - [Subscription](" + h + "GrantSubscription): a fixed amount to one recipient once per period\n")
	b.WriteString("   - [Custom](" + h + "Grant): every limit and scope\n")
	b.WriteString("3. Give the permit id to your agent. It calls [Spend](" + h + "Spend) or [Act](" + h + "Act); apps call `Record`.\n\n")
	b.WriteString("## Recent permits\n\n")
	b.WriteString("| ID | Label | Agent | Status | Spent / budget |\n|---|---|---|---|---|\n")
	n := 0
	permits.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Permit)
		b.WriteString("| [" + p.ID + "](" + base() + ":permit/" + p.ID + ") | " + esc(p.Label) + " | " + short(p.Agent) + " | " + status(p) + " | " + gnot(p.Spent) + " / " + gnot(p.Budget) + " |\n")
		n++
		return n >= 20
	})
	if n == 0 {
		b.WriteString("| - | no permits yet | | | |\n")
	}
	return b.String()
}

func renderPermit(id string) string {
	v, ok := permits.Get(id).(*Permit)
	if !ok || v == nil {
		return "# Permit not found\n\n[Back]("+base()+")"
	}
	p := v
	var b strings.Builder
	b.WriteString("# Permit " + p.ID + ": " + esc(p.Label) + "\n\n")
	b.WriteString("**Status:** " + status(p) + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Owner | [" + short(p.Owner) + "](" + base() + ":owner/" + p.Owner.String() + ") |\n")
	b.WriteString("| Agent | [" + short(p.Agent) + "](" + base() + ":agent/" + p.Agent.String() + ") |\n")
	b.WriteString("| Budget | " + gnot(p.Spent) + " spent of " + gnot(p.Budget) + " |\n")
	b.WriteString("| Per action | up to " + gnot(p.PerAction) + " |\n")
	rec := "any"
	if len(p.Recipients) > 0 {
		var parts []string
		for _, a := range p.Recipients {
			parts = append(parts, short(a))
		}
		rec = strings.Join(parts, ", ")
	}
	b.WriteString("| Recipients | " + rec + " |\n")
	sc := "spend only"
	if len(p.Scopes) > 0 {
		sc = "spend, " + esc(strings.Join(p.Scopes, ", "))
	}
	b.WriteString("| Scopes | " + sc + " |\n")
	b.WriteString("| Valid | blocks " + i64(p.CreatedAt) + " to " + i64(p.ExpiresAt) + " |\n")
	if p.MaxActions > 0 {
		b.WriteString("| Rate limit | " + strconv.Itoa(p.MaxActions) + " actions per " + i64(p.WindowBlocks) + " blocks |\n")
	}
	if p.WindowSpend > 0 {
		b.WriteString("| Window cap | " + gnot(p.WindowSpend) + " per " + i64(p.WindowBlocks) + " blocks |\n")
	}
	if p.Revoked {
		b.WriteString("| Revoked at | block " + i64(p.RevokedAt) + " |\n")
	}
	h := base() + "$help&func="
	if !p.Revoked {
		b.WriteString("\n**Owner:** [Revoke now](" + h + "Revoke&id=" + p.ID + ") · [Top up deposit](" + h + "Deposit) · [Withdraw](" + h + "Withdraw)  \n")
		b.WriteString("**Agent:** [Spend](" + h + "Spend&id=" + p.ID + ") · [Act](" + h + "Act&id=" + p.ID + ")\n")
	}
	b.WriteString("\n## Audit log\n\n")
	if len(p.Log) == 0 {
		b.WriteString("No actions yet.\n")
		return b.String()
	}
	b.WriteString("| Block | Action | Target | Amount | Result | Memo |\n|---|---|---|---|---|---|\n")
	for i := len(p.Log) - 1; i >= 0; i-- {
		a := p.Log[i]
		res := "allowed"
		if !a.Allowed {
			res = "**denied:** " + esc(a.Reason)
		}
		amt := "-"
		if a.Amount != 0 {
			amt = gnot(a.Amount)
		}
		b.WriteString("| " + i64(a.Height) + " | " + esc(a.Kind) + " | " + esc(clip(a.Target, 48)) + " | " + amt + " | " + res + " | " + esc(a.Memo) + " |\n")
	}
	return b.String()
}

func renderList(title string, idx interface{ Get(string) any }, key string) string {
	var b strings.Builder
	b.WriteString("# " + title + " " + esc(clip(key, 48)) + "\n\n")
	ids, _ := idx.Get(key).([]string)
	if len(ids) == 0 {
		b.WriteString("None.\n")
		return b.String()
	}
	b.WriteString("| ID | Label | Status | Spent / budget |\n|---|---|---|---|\n")
	for i := len(ids) - 1; i >= 0; i-- {
		p := mustGet(ids[i])
		b.WriteString("| [" + p.ID + "](" + base() + ":permit/" + p.ID + ") | " + esc(p.Label) + " | " + status(p) + " | " + gnot(p.Spent) + " / " + gnot(p.Budget) + " |\n")
	}
	return b.String()
}

func status(p *Permit) string {
	switch {
	case p.Revoked:
		return "revoked"
	case runtime.ChainHeight() >= p.ExpiresAt:
		return "expired"
	case p.Spent >= p.Budget && len(p.Scopes) == 0:
		return "budget used"
	}
	return "active"
}

func gnot(u int64) string {
	whole := u / 1000000
	frac := u % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1000000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

func short(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func i64(n int64) string { return strconv.FormatInt(n, 10) }

// esc keeps user text from breaking the markdown table or injecting links.
func esc(s string) string {
	r := strings.NewReplacer("|", "\\|", "\n", " ", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;")
	return r.Replace(s)
}

// base is this realm's gnoweb path, e.g. "/r/g1.../agentpermit".
func base() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}
