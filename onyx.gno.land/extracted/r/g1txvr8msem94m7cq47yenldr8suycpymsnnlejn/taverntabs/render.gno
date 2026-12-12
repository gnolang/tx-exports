package taverntabs

// Markdown rendering for gnoweb. Everything here is a pure function of chain
// state, so the same page renders identically for every visitor.

import (
	"strconv"
	"strings"
)

// money prints minor units as a plain decimal, e.g. 1250 -> "12.50".
func money(minor int64) string {
	sign := ""
	if minor < 0 {
		sign = "-"
		minor = -minor
	}
	whole := minor / 100
	cents := minor % 100
	cs := strconv.FormatInt(cents, 10)
	if cents < 10 {
		cs = "0" + cs
	}
	return sign + strconv.FormatInt(whole, 10) + "." + cs
}

func short(addr string) string {
	if len(addr) <= 10 {
		return addr
	}
	return addr[:6] + "..." + addr[len(addr)-4:]
}

func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderIndex()
	}
	parts := strings.Split(path, "/")
	if parts[0] == "tab" && len(parts) == 2 {
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return "# Not a tab number\n\n" + parts[1] + " is not a number. [Back to the tabs](/r/" + pkgTail() + ")\n"
		}
		return renderTab(id)
	}
	return "# Not found\n\nNo page at `" + path + "`.\n\n[Back to the tabs](/r/" + pkgTail() + ")\n"
}

// pkgPath is this realm's on-chain path. gnoweb serves a Render sub-path as
// <pkgpath>:<path>, so tab links are built from it.
const pkgPath = "gno.land/r/g1txvr8msem94m7cq47yenldr8suycpymsnnlejn/taverntabs"

func pkgTail() string {
	return strings.TrimPrefix(pkgPath, "gno.land/r/")
}

// tabLink is the gnoweb URL for one tab page.
func tabLink(id int) string {
	return "/r/" + pkgTail() + ":tab/" + strconv.Itoa(id)
}

func renderIndex() string {
	var b strings.Builder
	b.WriteString("# Tavern Tab\n\n")
	b.WriteString("A shared tab, kept on chain. Someone pays, the tab records who it was for, ")
	b.WriteString("and the realm answers the only question left: **who owes whom, in the fewest transfers**.\n\n")
	if len(tabs) == 0 {
		b.WriteString("No tabs yet. Open one from the Actions tab above, or with:\n\n")
		b.WriteString("```sh\ngnokey maketx call -pkgpath " + pkgTail() + " -func NewTab \\\n")
		b.WriteString("  -args \"Friday round\" -args \"g1...,g1...\" -gas-fee 8000ugnot -gas-wanted 8000000 \\\n")
		b.WriteString("  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 <key>\n```\n")
		return b.String()
	}
	b.WriteString("## Tabs\n\n")
	for _, t := range tabs {
		state := "open"
		if t.Closed {
			state = "closed"
		}
		b.WriteString("- [" + t.Name + "](/r/" + pkgTail() + "/tab/" + strconv.Itoa(t.ID) + ") - ")
		b.WriteString(money(Total(t.ID)) + " across " + strconv.Itoa(len(t.Expenses)) + " expenses, ")
		b.WriteString(strconv.Itoa(len(t.Members)) + " members, " + state + "\n")
	}
	b.WriteString("\nEvery amount is in minor units of one currency (cents), so the arithmetic is exact and the tab is currency-agnostic.\n")
	return b.String()
}

func renderTab(id int) string {
	t := find(id)
	var b strings.Builder
	if t == nil {
		b.WriteString("# No such tab\n\nThere is no tab " + strconv.Itoa(id) + ".\n\n[Back to the tabs](/r/" + pkgTail() + ")\n")
		return b.String()
	}
	b.WriteString("# " + t.Name + "\n\n")
	state := "open"
	if t.Closed {
		state = "closed"
	}
	b.WriteString("Tab " + strconv.Itoa(t.ID) + ", " + state + ", opened by " + short(t.Owner) + ". Total **" + money(Total(t.ID)) + "**.\n\n")
	b.WriteString("## Members\n\n")
	for _, m := range t.Members {
		b.WriteString("- `" + m + "`\n")
	}
	b.WriteString("\n## Expenses\n\n")
	if len(t.Expenses) == 0 {
		b.WriteString("Nothing on the tab yet.\n")
	} else {
		b.WriteString("| # | paid by | amount | for | memo |\n|---|---|---|---|---|\n")
		for i, e := range t.Expenses {
			who := []string{}
			for _, f := range e.For {
				who = append(who, short(f))
			}
			b.WriteString("| " + strconv.Itoa(i+1) + " | " + short(e.Payer) + " | " + money(e.Amount) + " | " + strings.Join(who, ", ") + " | " + e.Memo + " |\n")
		}
	}
	b.WriteString("\n## Balances\n\n")
	balances := NetBalances(t.Expenses)
	if len(balances) == 0 {
		b.WriteString("Nobody is up or down yet.\n")
	}
	for _, bal := range balances {
		label := "is owed"
		amount := bal.Amount
		if bal.Amount < 0 {
			label = "owes"
			amount = -bal.Amount
		}
		b.WriteString("- " + short(bal.Member) + " " + label + " " + money(amount) + "\n")
	}
	transfers := Settle(balances)
	b.WriteString("\n## Settle it\n\n")
	if len(transfers) == 0 {
		b.WriteString("The tab is square. Nobody needs to pay anybody.\n")
	} else {
		if len(transfers) == 1 {
			b.WriteString("1 transfer clears it:\n\n")
		} else {
			b.WriteString(strconv.Itoa(len(transfers)) + " transfers clear it:\n\n")
		}
		for _, tr := range transfers {
			b.WriteString("- " + short(tr.From) + " pays " + short(tr.To) + " **" + money(tr.Amount) + "**\n")
		}
	}
	b.WriteString("\nSettlement is a suggestion computed from the ledger, not a payment. Nothing here moves tokens.\n")
	return b.String()
}
