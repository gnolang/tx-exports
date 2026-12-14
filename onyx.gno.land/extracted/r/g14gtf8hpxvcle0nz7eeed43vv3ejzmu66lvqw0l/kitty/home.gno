package kitty

import (
	"chain/runtime"
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/settle"
)

const (
	scanKitties  = 500 // loops over all kitties look at the newest 500 only
	feedSize     = 10  // events kept for the home page's activity feed
	findRows     = 20
	listPageSize = 50
)

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Kitty\n\n")
	b.WriteString("*A kitty is the pot of money a group shares: a round of drinks, a trip, a flat's groceries.*\n\n")
	b.WriteString(button(splitLink(splitExample), "Try the calculator (no wallet)", "success"))
	if live := liveKitty(); live != nil {
		b.WriteString(button(realmLink(strconv.Itoa(live.ID)), "See a live kitty", ""))
	}
	b.WriteString(button(helpLink("NewKitty", "name", "", "myNickname", "", "members", ""), "Open a kitty", "outline"))
	b.WriteString("\n")
	b.WriteString("Log what each person paid and who it was for. Kitty keeps the running balance and works out the **fewest payments** that settle everyone up. ")
	b.WriteString("Pay in GNOT from a prefilled call form, or mark a cash payment as received. Every change is an event signed by the member who made it, balances come only from those events, and anyone can check the numbers.\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString("**1. Open**\n\nName the kitty and add your friends, or share the link and let them ask to join.\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("**2. Log**\n\nWho paid, how much, for whom: everyone, some of you, by weight (`ada*2`) or exact amounts.\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("**3. Settle**\n\nKitty finds the fewest payments. Pay in GNOT from the page; anything extra comes straight back.\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("## Try it: split a bill\n\n")
	b.WriteString("No wallet, no transaction: the Submit button only loads a results page. Type who paid what; everyone shares the total equally. Use a dot for decimals (36.5).\n\n")
	b.WriteString(splitForm(splitExample))
	b.WriteString("[Try the example](" + splitLink(splitExample) + "): with these five people Kitty needs 3 payments where the usual greedy method needs 4.\n\n")

	b.WriteString("## Open a kitty\n\n")
	b.WriteString("<gno-form exec=\"NewKitty\">\n")
	b.WriteString("  <gno-input name=\"name\" placeholder=\"Lisbon trip\" description=\"Kitty name\" required=\"true\" />\n")
	b.WriteString("  <gno-input name=\"myNickname\" placeholder=\"ada\" description=\"Your nickname (a-z, 0-9, - and _)\" required=\"true\" />\n")
	b.WriteString("  <gno-textarea name=\"members\" rows=\"2\" placeholder=\"g1...:bo, g1...:cy\" description=\"Friends to add now (optional, address:nickname)\" />\n")
	b.WriteString("</gno-form>\n\n")
	b.WriteString("Friends can also ask to join from the kitty page. Once the transaction is signed, the new kitty appears at the top of the list below " +
		"and on your own page, `u/<your address>`: paste your address in *Find your kitties* below.\n\n")
	b.WriteString(templates())

	b.WriteString("## Find your kitties\n\n")
	b.WriteString("Paste your address to see every kitty you are in, what you owe and what you are owed.\n\n")
	b.WriteString(userForm(""))
	b.WriteString("Or search kitty names:\n\n" + findForm(""))

	writeFeed(&b)

	b.WriteString("## Recent kitties\n\n")
	if lastID == 0 {
		b.WriteString("No kitties yet. Try the [calculator example](" + splitLink(splitExample) + ") first, or open the first kitty above.\n\n")
	} else {
		b.WriteString("| # | Kitty | Members | Spent | Status | Opened |\n|---|---|---|---|---|---|\n")
		count := 0
		for id := lastID; id >= 1 && id > lastID-scanKitties && count < 20; id-- {
			k := getKitty(id)
			if k == nil || k.Hidden {
				continue
			}
			count++
			b.WriteString("| " + strconv.Itoa(k.ID) + " | [" + md(k.Name) + "](" + realmLink(strconv.Itoa(k.ID)) + ") | " +
				strconv.Itoa(len(k.active())) + " | " + gnot(k.spent) + " " + k.unit() + " | " + k.status() + " | " +
				time.Unix(k.Created, 0).UTC().Format("2006-01-02") + " |\n")
		}
		b.WriteString("\n")
	}

	if lastID > 0 {
		b.WriteString("## Numbers\n\n")
		b.WriteString("| Kitties | Expenses logged | Spent through GNOT kitties | Settled in GNOT here |\n|---|---|---|---|\n")
		b.WriteString("| " + strconv.Itoa(lastID) + " | " + strconv.Itoa(totalExpenses) + " | " + gnot(totalSpent) + " GNOT | " + gnot(totalSent) + " GNOT |\n\n[More numbers](" + realmLink("stats") + ")\n\n")
	}

	b.WriteString("## For builders\n\n")
	b.WriteString("The settle-up maths is a small pure package you can import: [`" + settlePath() + "`](" +
		settleWebPath() + "). `settle.Minimal` returns the fewest possible payments " +
		"(an exact search over zero-sum groups, up to " + strconv.Itoa(settle.ExactLimit) + " people), `settle.Greedy` the fast n−1 plan, " +
		"and `SplitEqual` / `SplitWeighted` split a bill exactly, to the last unit.\n\n")
	b.WriteString("Other realms and `vm/qeval` can read the books: see the [read API](" + realmLink("api") + "). " +
		"A member's page is `" + realmPath() + ":u/<address>`.\n")
	return b.String()
}

// templates are the home page's quick starts: name and suggested tags.
func templates() string {
	ts := [][2]string{
		{"Trip", "#travel #lodging #food"},
		{"Flat share", "#rent #groceries #bills"},
		{"Dinner", "#food #drinks #tip"},
		{"Event", "#venue #tickets #supplies"},
	}
	var b, tags strings.Builder
	for _, t := range ts {
		b.WriteString(button(helpLink("NewKitty", "name", t[0], "myNickname", "", "members", ""), t[0], "outline"))
		tags.WriteString(" · **" + t[0] + "** `" + t[1] + "`")
	}
	return "Or start from a template:\n\n" + b.String() + "\nSuggested tags (start a note with one):" +
		strings.TrimPrefix(tags.String(), " ·") + "\n\n"
}

// liveKitty is the newest kitty with money spent in it, looking at the 20
// newest kitties at most; nil if there is none.
func liveKitty() *Kitty {
	for id := lastID; id >= 1 && id > lastID-20; id-- {
		if k := getKitty(id); k != nil && k.spent > 0 {
			return k
		}
	}
	return nil
}

// feed holds the latest feedSize notable events across all kitties as flat
// (kitty ID, event ID) pairs, oldest first.
var feed []int

// feedAdd records an event for the home page's activity feed.
func feedAdd(kid int, e *Event) {
	if !e.Kind.moves() && e.Kind != KindVoid && e.Kind != KindJoin && e.Kind != KindClose {
		return
	}
	feed = append(feed, kid, e.ID)
	if len(feed) > 2*feedSize {
		feed = append([]int{}, feed[2:]...)
	}
}

// writeFeed prints the activity feed, newest first.
func writeFeed(b *strings.Builder) {
	if len(feed) == 0 {
		return
	}
	b.WriteString("## Latest activity\n\n")
	for i := len(feed) - 2; i >= 0; i -= 2 {
		k := getKitty(feed[i])
		if k == nil || k.Hidden {
			continue
		}
		if e := k.event(feed[i+1]); e != nil {
			b.WriteString("- " + k.feedLine(e) + " · " + ago(e.Unix) + "\n")
		}
	}
	b.WriteString("\n")
}

// feedLine is one activity line: "ada logged 84 GNOT in [Friday night out]".
func (k *Kitty) feedLine(e *Event) string {
	in := " in [" + md(k.Name) + "](" + realmLink(strconv.Itoa(k.ID)) + ")"
	amt := " " + gnotShort(e.Amount) + " " + k.unit()
	switch e.Kind {
	case KindExpense:
		return k.label(e.Author) + " logged" + amt + in
	case KindSettle:
		return k.label(e.Payer) + " paid " + k.label(e.To) + amt + in
	case KindPayment:
		return k.label(e.To) + " got" + amt + " from " + k.label(e.Payer) + in
	case KindVoid:
		return k.label(e.Author) + " voided #" + strconv.Itoa(e.Target) + in
	case KindJoin:
		return k.label(e.Payer) + " joined" + in
	}
	return "everyone settled up" + in
}

// renderFind lists the newest kitties whose name contains q (any case).
func renderFind(query string) string {
	vals, _ := url.ParseQuery(query)
	q := strings.TrimSpace(vals.Get("q"))
	if len(q) > MaxNameLen {
		q = q[:MaxNameLen]
	}
	var b strings.Builder
	b.WriteString("# Find a kitty\n\n[Back to Kitty](" + realmLink("") + ")\n\n" + findForm(q))
	if q == "" {
		b.WriteString("Type part of a kitty's name.\n")
		return b.String()
	}
	lq := strings.ToLower(q)
	n := 0
	for id := lastID; id >= 1 && id > lastID-scanKitties && n < findRows; id-- {
		k := getKitty(id)
		if k == nil || k.Hidden || !strings.Contains(strings.ToLower(k.Name), lq) {
			continue
		}
		if n == 0 {
			b.WriteString("| # | Kitty | Members | Spent | Status |\n|---|---|---|---|---|\n")
		}
		n++
		b.WriteString("| " + strconv.Itoa(k.ID) + " | [" + md(k.Name) + "](" + realmLink(strconv.Itoa(k.ID)) + ") | " +
			strconv.Itoa(len(k.active())) + " | " + gnot(k.spent) + " " + k.unit() + " | " + k.status() + " |\n")
	}
	if n == 0 {
		b.WriteString("No kitty among the newest " + strconv.Itoa(scanKitties) + " has \"" + md(q) + "\" in its name.\n")
	}
	return b.String()
}

// findForm searches kitty names: gnoweb sends it to "find?q=...".
func findForm(q string) string {
	return "<gno-form path=\"find\">\n" +
		"  <gno-input name=\"q\" placeholder=\"Lisbon\" description=\"Part of a kitty's name\" value=\"" + attr(q) + "\" />\n" +
		"</gno-form>\n\n"
}

// renderList lists every listed kitty, newest first, listPageSize a page.
func renderList(page int) string {
	var b strings.Builder
	b.WriteString("# All kitties\n\n[Back to Kitty](" + realmLink("") + ")\n\n")
	if lastID == 0 {
		return b.String() + "No kitties yet.\n"
	}
	pages := (lastID + listPageSize - 1) / listPageSize
	if page < 1 || page > pages {
		return notFound()
	}
	b.WriteString("| # | Kitty | Members | Spent | Status | Opened |\n|---|---|---|---|---|---|\n")
	hi := lastID - (page-1)*listPageSize
	for id := hi; id >= 1 && id > hi-listPageSize; id-- {
		k := getKitty(id)
		if k == nil || k.Hidden {
			continue
		}
		b.WriteString("| " + strconv.Itoa(k.ID) + " | [" + k.title() + "](" + realmLink(strconv.Itoa(k.ID)) + ") | " +
			strconv.Itoa(len(k.active())) + " | " + gnot(k.spent) + " " + k.unit() + " | " + k.status() + " | " +
			time.Unix(k.Created, 0).UTC().Format("2006-01-02") + " |\n")
	}
	b.WriteString("\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(pages))
	if page > 1 {
		b.WriteString(" · [newer](" + realmLink("list/"+strconv.Itoa(page-1)) + ")")
	}
	if page < pages {
		b.WriteString(" · [older](" + realmLink("list/"+strconv.Itoa(page+1)) + ")")
	}
	return b.String() + "\n\nHidden kitties are left out.\n"
}

// renderGlobal is the ":stats" page: totals, biggest kitties, popular tags.
func renderGlobal() string {
	var b strings.Builder
	b.WriteString("# Kitty in numbers\n\n[Back to Kitty](" + realmLink("") + ")\n\n")
	b.WriteString("| Kitties | People (ever joined) | Expenses | Spent (GNOT kitties) | Settled in GNOT here |\n|---|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(lastID) + " | " + strconv.Itoa(byMember.Size()) + " | " + strconv.Itoa(totalExpenses) +
		" | " + gnot(totalSpent) + " GNOT | " + gnot(totalSent) + " GNOT |\n\n")

	// Top 5 GNOT kitties by spending, among the newest scanKitties.
	top := []*Kitty{}
	for id := lastID; id >= 1 && id > lastID-scanKitties; id-- {
		k := getKitty(id)
		if k == nil || k.Hidden || k.Unit != "" || k.spent == 0 {
			continue
		}
		top = append(top, k)
		for i := len(top) - 1; i > 0 && top[i].spent > top[i-1].spent; i-- {
			top[i], top[i-1] = top[i-1], top[i]
		}
		if len(top) > 5 {
			top = top[:5]
		}
	}
	b.WriteString("## Biggest kitties\n\n")
	if len(top) == 0 {
		b.WriteString("No GNOT spent yet.\n\n")
	} else {
		b.WriteString("| Kitty | Spent | Members | Status |\n|---|---|---|---|\n")
		for _, k := range top {
			b.WriteString("| [" + md(k.Name) + "](" + realmLink(strconv.Itoa(k.ID)) + ") | " + gnot(k.spent) + " GNOT | " +
				strconv.Itoa(len(k.active())) + " | " + k.status() + " |\n")
		}
		b.WriteString("\n")
	}

	// Tags of the last 50 events of the newest 30 kitties.
	count := map[string]int{}
	tags := []string{}
	for id := lastID; id >= 1 && id > lastID-30; id-- {
		k := getKitty(id)
		if k == nil {
			continue
		}
		n := 0
		k.eachEvent(true, func(e *Event) bool {
			n++
			if t := tagOf(e.Note); e.Kind == KindExpense && t != "" && k.voidOf(e.ID) == 0 {
				if count[t] == 0 {
					tags = append(tags, t)
				}
				count[t]++
			}
			return n < 50
		})
	}
	for i := 1; i < len(tags); i++ {
		for j := i; j > 0 && (count[tags[j]] > count[tags[j-1]] || count[tags[j]] == count[tags[j-1]] && tags[j] < tags[j-1]); j-- {
			tags[j], tags[j-1] = tags[j-1], tags[j]
		}
	}
	b.WriteString("## Most used tags\n\n")
	if len(tags) == 0 {
		b.WriteString("No tagged expenses yet: start a note with `#food`, `#travel`...\n")
	}
	for i, t := range tags {
		if i == 10 {
			break
		}
		n := strconv.Itoa(count[t]) + " expenses"
		if count[t] == 1 {
			n = "1 expense"
		}
		b.WriteString("- " + tagLabel(t) + ": " + n + "\n")
	}
	b.WriteString("\n*Biggest kitties: the newest " + strconv.Itoa(scanKitties) + " kitties. Tags: the latest 50 events of the newest 30.*\n")
	return b.String()
}

// renderAPI documents the read-only functions for other realms.
func renderAPI() string {
	var b strings.Builder
	b.WriteString("# Kitty read API\n\n[Back to Kitty](" + realmLink("") + ")\n\n")
	b.WriteString("Free to call from another realm (`import \"" + realmPath() + "\"`) or with `vm/qeval`. Amounts are ugnot.\n\n")
	b.WriteString("| Function | Returns |\n|---|---|\n")
	fns := [][2]string{
		{"Exists(id)", "whether kitty id exists"},
		{"Info(id)", "name, creator, closed, members, events"},
		{"Members(id)", "`address:nickname` pairs"},
		{"IsMember(id, addr)", "whether addr is in it"},
		{"PendingRequests(id)", "open join requests"},
		{"Balances(id)", "`address:ugnot` pairs"},
		{"BalanceOf(id, addr)", "one balance"},
		{"Transfers(id)", "the plan, `from>to:ugnot`"},
		{"NextPayment(id, addr)", "who addr pays next, and how much"},
		{"PlanFor(id, addr)", "addr's legs of the plan"},
		{"DebtsOf(addr)", "what addr owes across kitties"},
		{"KittiesOf(addr)", "the kitties addr is in"},
		{"Summary(id)", "a one-line status"},
		{"TagTotals(id)", "`tag:ugnot` pairs, largest first"},
		{"ExpensesOf(id, addr, max)", "IDs of expenses addr paid"},
		{"Presets(id)", "saved splits, `name=split;...`"},
		{"Recurring(id)", "recurring expenses, `event:days:next`"},
		{"Settings(id)", "every setting as JSON"},
		{"EventsSince(id, after, max)", "the log, for indexers"},
		{"EventJSON(id, n)", "one event as JSON"},
		{"Audit(id)", "`ok` when a replay of the log matches the balances"},
		{"Badge(id)", "an SVG status badge (markdown)"},
		{"KittyCount()", "how many kitties exist"},
		{"GlobalStats()", "kitties, expenses, spent, settled"},
		{"Search(q, max)", "IDs of kitties whose name contains q"},
	}
	for _, f := range fns {
		b.WriteString("| `" + f[0] + "` | " + f[1] + " |\n")
	}
	b.WriteString("\nExample: `gnokey query vm/qeval -data \"" + realmPath() + ".Balances(1)\" -remote " + rpcFor(runtime.ChainID()) + "`\n\n")
	b.WriteString("The settle-up maths is its own package, [`" + settlePath() + "`](" + settleWebPath() + "): `Minimal`, `MinimalN`, `Greedy`, " +
		"`Groups`, `Check`, `RoundPlan`, `Net`, `FromDebts`, `PlanFor`, `Ledger`, `SplitEqual`, `SplitWeighted`, `SplitPercent`.\n")
	return b.String()
}

// renderHelp is the cheat sheet: every way to write an amount and a split.
func renderHelp() string {
	var b strings.Builder
	b.WriteString("# Kitty cheat sheet\n\n[Back to Kitty](" + realmLink("") + ") · [Read API](" + realmLink("api") + ")\n\n")
	b.WriteString("## Amounts\n\n| You write | It means |\n|---|---|\n" +
		"| `12.5` | 12.5 GNOT (or the kitty's unit) |\n" +
		"| `12500000ugnot` | the same, in ugnot |\n" +
		"| `84+10%` | 84 plus a 10% tip or tax |\n" +
		"| `84+5` | 84 plus 5 |\n\n")
	b.WriteString("## Who paid\n\n| You write | It means |\n|---|---|\n" +
		"| *(empty)* or `me` | you |\n| `bo` or `g1...` | a member, by nickname or address |\n" +
		"| `ada:50,bo:30` | several payers |\n\n")
	b.WriteString("## Who shares it\n\n| You write | It means |\n|---|---|\n" +
		"| `all` / `everyone` | every member, by their default weight |\n" +
		"| `all-bo` / `all except bo,cy` | everyone but them |\n" +
		"| `ada,bo,cy` | those members, equally |\n" +
		"| `ada*2,bo` | by weight: ada counts twice |\n" +
		"| `ada:10,bo:2.5` | exact amounts that add up to the total |\n" +
		"| `ada:40%,bo:60%` | percentages that add up to 100% |\n" +
		"| `@flat` | a split saved with SavePreset |\n\n")
	b.WriteString("## Notes\n\nStart a note with `#tag` (`#food dinner`) to file it under a tag. Notes are up to " +
		strconv.Itoa(MaxNoteLen) + " bytes.\n\n")
	b.WriteString("## A receipt item by item\n\nAddItems: `pizza 12 ada,bo; wine 20 all; tip 5 all`\n\n")
	b.WriteString("## Fixing mistakes\n\nVoid (by event number), Correct (void and re-log in one call), " +
		"Dispute (flag an expense you share). Voids work within the kitty's void window (" + strconv.Itoa(defaultVoidHrs) + " hours by default).\n")
	return b.String()
}
