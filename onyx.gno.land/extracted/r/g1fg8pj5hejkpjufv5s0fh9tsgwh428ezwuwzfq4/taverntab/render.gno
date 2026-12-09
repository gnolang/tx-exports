package taverntab

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render serves the tab board as Markdown on gnoweb.
// "" lists all tabs; "/<id>" (or "<id>") shows one tab in detail.
// All user-supplied strings are sanitized before rendering.
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "" {
		return renderHome()
	}
	id, err := strconv.Atoi(path)
	if err != nil || id <= 0 {
		return "# TavernTab\n\nUnknown page. Go back to the tab list.\n"
	}
	return renderTab(id)
}

func renderHome() string {
	out := "# TavernTab — shared tabs, settled on-chain\n\n"
	out += "Open a tab for your table, record who paid for what, and the realm "
	out += "splits every expense equally and shows who owes whom. "
	out += "No coins move through this realm: amounts are accounting records "
	out += "in GNOT, settled off-chain.\n\n"
	out += "Use the Actions tab to call `CreateTab`, `JoinTab`, `AddExpense` "
	out += "and `CloseTab`. Amounts are in ugnot (1 GNOT = 1,000,000 ugnot).\n\n"
	if len(tabs) == 0 {
		out += "No tabs yet — open the first one.\n"
		return out
	}
	out += "## Tabs\n\n"
	for i := range tabs {
		t := &tabs[i]
		status := "open"
		if !t.Open {
			status = "closed"
		}
		out += "- #" + strconv.Itoa(t.ID) + " **" + sanitize.InlineText(t.Name) + "**"
		out += " (" + status + ", " + strconv.Itoa(len(t.Members)) + " members, "
		out += strconv.Itoa(len(t.Expenses)) + " expenses)"
		out += " — open `/" + strconv.Itoa(t.ID) + "` for detail\n"
	}
	return out
}

func renderTab(tabID int) string {
	t := findTab(tabID)
	if t == nil {
		return "# TavernTab\n\nTab not found.\n"
	}
	out := "# Tab #" + strconv.Itoa(t.ID) + ": " + sanitize.InlineText(t.Name) + "\n\n"
	if t.Open {
		out += "Status: **open**\n\n"
	} else {
		out += "Status: **closed** (history kept, no new members or expenses)\n\n"
	}
	out += "## Members & balances\n\n"
	out += "| Member | Paid | Share | Net |\n"
	out += "|---|---|---|---|\n"
	for i := range t.Members {
		m := &t.Members[i]
		net := m.Paid - m.Share
		out += "| " + sanitize.InlineText(m.Name) + " | "
		out += formatAmount(m.Paid) + " | "
		out += formatAmount(m.Share) + " | "
		out += formatAmount(net) + " |\n"
	}
	out += "\nPositive net: the tab owes this member. Negative net: the member owes the tab.\n\n"
	out += "## Expenses\n\n"
	if len(t.Expenses) == 0 {
		out += "No expenses recorded yet.\n"
		return out
	}
	for i := range t.Expenses {
		e := &t.Expenses[i]
		out += "- #" + strconv.Itoa(e.ID) + " " + sanitize.InlineText(e.Desc)
		out += " — " + formatAmount(e.Amount)
		out += " (paid by `" + e.Payer.String() + "`)\n"
	}
	return out
}
