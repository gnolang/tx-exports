package tabkeeper

import (
	"strconv"
	"strings"
)

// Render serves the realm's gnoweb pages:
//
//	""        home: what Tabkeeper is + every tab
//	"tab/<id>" one tab: members, balances, expenses, settlement plan
//	"help"    how to use it from the Actions tab or gnokey
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "help":
		return renderHelp()
	case strings.HasPrefix(path, "tab/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "tab/"))
		if err != nil {
			return "# Tabkeeper\n\nInvalid tab id.\n\n[← all tabs](:)"
		}
		tab := findTab(id)
		if tab == nil {
			return "# Tabkeeper\n\nNo tab with id " + strconv.Itoa(id) + ".\n\n[← all tabs](:)"
		}
		return renderTab(tab)
	default:
		return "# Tabkeeper\n\nUnknown page.\n\n[← all tabs](:) · [help](:help)"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Tabkeeper\n\n")
	b.WriteString("A group expense ledger that lives in one Gno realm. ")
	b.WriteString("Open a tab, record who paid for what, and the realm keeps ")
	b.WriteString("everyone's net balance and computes the fewest settlement ")
	b.WriteString("payments that zero the tab out.\n\n")
	b.WriteString("Tabkeeper never custodies coins — settlements happen ")
	b.WriteString("between members, the realm is the shared ledger nobody ")
	b.WriteString("can quietly edit.\n\n")
	b.WriteString("**Tabs:** " + strconv.Itoa(len(tabs)) + " · [how to use](:help)\n\n")
	if len(tabs) == 0 {
		b.WriteString("_No tabs yet. Create the first one from the Actions tab (`CreateTab`)._\n")
		return b.String()
	}
	b.WriteString("| # | Tab | Unit | Members | Expenses | Status |\n")
	b.WriteString("|---|-----|------|---------|----------|--------|\n")
	for _, t := range tabs {
		status := "open"
		if t.Closed {
			status = "closed"
		} else if IsSettled(t.ID) && len(t.Expenses) > 0 {
			status = "settled"
		}
		b.WriteString("| " + strconv.Itoa(t.ID))
		b.WriteString(" | [" + t.Name + "](:tab/" + strconv.Itoa(t.ID) + ")")
		b.WriteString(" | " + t.Unit)
		b.WriteString(" | " + strconv.Itoa(len(t.Members)))
		b.WriteString(" | " + strconv.Itoa(len(t.Expenses)))
		b.WriteString(" | " + status + " |\n")
	}
	return b.String()
}

func renderTab(tab *Tab) string {
	var b strings.Builder
	b.WriteString("# " + tab.Name + "\n\n")
	b.WriteString("[← all tabs](:) · tab #" + strconv.Itoa(tab.ID))
	b.WriteString(" · unit: **" + tab.Unit + "**")
	if tab.Closed {
		b.WriteString(" · **closed**")
	}
	b.WriteString("\n\nCreator: `" + string(tab.Creator) + "`\n\n")

	b.WriteString("## Balances\n\n")
	b.WriteString("Positive means the group owes them; negative means they owe the group.\n\n")
	b.WriteString("| Member | Address | Balance |\n|--------|---------|--------|\n")
	for _, m := range tab.Members {
		b.WriteString("| " + m.Name + " | `" + shortAddr(m.Addr) + "` | " +
			strconv.FormatInt(m.Balance, 10) + " |\n")
	}

	b.WriteString("\n## Settlement plan\n\n")
	plan := tab.plan()
	if len(plan) == 0 {
		b.WriteString("Settled — nobody owes anything. 🎉\n")
	} else {
		b.WriteString("Fewest payments that zero this tab (greedy netting):\n\n")
		for _, p := range plan {
			b.WriteString("- `" + shortAddr(p.From) + "` → `" + shortAddr(p.To) +
				"` : **" + strconv.FormatInt(p.Amount, 10) + " " + tab.Unit + "**\n")
		}
		b.WriteString("\nPay outside the realm, then record it with `RecordSettlement`.\n")
	}

	b.WriteString("\n## Expenses\n\n")
	if len(tab.Expenses) == 0 {
		b.WriteString("_None yet._\n")
	} else {
		b.WriteString("| # | Title | Amount | Paid by | Split among |\n")
		b.WriteString("|---|-------|--------|---------|-------------|\n")
		for _, e := range tab.Expenses {
			b.WriteString("| " + strconv.Itoa(e.ID) + " | " + e.Title + " | " +
				strconv.FormatInt(e.Amount, 10) + " | `" + shortAddr(e.Payer) +
				"` | " + strconv.Itoa(len(e.SplitWith)) + " members |\n")
		}
	}

	if len(tab.Settlements) > 0 {
		b.WriteString("\n## Settlements recorded\n\n")
		for _, s := range tab.Settlements {
			b.WriteString("- `" + shortAddr(s.From) + "` → `" + shortAddr(s.To) +
				"` : " + strconv.FormatInt(s.Amount, 10) + " " + tab.Unit + "\n")
		}
	}
	return b.String()
}

func renderHelp() string {
	return `# Tabkeeper — how to use

[← all tabs](:)

Every action is a crossing function you can call from the **Actions** tab
(with the Adena wallet) or with ` + "`gnokey maketx call`" + `.

1. **CreateTab(name, creatorName, unit)** — open a tab. Amounts are integer
   minor units of ` + "`unit`" + `, e.g. ` + "`USD cents`" + ` or ` + "`ugnot`" + `.
2. **JoinTab(tabID, displayName)** — join someone else's tab, or the creator
   can **AddMember(tabID, address, displayName)**.
3. **AddExpense(tabID, title, amount, splitWith)** — record what you paid.
   ` + "`splitWith`" + ` is a comma-separated list of member addresses, or empty to
   split among everyone. Uneven remainders go to the first members in the
   list, one minor unit each — deterministic and visible in the code.
4. **SettlementPlan(tabID)** — read the fewest payments that zero the tab.
5. **RecordSettlement(tabID, to, amount)** — after actually paying a member
   outside the realm, record it here. Overpayment is rejected.
6. **CloseTab(tabID)** — creator only, once every balance is zero.

Tabkeeper is a ledger, not a custodian: it never holds coins, so there is
nothing to drain and no approval to grant. What it guarantees is that the
numbers are shared, ordered, and impossible to edit after the fact.
`
}

func shortAddr(addr address) string {
	s := string(addr)
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
