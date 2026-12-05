package levy

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

// Render serves the gnoweb pages:
//
//	""        all levies
//	"<id>"    one levy: progress, milestones, pledgers, decision log
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	id, err := strconv.Atoi(path)
	if err != nil || levies.Get(path) == nil {
		return "# Levy not found\n\n[All levies](" + base() + ")"
	}
	return renderLevy(mustGet(id))
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Naija Pledgewell\n\n")
	b.WriteString("Community levies that can't vanish. Pledge toward a shared fix; if the goal fails you get your money back **plus** the organiser's bonus. If it succeeds, the vendor is paid milestone by milestone, only after pledgers approve the exact terms.\n\n")
	b.WriteString("No admin key. No treasurer. Every decision and every refusal is on the log below each levy.\n\n")
	if levies.Size() == 0 {
		b.WriteString("_No levies yet._\n")
		return b.String()
	}
	b.WriteString("| # | Levy | Raised | Status |\n|---|---|---|---|\n")
	levies.ReverseIterate("", "", func(k string, v any) bool {
		l := v.(*Levy)
		b.WriteString(ufmt.Sprintf("| %d | [%s](%s:%d) | %s / %s | %s |\n",
			l.ID, escape(l.Title), base(), l.ID, gnot(l.Pool.Total()), gnot(l.Quote), Status(l.ID)))
		return false
	})
	return b.String()
}

func renderLevy(l *Levy) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s\n\n", escape(l.Title)))
	b.WriteString(ufmt.Sprintf("**Status:** %s · **Raised:** %s of %s %s\n\n", Status(l.ID), gnot(l.Pool.Total()), gnot(l.Quote), bar(l.Pool.Total(), l.Quote)))
	b.WriteString(ufmt.Sprintf("- Organiser: `%s`\n- Vendor: `%s`\n", l.Organiser, l.Vendor))
	b.WriteString(ufmt.Sprintf("- Organiser bonus (paid to pledgers if this fails): %s\n", gnot(l.Pool.Bonus())))
	b.WriteString(ufmt.Sprintf("- Pledge deadline: %s\n", l.Pool.Deadline().UTC().Format(time.RFC3339)))
	b.WriteString(ufmt.Sprintf("- Paid to vendor so far: %s\n", gnot(l.Paid)))
	if l.PendingVendor != "" {
		b.WriteString(ufmt.Sprintf("\n> **Vendor change pending** to `%s`. Payouts frozen until %s. Pledgers can veto.\n",
			l.PendingVendor, l.VendorChangeAt.Add(VendorCooldown).UTC().Format(time.RFC3339)))
	}
	if l.Aborted {
		b.WriteString("\n> **Aborted by pledgers.** Unspent money is claimable with `ClaimAbortRefund`.\n")
	}

	b.WriteString("\n## Milestones\n\n| # | Cap | Status | Invoice | Approve | Reject | Terms hash |\n|---|---|---|---|---|---|---|\n")
	for i, m := range l.Milestones {
		inv := "-"
		if m.InvoiceRef != "" {
			inv = escape(m.InvoiceRef) + " · " + gnot(m.Amount)
		}
		th := "-"
		if m.TermsHash != "" {
			th = "`" + short(m.TermsHash) + "`"
		}
		b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %s | %s | %s |\n", i+1, gnot(m.Cap), m.Status, inv, gnot(m.For), gnot(m.Against), th))
	}

	b.WriteString(ufmt.Sprintf("\n## Pledgers (%d)\n\n", l.Pool.PledgerCount()))
	l.Pool.Pledgers(func(who address, amt int64) bool {
		b.WriteString(ufmt.Sprintf("- `%s` · %s\n", who, gnot(amt)))
		return false
	})

	b.WriteString(ufmt.Sprintf("\n## Decision log (%d entries)\n\nEach entry is chained to the one before it: `hash = sha256(previous hash + entry)`. Head: `%s`\n\n", len(l.log), l.logHead))
	b.WriteString("| # | Time (UTC) | Actor | Action | Detail |\n|---|---|---|---|---|\n")
	for i := len(l.log) - 1; i >= 0; i-- {
		parts := strings.SplitN(l.log[i], "|", 6)
		if len(parts) < 5 {
			continue
		}
		act := parts[3]
		if strings.HasPrefix(act, "REFUSED") {
			act = "⛔ " + act
		}
		b.WriteString(ufmt.Sprintf("| %s | %s | `%s` | %s | %s |\n", parts[0], parts[1], shortAddr(parts[2]), act, escape(parts[4])))
	}
	b.WriteString("\n[All levies](" + base() + ")\n")
	return b.String()
}

func bar(have, want int64) string {
	if want <= 0 {
		return ""
	}
	n := int(have * 10 / want)
	return "`" + strings.Repeat("█", n) + strings.Repeat("░", 10-n) + "`"
}

func shortAddr(a string) string {
	if len(a) < 14 {
		return a
	}
	return a[:8] + "…" + a[len(a)-4:]
}

func escape(s string) string {
	r := strings.NewReplacer("|", "\\|", "\n", " ", "<", "&lt;", ">", "&gt;")
	return r.Replace(s)
}

// base is this realm's gnoweb path, so links work under any namespace.
func base() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}
