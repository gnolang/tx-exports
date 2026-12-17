package taverntab

import (
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves the realm's page on gnoweb: every tab with its
// members, expenses, balances and the settlement plan.
func Render(_ string) string {
	out := "# Tavern Tab\n\n"
	out += "Split a shared bill on-chain. Open a tab, invite your group, "
	out += "record who paid for what, and let the realm work out who owes whom. "
	out += "Amounts are integer minor units. No coins are held by this realm.\n\n"

	if len(tabs) == 0 {
		out += "No tabs yet. Call `CreateTab(title, yourName)` to open the first one.\n"
		return out
	}

	for _, tab := range tabs {
		out += renderTab(tab)
	}
	return out
}

func renderTab(tab *Tab) string {
	status := "open"
	if tab.closed {
		status = "closed"
	}
	out := ufmt.Sprintf("## Tab #%d — %s (%s)\n\n", tab.id, sanitize.InlineText(tab.title), status)

	out += "### Members\n\n"
	for _, m := range tab.members {
		out += ufmt.Sprintf("- %s (`%s`) — balance **%d**\n",
			sanitize.InlineText(m.name), m.addr.String(), balanceOf(tab, m.addr))
	}
	out += "\n"

	out += "### Expenses\n\n"
	if len(tab.expenses) == 0 {
		out += "No expenses yet.\n\n"
	} else {
		for _, e := range tab.expenses {
			out += ufmt.Sprintf("- #%d **%d** paid by %s — %s\n",
				e.id, e.amount, nameOf(tab, e.payer), sanitize.InlineText(e.note))
		}
		out += "\n"
	}

	out += "### Settlement plan\n\n"
	plan := settlements(tab)
	if len(plan) == 0 {
		out += "All settled. Nobody owes anything. 🍻\n\n"
	} else {
		for _, t := range plan {
			out += ufmt.Sprintf("- %s pays %s **%d**\n",
				nameOf(tab, t.from), nameOf(tab, t.to), t.amount)
		}
		out += "\n"
	}

	out += "---\n\n"
	return out
}

func nameOf(tab *Tab, who address) string {
	for _, m := range tab.members {
		if m.addr == who {
			return sanitize.InlineText(m.name)
		}
	}
	return who.String()
}
