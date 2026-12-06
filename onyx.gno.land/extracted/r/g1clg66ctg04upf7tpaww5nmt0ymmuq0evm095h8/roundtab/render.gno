package roundtab

import (
	"strings"

	"chain/runtime/unsafe"
)

// fallbackPath is used only when the realm is rendered outside a realm frame
// (for example by a unit test helper). On chain the path is read from the
// frame, so the same code renders correctly wherever it is deployed.
const fallbackPath = "gno.land/r/simsue/roundtab"

// selfLink is the gnoweb prefix of this realm, such as /r/simsue/roundtab.
func selfLink() string {
	p := fallbackPath
	if cur := unsafe.CurrentRealm().PkgPath(); cur != "" {
		p = cur
	}
	return "/" + strings.TrimPrefix(p, "gno.land/")
}

// Render is the whole UI of the realm. gnoweb calls it with the path after the
// realm: "" is the home page, "tab/1" is one tab's ledger.
func Render(path string) string {
	switch {
	case path == "" || path == "/":
		return renderHome()
	case strings.HasPrefix(path, "tab/"):
		rest := strings.TrimPrefix(path, "tab/")
		sub := ""
		if i := strings.IndexByte(rest, '/'); i >= 0 {
			sub = rest[i+1:]
			rest = rest[:i]
		}
		id, ok := parseTabID(rest)
		if !ok || id < 1 || id > len(tabs) {
			return renderNotFound(path)
		}
		if sub == "receipt" {
			return renderReceipt(tabs[id-1])
		}
		if sub != "" {
			return renderNotFound(path)
		}
		return renderTab(tabs[id-1])
	}
	return renderNotFound(path)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🍺 RoundTab\n\n")
	b.WriteString("**One tab. Split fairly. Settled on chain.**\n\n")
	b.WriteString("Open a tab for the group, log what each person paid, and let the ledger do the math. ")
	b.WriteString("Balances are derived from the recorded expenses, never stored by hand, and a settlement ")
	b.WriteString("forwards real GNOT from the payer straight to the creditor in the same transaction. ")
	b.WriteString("The realm never holds your coins.\n\n")

	b.WriteString("## Open a tab\n\n")
	b.WriteString("- [Start a new tab](" + helpLink("CreateTab", "name", "displayName") + ")\n")
	b.WriteString("- Join one from the list below, then [join with a name](" + helpLink("JoinTab", "tabID=", "displayName=") + ")\n\n")

	b.WriteString("## Tabs\n\n")
	if len(tabs) == 0 {
		b.WriteString("_No tabs yet. The first round is on you._\n")
	} else {
		b.WriteString("| Tab | Members | Spent | Settled | Status |\n")
		b.WriteString("| --- | ---: | ---: | ---: | --- |\n")
		start := len(tabs) - 1
		stop := len(tabs) - 21
		if stop < 0 {
			stop = 0
		}
		for i := start; i >= stop; i-- {
			t := tabs[i]
			var settled int64
			for _, s := range t.Settlements {
				settled += s.Amount
			}
			status := "open"
			if t.Closed {
				status = "closed"
			}
			b.WriteString("| [" + t.Name + "](" + selfLink() + ":tab/" + itoa(t.ID) + ") | ")
			b.WriteString(itoa(len(t.Members)) + " | " + FormatAmount(TotalSpent(t.ID)) + " GNOT | ")
			b.WriteString(FormatAmount(settled) + " GNOT | " + status + " |\n")
		}
	}

	b.WriteString("\n---\n\n")
	b.WriteString("Built for the Gnome Tavern Hackathon. Source: [simsue-labs/roundtab](https://github.com/simsue-labs/roundtab).\n")
	return b.String()
}

func renderTab(t *Tab) string {
	var b strings.Builder

	b.WriteString("# 🍺 " + t.Name + "\n\n")
	b.WriteString("Tab #" + itoa(t.ID) + " - opened " + t.CreatedAt.Format("Jan 2, 2006") + " - ")
	b.WriteString(itoa(len(t.Members)) + " member")
	if len(t.Members) != 1 {
		b.WriteString("s")
	}
	b.WriteString("\n\n")

	if t.Closed {
		b.WriteString("**Status: closed.** This tab is settled and archived.\n\n")
	} else {
		b.WriteString("**Status: open.**\n\n")
	}

	var settled int64
	for _, s := range t.Settlements {
		settled += s.Amount
	}
	b.WriteString("| Spent | Settled so far | Left to settle |\n")
	b.WriteString("| ---: | ---: | ---: |\n")
	b.WriteString("| " + FormatAmount(TotalSpent(t.ID)) + " GNOT | " + FormatAmount(settled) + " GNOT | ")
	b.WriteString(FormatAmount(remaining(t)) + " GNOT |\n\n")

	b.WriteString("## Who owes what\n\n")
	b.WriteString("| Member | Paid | Share | Net |\n")
	b.WriteString("| --- | ---: | ---: | ---: |\n")
	rows := Balances(t.ID)
	for _, r := range rows {
		b.WriteString("| " + r.Name + " `" + ShortAddr(r.Addr) + "` | " + FormatAmount(r.Paid) + " | ")
		b.WriteString(FormatAmount(r.Owed) + " | **" + signed(r.Net) + "** |\n")
	}
	b.WriteString("\nPositive net means the tab owes that member. Negative means they owe the tab.\n\n")

	b.WriteString("## Expenses\n\n")
	if len(t.Expenses) == 0 {
		b.WriteString("_Nothing on the tab yet._\n\n")
	} else {
		b.WriteString("| # | Paid by | Amount | For | Split between |\n")
		b.WriteString("| ---: | --- | ---: | --- | --- |\n")
		for i := len(t.Expenses) - 1; i >= 0; i-- {
			e := t.Expenses[i]
			b.WriteString("| " + itoa(e.ID) + " | " + nameOf(t, e.Payer) + " | " + FormatAmount(e.Amount) + " | ")
			b.WriteString(e.Memo + " | " + participantNames(t, e) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Settle up\n\n")
	if t.Closed {
		b.WriteString("Tab closed. Nothing left to pay.\n\n")
	} else {
		plan := SuggestedSettlements(t.ID)
		if len(plan) == 0 {
			b.WriteString("Everyone is even. 🎉\n\n")
		} else {
			b.WriteString("Paying these " + itoa(len(plan)) + " transfers clears the tab:\n\n")
			for _, p := range plan {
				b.WriteString("- **" + nameOf(t, p.From) + " → " + nameOf(t, p.To) + "** — " + FormatAmount(p.Amount) + " GNOT ")
				b.WriteString("[pay](" + helpLink("Settle", "tabID="+itoa(t.ID), "to="+p.To.String()) + ")\n")
			}
			b.WriteString("\n")
		}
	}

	if len(t.Settlements) > 0 {
		b.WriteString("### Payments made\n\n")
		for i := len(t.Settlements) - 1; i >= 0; i-- {
			s := t.Settlements[i]
			b.WriteString("- " + s.At.Format("Jan 2") + " — " + nameOf(t, s.From) + " → " + nameOf(t, s.To) + " - " + FormatAmount(s.Amount) + " GNOT\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Do something\n\n")
	if !t.Closed {
		b.WriteString("- [Log an expense](" + helpLink("AddExpense", "tabID="+itoa(t.ID), "payer", "amountGNOT", "memo", "participantsCSV") + ")\n")
		b.WriteString("- [Join this tab](" + helpLink("JoinTab", "tabID="+itoa(t.ID), "displayName") + ")\n")
		b.WriteString("- [Change your name](" + helpLink("SetDisplayName", "tabID="+itoa(t.ID), "displayName") + ")\n")
		b.WriteString("- [Leave this tab](" + helpLink("LeaveTab", "tabID="+itoa(t.ID)) + ") — only when your balance is zero\n")
		b.WriteString("- [Close this tab](" + helpLink("CloseTab", "tabID="+itoa(t.ID)) + ") — creator only, everyone settled\n")
	}
	b.WriteString("\n[Receipt version](" + selfLink() + ":tab/" + itoa(t.ID) + "/receipt) - [← All tabs](" + selfLink() + ")\n")
	return b.String()
}

func renderNotFound(path string) string {
	return "# 404\n\nNo page `" + cleanLine(path, 60) + "` here.\n\n[← All tabs](" + selfLink() + ")\n"
}

// helpLink builds a gnoweb help URL that opens a function call form with the
// given argument names, so a reader can act on what they just read.
func helpLink(fn string, args ...string) string {
	s := selfLink() + "$help&func=" + fn
	for _, a := range args {
		if strings.Contains(a, "=") {
			s += "&" + a
		} else {
			s += "&" + a + "="
		}
	}
	return s
}

// parseTabID reads a plain positive integer path segment.
func parseTabID(s string) (int, bool) {
	if s == "" {
		return 0, false
	}
	v := 0
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		v = v*10 + int(c-'0')
		if v > 1_000_000 {
			return 0, false
		}
	}
	return v, true
}

// nameOf returns a member's display name, falling back to a short address.
func nameOf(t *Tab, addr address) string {
	if m := memberOf(t, addr); m != nil && m.Name != "" {
		return m.Name
	}
	return ShortAddr(addr)
}

// participantNames lists who an expense was split between.
func participantNames(t *Tab, e Expense) string {
	var b strings.Builder
	for i, p := range e.Participants {
		if i > 0 {
			b.WriteString(", ")
		}
		b.WriteString(nameOf(t, p))
	}
	return b.String()
}

// remaining is the total of every debt still outstanding, in ugnot.
func remaining(t *Tab) int64 {
	var sum int64
	for _, net := range netBalances(t) {
		if net < 0 {
			sum -= net
		}
	}
	return sum
}

// signed renders a net balance with an explicit sign, in GNOT.
func signed(ugnot int64) string {
	if ugnot > 0 {
		return "+" + FormatAmount(ugnot)
	}
	return FormatAmount(ugnot)
}
