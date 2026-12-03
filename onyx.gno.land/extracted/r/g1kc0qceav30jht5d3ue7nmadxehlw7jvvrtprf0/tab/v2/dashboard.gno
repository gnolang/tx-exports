package tab

import (
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	maxDashTabs  = 50  // tabs listed on one person's dashboard
	feedLen      = 8   // lines in the home page feed
	feedScan     = 300 // how far back a personal feed looks
	personalFeed = 10
)

// renderUser is one person's dashboard: totals per currency, what they need
// to do next, every tab they're on, and their recent activity.
func renderUser(addr string) string {
	a := address(addr)
	if !a.IsValid() {
		return "# Find your tabs\n\nThat doesn't look like a gno.land address. [Back](" + webPath + ")\n"
	}
	var b strings.Builder
	b.WriteString("# Your tabs\n\n")

	ids, _ := byMember.Get(a.String()).(*avl.Tree)
	if ids == nil || ids.Size() == 0 {
		b.WriteString(shortAddr(a) + " isn't on any tabs yet. [Open one](" + webPath + ").\n")
		return b.String()
	}
	b.WriteString(ufmt.Sprintf("%s · on %d %s · [open a new tab](%s)\n\n",
		shortAddr(a), ids.Size(), plural(ids.Size(), "tab", "tabs"), webPath))

	// One pass over the person's tabs collects everything the page needs.
	var mine []*Tab
	owe, owed := map[string]int64{}, map[string]int64{}
	var currencies []string
	ids.ReverseIterateByOffset(0, maxDashTabs, func(k string, _ any) bool {
		t := tabs.Get(k).(*Tab)
		mine = append(mine, t)
		if _, seen := owe[t.Currency]; !seen {
			currencies = append(currencies, t.Currency)
			owe[t.Currency], owed[t.Currency] = 0, 0
		}
		if n := t.netOf(a); n < 0 {
			owe[t.Currency] += -n
		} else {
			owed[t.Currency] += n
		}
		return false
	})

	// Totals, one row per currency: amounts in different currencies don't add up.
	b.WriteString("| | You owe | You're owed |\n|---|---:|---:|\n")
	for _, c := range currencies {
		t := &Tab{Currency: c, Decimals: decimalsOf(c)}
		b.WriteString(ufmt.Sprintf("| %s | %s | %s |\n", c, dash(owe[c], t), dash(owed[c], t)))
	}
	b.WriteString("\n")

	// To do: this person's lines from each tab's settle-up plan.
	b.WriteString("## Next steps\n\n")
	todo := 0
	for _, t := range mine {
		for _, tr := range t.plan() {
			from, to := address(tr.From), address(tr.To)
			link := ufmt.Sprintf("[%s](%s:%d)", sanitize.InlineText(t.Name), webPath, t.ID)
			amt := t.fmt(tr.Amount) + " " + t.Currency
			switch {
			case from == a && t.isGNOT():
				b.WriteString(ufmt.Sprintf("- Pay **%s** %s on %s · [pay now](%s$help&func=Pay&tabID=%d&to=%s&.send=%dugnot)\n",
					t.who(to), amt, link, webPath, t.ID, to.String(), tr.Amount))
			case from == a:
				b.WriteString(ufmt.Sprintf("- Pay **%s** %s on %s, then ask them to confirm it\n", t.who(to), amt, link))
			case to == a && t.isGNOT():
				b.WriteString(ufmt.Sprintf("- **%s** owes you %s on %s\n", t.who(from), amt, link))
			case to == a:
				b.WriteString(ufmt.Sprintf("- **%s** owes you %s on %s · [confirm when it arrives](%s$help&func=GotPaid&tabID=%d&from=%s&amount=%s)\n",
					t.who(from), amt, link, webPath, t.ID, from.String(), t.fmt(tr.Amount)))
			default:
				continue
			}
			todo++
		}
	}
	if todo == 0 {
		b.WriteString("Nothing to do. You're square on every tab.\n")
	}
	b.WriteString("\n")

	b.WriteString("## Tabs\n\n")
	b.WriteString("| Tab | People | Spent | You |\n|---|---:|---:|---|\n")
	for _, t := range mine {
		b.WriteString(ufmt.Sprintf("| [%s](%s:%d) | %d | %s %s | %s |\n",
			sanitize.InlineText(t.Name), webPath, t.ID, len(t.members), t.fmt(t.spent), t.Currency, t.yourPosition(a)))
	}
	if ids.Size() > maxDashTabs {
		b.WriteString(ufmt.Sprintf("\nShowing your %d most recent tabs.\n", maxDashTabs))
	}
	b.WriteString("\n")

	// Recent activity that involves this person.
	var lines []string
	scanned := 0
	activity.ReverseIterate("", "", func(_ string, v any) bool {
		scanned++
		ref := v.(activityRef)
		t := getTab(ref.Tab)
		if t.isMember(a) {
			if e := t.entry(ref.Entry); involves(e, a) {
				lines = append(lines, activityLine(t, e))
			}
		}
		return len(lines) >= personalFeed || scanned >= feedScan
	})
	if len(lines) > 0 {
		b.WriteString("## Recent activity\n\n")
		for _, l := range lines {
			b.WriteString("- " + l + "\n")
		}
	}
	return b.String()
}

// writeFeed adds the latest activity across every tab, for the home page.
func writeFeed(b *strings.Builder) {
	if activity.Size() == 0 {
		return
	}
	b.WriteString("## Latest activity\n\n")
	activity.ReverseIterateByOffset(0, feedLen, func(_ string, v any) bool {
		ref := v.(activityRef)
		t := getTab(ref.Tab)
		b.WriteString("- " + activityLine(t, t.entry(ref.Entry)) + "\n")
		return false
	})
	b.WriteString("\n")
}

// activityLine describes one ledger entry in a sentence, with a link to its tab.
func activityLine(t *Tab, e *Entry) string {
	amt := t.fmt(e.Amount) + " " + t.Currency
	var s string
	switch {
	case e.Kind == Expense:
		s = ufmt.Sprintf("**%s** paid %s for *%s*", t.who(e.From), amt, sanitize.InlineText(e.Memo))
	case e.OnChain:
		s = ufmt.Sprintf("**%s** paid **%s** %s on chain ✓", t.who(e.From), t.who(e.To), amt)
	default:
		s = ufmt.Sprintf("**%s** got %s from **%s** (%s)", t.who(e.To), amt, t.who(e.From), sanitize.InlineText(e.Memo))
	}
	if e.Voided {
		s = "~~" + s + "~~ (voided)"
	}
	return ufmt.Sprintf("%s · [%s](%s:%d) · %s", s, sanitize.InlineText(t.Name), webPath, t.ID, e.At.UTC().Format("2 Jan"))
}

func involves(e *Entry, a address) bool {
	if e.From == a || e.To == a {
		return true
	}
	for _, s := range e.Shares {
		if s.Who == a {
			return true
		}
	}
	return false
}

// yourPosition is signed() in the second person, for someone's own dashboard.
func (t *Tab) yourPosition(a address) string {
	switch n := t.netOf(a); {
	case n > 0:
		return "you're owed **" + t.fmt(n) + "**"
	case n < 0:
		return "you owe **" + t.fmt(-n) + "**"
	}
	return "square"
}

func dash(n int64, t *Tab) string {
	if n == 0 {
		return "—"
	}
	return "**" + t.fmt(n) + "**"
}

func decimalsOf(currency string) int {
	_, d := currencyInfo(currency)
	return d
}
