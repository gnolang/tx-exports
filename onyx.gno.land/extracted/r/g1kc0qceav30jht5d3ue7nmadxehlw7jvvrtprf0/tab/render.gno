package tab

import (
	"net/url"
	"strconv"
	"strings"

	"chain/runtime/unsafe"

	"gno.land/p/g1kc0qceav30jht5d3ue7nmadxehlw7jvvrtprf0/settle"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// webPath is this realm's path as gnoweb serves it, e.g. /r/g1kc0qceav30jht5d3ue7nmadxehlw7jvvrtprf0/tab.
var webPath string

func init() {
	webPath = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

// Render serves:
//
//	""                  home: open a tab, recent tabs
//	"3"                 tab #3
//	"3/ledger/2"        tab #3, older ledger pages
//	"u/g1..."           every tab an address is on
//	"find?addr=g1..."   same, from the lookup form
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "find"):
		if i := strings.IndexByte(path, '?'); i >= 0 {
			if q, err := url.ParseQuery(path[i+1:]); err == nil {
				return renderUser(strings.TrimSpace(q.Get("addr")))
			}
		}
		return renderUser("")
	case strings.HasPrefix(path, "u/"):
		return renderUser(path[2:])
	}

	parts := strings.Split(path, "/")
	id, err := strconv.Atoi(parts[0])
	if err != nil || id < 1 || !tabs.Has(pad(id)) {
		return "# Not found\n\nThere's no tab at that address. [Back to the bar](" + webPath + ")\n"
	}
	page := 1
	if len(parts) == 3 && parts[1] == "ledger" {
		if p, err := strconv.Atoi(parts[2]); err == nil && p > 0 {
			page = p
		}
	}
	return renderTab(getTab(id), page)
}

// --- home --------------------------------------------------------------------

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Tab\n\n")
	b.WriteString("*Run a tab with friends. Settle it in as few payments as possible.*\n\n")
	b.WriteString("Everyone logs what they paid for. Tab keeps a running balance for each person, ")
	b.WriteString("and when it's time to square up it works out the shortest list of who pays whom. ")
	b.WriteString("Tabs in GNOT can be paid off right here; the coins go straight to whoever is owed. ")
	b.WriteString("Tabs in any other currency keep score, and whoever gets paid confirms it.\n\n")

	b.WriteString("## Open a tab\n\n")
	b.WriteString("<gno-form exec=\"OpenTab\">\n")
	b.WriteString("  <gno-input name=\"name\" placeholder=\"Name, e.g. Lisbon trip\" required=\"true\" />\n")
	b.WriteString("  <gno-input name=\"currency\" placeholder=\"Currency: GNOT, USD, EUR... (default GNOT)\" />\n")
	b.WriteString("  <gno-input name=\"members\" placeholder=\"Friends' addresses, comma separated (optional)\" />\n")
	b.WriteString("  <gno-input name=\"nickname\" placeholder=\"Your nickname on this tab (optional)\" />\n")
	b.WriteString("</gno-form>\n\n")

	b.WriteString("## Find your tabs\n\n")
	b.WriteString("<gno-form path=\"find\">\n")
	b.WriteString("  <gno-input name=\"addr\" placeholder=\"Your address (g1...)\" />\n")
	b.WriteString("</gno-form>\n\n")

	if tabs.Size() > 0 {
		b.WriteString("## Latest tabs\n\n")
		b.WriteString("| | Tab | People | Spent |\n|---:|---|---:|---:|\n")
		tabs.ReverseIterateByOffset(0, 10, func(_ string, v any) bool {
			t := v.(*Tab)
			b.WriteString(ufmt.Sprintf("| %d | [%s](%s:%d) | %d | %s %s |\n",
				t.ID, sanitize.InlineText(t.Name), webPath, t.ID, len(t.members), t.fmt(t.spent), t.Currency))
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("---\n\n")
	b.WriteString(ufmt.Sprintf("%d tabs opened · %d payments recorded · %s GNOT paid through this realm\n\n",
		tabs.Size(), payments, fmtGNOT(gnotRouted)))
	b.WriteString("Settle-up maths lives in [p/g1kc0qceav30jht5d3ue7nmadxehlw7jvvrtprf0/settle](/p/g1kc0qceav30jht5d3ue7nmadxehlw7jvvrtprf0/settle), free for any realm to import.\n")
	return b.String()
}

// --- one tab -----------------------------------------------------------------

func renderTab(t *Tab, page int) string {
	var b strings.Builder
	plan := t.plan()

	b.WriteString("# " + sanitize.InlineText(t.Name) + "\n\n")
	b.WriteString(ufmt.Sprintf("Tab #%d · %s · %d %s · opened %s by %s\n\n",
		t.ID, t.Currency, len(t.members), plural(len(t.members), "person", "people"),
		t.CreatedAt.UTC().Format("2 Jan 2006"), t.who(t.CreatedBy)))

	if page > 1 {
		b.WriteString(ufmt.Sprintf("[← back to the tab](%s:%d)\n\n", webPath, t.ID))
		t.writeLedger(&b, page)
		return b.String()
	}

	// Where things stand.
	b.WriteString("## Where everyone stands\n\n")
	if t.ledger.Size() == 0 {
		b.WriteString("Nothing on the tab yet. Add the first bill below.\n\n")
	} else {
		if len(plan) == 0 {
			b.WriteString("> [!SUCCESS] All square\n> Nobody owes anybody. Drinks are on whoever moves first.\n\n")
		}
		b.WriteString(t.diagram(plan) + "\n\n")
	}
	b.WriteString("| Person | Bills picked up | Balance |\n|---|---:|---:|\n")
	for _, m := range t.members {
		paid, _ := t.paid.Get(m.String()).(int64)
		b.WriteString(ufmt.Sprintf("| %s | %s | %s |\n", t.who(m), t.fmt(paid), t.signed(t.netOf(m))))
	}
	b.WriteString(ufmt.Sprintf("\nTotal on the tab: **%s %s**", t.fmt(t.spent), t.Currency))
	if t.settled > 0 {
		b.WriteString(ufmt.Sprintf(" · paid back so far: %s %s", t.fmt(t.settled), t.Currency))
	}
	b.WriteString("\n\n")

	// Settle up.
	if len(plan) > 0 {
		b.WriteString("## Settle up\n\n")
		b.WriteString(ufmt.Sprintf("%d %s clear%s this tab:\n\n",
			len(plan), plural(len(plan), "payment", "payments"), plural(len(plan), "s", "")))
		for i, tr := range plan {
			from, to := address(tr.From), address(tr.To)
			b.WriteString(ufmt.Sprintf("%d. **%s** pays **%s** %s %s · ", i+1, t.who(from), t.who(to), t.fmt(tr.Amount), t.Currency))
			if t.isGNOT() {
				// .send pre-fills the coins on gnoweb's call page.
				b.WriteString(ufmt.Sprintf("[pay now](%s$help&func=Pay&tabID=%d&to=%s&.send=%dugnot)\n",
					webPath, t.ID, to.String(), tr.Amount))
			} else {
				b.WriteString(ufmt.Sprintf("[%s confirms it](%s$help&func=GotPaid&tabID=%d&from=%s&amount=%s)\n",
					t.who(to), webPath, t.ID, from.String(), t.fmt(tr.Amount)))
			}
		}
		b.WriteString("\n")
	}

	// Add a bill.
	b.WriteString("## Add a bill\n\n")
	b.WriteString("You can only log bills you paid yourself. Leave *split between* empty to share it with everyone, ")
	b.WriteString("or list nicknames/addresses, with `:2` for a double share (`ana:2, ben`).\n\n")
	b.WriteString("<gno-form exec=\"AddExpense\">\n")
	b.WriteString(ufmt.Sprintf("  <gno-input name=\"tabID\" type=\"number\" value=\"%d\" readonly=\"true\" description=\"Tab\" />\n", t.ID))
	b.WriteString("  <gno-input name=\"memo\" placeholder=\"What was it? e.g. Second round\" required=\"true\" />\n")
	b.WriteString(ufmt.Sprintf("  <gno-input name=\"amount\" placeholder=\"Amount in %s, e.g. 42.50\" required=\"true\" />\n", t.Currency))
	b.WriteString("  <gno-input name=\"among\" placeholder=\"Split between (empty = everyone)\" />\n")
	b.WriteString("</gno-form>\n\n")

	t.writeLedger(&b, 1)

	b.WriteString("## More\n\n")
	b.WriteString(ufmt.Sprintf("[Add someone](%s$help&func=AddMember&tabID=%d) · ", webPath, t.ID))
	b.WriteString(ufmt.Sprintf("[Set your nickname](%s$help&func=SetNickname&tabID=%d) · ", webPath, t.ID))
	b.WriteString(ufmt.Sprintf("[Record a payment you received](%s$help&func=GotPaid&tabID=%d) · ", webPath, t.ID))
	b.WriteString(ufmt.Sprintf("[Void a line](%s$help&func=Void&tabID=%d)\n", webPath, t.ID))
	return b.String()
}

func (t *Tab) writeLedger(b *strings.Builder, page int) {
	n := t.ledger.Size()
	b.WriteString("## Ledger\n\n")
	if n == 0 {
		b.WriteString("Empty.\n\n")
		return
	}
	b.WriteString("| # | What | Who | Total | Shared by |\n|---:|---|---|---:|---|\n")
	offset := (page - 1) * ledgerPage
	t.ledger.ReverseIterateByOffset(offset, ledgerPage, func(_ string, v any) bool {
		e := v.(*Entry)
		memo := sanitize.InlineText(e.Memo)
		amount := t.fmt(e.Amount)
		var who, split string
		if e.Kind == Expense {
			who = t.who(e.From)
			split = t.splitText(e)
		} else {
			who = t.who(e.From) + " → " + t.who(e.To)
			if e.OnChain {
				memo = "Paid in GNOT ✓"
			} else {
				memo = "Payment: " + memo
			}
		}
		if e.Voided {
			memo, amount = "~~"+memo+"~~ (voided)", "~~"+amount+"~~"
		}
		b.WriteString(ufmt.Sprintf("| %d | %s · %s | %s | %s | %s |\n",
			e.N, memo, e.At.UTC().Format("2 Jan"), who, amount, split))
		return false
	})
	b.WriteString("\n")
	if pages := (n + ledgerPage - 1) / ledgerPage; pages > 1 {
		if page > 1 {
			b.WriteString(ufmt.Sprintf("[← newer](%s:%d/ledger/%d) ", webPath, t.ID, page-1))
		}
		b.WriteString(ufmt.Sprintf("page %d of %d", page, pages))
		if page < pages {
			b.WriteString(ufmt.Sprintf(" [older →](%s:%d/ledger/%d)", webPath, t.ID, page+1))
		}
		b.WriteString("\n\n")
	}
}

func (t *Tab) splitText(e *Entry) string {
	even := evenSplit(e)
	if even && len(e.Shares) == len(t.members) {
		return "everyone"
	}
	parts := make([]string, len(e.Shares))
	for i, s := range e.Shares {
		parts[i] = t.who(s.Who)
		if !even {
			parts[i] += " " + t.fmt(s.Amount)
		}
	}
	out := strings.Join(parts, ", ")
	if even {
		each := t.fmt(e.Shares[len(e.Shares)-1].Amount) // the rounded-down share
		if e.Amount%int64(len(e.Shares)) != 0 {
			each = "~" + each
		}
		out += " · " + each + " each"
	}
	return out
}

// evenSplit reports whether shares differ by at most one unit (rounding).
func evenSplit(e *Entry) bool {
	lo, hi := e.Shares[0].Amount, e.Shares[0].Amount
	for _, s := range e.Shares {
		if s.Amount < lo {
			lo = s.Amount
		}
		if s.Amount > hi {
			hi = s.Amount
		}
	}
	return hi-lo <= 1
}

// --- one person --------------------------------------------------------------

func renderUser(addr string) string {
	a := address(addr)
	if !a.IsValid() {
		return "# Find your tabs\n\nThat doesn't look like a gno.land address. [Back](" + webPath + ")\n"
	}
	var b strings.Builder
	b.WriteString("# Tabs for " + shortAddr(a) + "\n\n")
	ids, _ := byMember.Get(a.String()).(*avl.Tree)
	if ids == nil || ids.Size() == 0 {
		b.WriteString("Not on any tabs yet. [Open one](" + webPath + ").\n")
		return b.String()
	}
	b.WriteString("| Tab | Currency | Your balance |\n|---|---|---:|\n")
	ids.ReverseIterate("", "", func(k string, _ any) bool {
		t := tabs.Get(k).(*Tab)
		b.WriteString(ufmt.Sprintf("| [%s](%s:%d) | %s | %s |\n",
			sanitize.InlineText(t.Name), webPath, t.ID, t.Currency, t.signed(t.netOf(a))))
		return false
	})
	return b.String()
}

// --- small helpers -----------------------------------------------------------

// who is how a member shows up on screen: their nickname, else a short address.
func (t *Tab) who(a address) string {
	if n, ok := t.nicks.Get(a.String()).(string); ok {
		return n
	}
	return shortAddr(a)
}

func (t *Tab) signed(n int64) string {
	switch {
	case n > 0:
		return "is owed **" + t.fmt(n) + "**"
	case n < 0:
		return "owes **" + t.fmt(-n) + "**"
	}
	return "square"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

// fmtGNOT drops the trailing zeros six decimals leave behind: 12.500000 -> 12.5.
func fmtGNOT(ugnot int64) string {
	s := settle.FormatAmount(ugnot, gnotDecimal)
	return strings.TrimSuffix(strings.TrimRight(s, "0"), ".")
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}
