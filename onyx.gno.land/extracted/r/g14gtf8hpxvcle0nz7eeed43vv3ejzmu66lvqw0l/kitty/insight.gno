package kitty

import (
	"net/url"
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/settle"
)

// tagRows caps the tag page's table.
const tagRows = 100

// renderTag lists the expenses filed under one #tag, newest first.
func renderTag(k *Kitty, tag string) string {
	tag = tagOf("#" + tag)
	if tag == "" {
		return notFound()
	}
	var b strings.Builder
	u := " " + k.unit()
	var total, all int64
	rows := []*Event{}
	n := 0
	k.eachEvent(true, func(e *Event) bool {
		if e.Kind != KindExpense || k.voidOf(e.ID) != 0 {
			return true
		}
		all += e.Amount
		if tagOf(e.Note) == tag {
			total += e.Amount
			if n++; n <= tagRows {
				rows = append(rows, e)
			}
		}
		return true
	})
	b.WriteString(k.head(tagLabel(tag)))
	if n == 0 {
		return b.String() + "No expenses are tagged #" + tag + ". Start a note with `#" + tag + "` to file one here.\n"
	}
	b.WriteString("**" + gnot(total) + u + "** over " + strconv.Itoa(n) + " expenses, " + percent(total, all) +
		" of all spending (" + gnot(all) + u + "). Average " + gnotShort(total/int64(n)) + u + ".\n\n")
	b.WriteString("| # | When (UTC) | What | Note |\n|---|---|---|---|\n")
	for _, e := range rows {
		b.WriteString("| " + k.evLink(e.ID) + " | " + e.When().Format("Jan 2 15:04") + " | " + k.describe(e) + " | " + md(e.Note) + " |\n")
	}
	if n > tagRows {
		b.WriteString("\nThe " + strconv.Itoa(tagRows) + " newest of " + strconv.Itoa(n) + ".\n")
	}
	return b.String()
}

// tagLink is tagLabel linked to the tag's page ("untagged" stays plain).
func (k *Kitty) tagLink(tag string) string {
	if tag == "" {
		return tagLabel(tag)
	}
	return "[" + tagLabel(tag) + "](" + realmLink(strconv.Itoa(k.ID)+"/tag/"+tag) + ")"
}

// renderStats shows paid vs share, top payers, the average expense, the
// busiest day and spending over time.
func renderStats(k *Kitty) string {
	var b strings.Builder
	st := k.stats()
	u := " " + k.unit()
	b.WriteString(k.head("stats"))
	if st.Expenses == 0 {
		return b.String() + "No expenses yet.\n"
	}
	perDay := map[int64]int64{}
	count := map[int64]int{}
	first, last := int64(-1), int64(0)
	k.eachEvent(false, func(e *Event) bool {
		if e.Kind == KindExpense && k.voidOf(e.ID) == 0 {
			d := e.Unix / 86400
			perDay[d] += e.Amount
			count[d]++
			if first < 0 {
				first = d
			}
			last = d
		}
		return true
	})
	busy := first
	for d, v := range perDay {
		if v > perDay[busy] || (v == perDay[busy] && d < busy) {
			busy = d
		}
	}
	day := func(d int64) string { return time.Unix(d*86400, 0).UTC().Format("2 Jan 2006") }
	b.WriteString("| Expenses | Total | Average expense | Busiest day |\n|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(st.Expenses) + " | " + gnot(st.Total) + u + " | " + gnotShort(st.Total/int64(st.Expenses)) + u +
		" | " + day(busy) + ": " + gnot(perDay[busy]) + u + " over " + strconv.Itoa(count[busy]) + " |\n\n")

	rows := []pair{}
	payers := []*Member{}
	for _, m := range k.Members {
		p, s := st.Paid[m.Addr], st.Share[m.Addr]
		if p != 0 || s != 0 {
			rows = append(rows, pair{k.label(m.Addr), p, s})
		}
		if p > 0 {
			payers = append(payers, m)
		}
	}
	b.WriteString("## Paid and share per member\n\n" + pairChart(rows) + "\n\n")
	b.WriteString("A blue bar longer than the orange one: paid more than their share (before payments).\n\n## Top payers\n\n")
	for i := 1; i < len(payers); i++ { // insertion sort, most paid first
		for j := i; j > 0 && st.Paid[payers[j].Addr] > st.Paid[payers[j-1].Addr]; j-- {
			payers[j], payers[j-1] = payers[j-1], payers[j]
		}
	}
	for i, m := range payers {
		if i == 5 {
			break
		}
		b.WriteString(strconv.Itoa(i+1) + ". **" + k.label(m.Addr) + "** " + gnot(st.Paid[m.Addr]) + u + " (" + percent(st.Paid[m.Addr], st.Total) + ")\n")
	}
	vals, size := buckets(perDay, first, last)
	per := "day"
	if size == 7 {
		per = "week"
	} else if size > 7 {
		per = strconv.FormatInt(size/7, 10) + " weeks"
	}
	b.WriteString("\n## Spending over time\n\nPer " + per + ", in" + u + ".\n\n" + timelineChart(vals, day(first), day(last)) + "\n\n")
	if len(st.Tags) > 0 {
		b.WriteString("## Tags\n\n")
		for _, t := range st.Tags {
			b.WriteString("- " + k.tagLink(t.Tag) + ": " + gnot(t.Amount) + u + " (" + percent(t.Amount, st.Total) + ")\n")
		}
	}
	return b.String()
}

// renderExplain walks through how the plan on the kitty page was found.
func renderExplain(k *Kitty) string {
	var b strings.Builder
	u := " " + k.unit()
	b.WriteString(k.head("how the plan was found"))
	bs := []settle.Balance{}
	b.WriteString("## 1. Balances\n\nEach balance is what a member paid minus their shares, plus payments sent, minus payments received. Only members who are not square take part.\n\n")
	for _, x := range k.balances() {
		if x.Amount != 0 {
			bs = append(bs, x)
			b.WriteString("- **" + k.name(x.ID) + "** " + signedGNOT(x.Amount) + u + "\n")
		}
	}
	n := len(bs)
	if n == 0 {
		return b.String() + "Everyone is square: nothing to plan.\n"
	}
	ts := k.transfers()
	b.WriteString("\nThey sum to zero, so " + strconv.Itoa(n) + " people can always settle in at most " + strconv.Itoa(n-1) + " payments.\n\n## 2. Groups\n\n")
	if n > pageExactLimit {
		b.WriteString("More than " + strconv.Itoa(pageExactLimit) + " people are not square, so the exact search (which doubles with each person) is skipped " +
			"and Kitty uses the greedy method: the biggest debtor pays the biggest creditor, again and again. That takes at most " +
			strconv.Itoa(n-1) + " payments; here " + strconv.Itoa(len(ts)) + ".\n\n" + k.planList(ts))
		return b.String()
	}
	gs, err := settle.Groups(bs)
	check(err)
	b.WriteString("A plan splits people into groups that only pay each other, and a group of k people needs at least k−1 payments. " +
		"So the fewest payments is " + strconv.Itoa(n) + " minus the largest number of groups whose balances each sum to zero. " +
		"Kitty checks all " + strconv.Itoa(1<<uint(n)) + " subsets of the " + strconv.Itoa(n) + " people and finds " + strconv.Itoa(len(gs)) + ".\n\n")
	b.WriteString("## 3. Payments per group\n\n")
	for i, g := range gs {
		gt, err := settle.Greedy(g)
		check(err)
		pl := " payments"
		if len(gt) == 1 {
			pl = " payment"
		}
		b.WriteString("**Group " + strconv.Itoa(i+1) + "** (" + groupNames(g, k.name) + "): " + strconv.Itoa(len(g)) + " people, " +
			strconv.Itoa(len(gt)) + pl + "\n\n" + k.planList(gt) + "\n")
	}
	b.WriteString("Total: " + strconv.Itoa(n) + " − " + strconv.Itoa(len(gs)) + " = **" + strconv.Itoa(len(ts)) + " payments**, the fewest possible.\n\n## 4. Compared with greedy\n\n")
	g, err := settle.Greedy(bs)
	check(err)
	if len(g) > len(ts) {
		b.WriteString("The usual greedy method, over everyone at once, needs " + strconv.Itoa(len(g)) + ":\n\n" + k.planList(g))
	} else {
		b.WriteString("Here the usual greedy method also needs " + strconv.Itoa(len(g)) + ": no shortcut to find.\n")
	}
	return b.String()
}

// groupsNote names the independent zero-sum groups when there are several,
// "Kitty found 2 independent groups: {ada, di} and {bo, cy, eve}", or "".
func groupsNote(bs []settle.Balance, name func(string) string) string {
	gs, err := settle.Groups(bs)
	if err != nil || len(gs) < 2 {
		return ""
	}
	parts := make([]string, len(gs))
	n := 0
	for i, g := range gs {
		parts[i] = "{" + groupNames(g, name) + "}"
		n += len(g)
	}
	return "Kitty found " + strconv.Itoa(len(gs)) + " independent groups: " + strings.Join(parts[:len(gs)-1], ", ") +
		" and " + parts[len(gs)-1] + ". Each settles on its own, so " + strconv.Itoa(n) + " people need only " +
		strconv.Itoa(n-len(gs)) + " payments.\n\n"
}

// groupNames lists a group's members alphabetically: "ada, di".
func groupNames(g []settle.Balance, name func(string) string) string {
	ns := make([]string, len(g))
	for i, x := range g {
		ns[i] = name(x.ID)
	}
	sort.Sort(sort.StringSlice(ns))
	return strings.Join(ns, ", ")
}

// planList is a markdown list of payments with member labels.
func (k *Kitty) planList(ts []settle.Transfer) string {
	var b strings.Builder
	for _, t := range ts {
		b.WriteString("- **" + k.name(t.From) + "** pays **" + k.name(t.To) + "** " + gnot(t.Amount) + " " + k.unit() + "\n")
	}
	return b.String()
}

// renderWhatIf shows balances and the plan as if an expense were added.
// Nothing is saved: it is a query.
func renderWhatIf(k *Kitty, query string) string {
	var b strings.Builder
	id, u := strconv.Itoa(k.ID), " "+k.unit()
	vals, _ := url.ParseQuery(query)
	amount, payer, split := vals.Get("amount"), vals.Get("payer"), vals.Get("split")
	b.WriteString(k.head("what if?"))
	if len(amount) > 40 || len(payer) > 300 || len(split) > 500 {
		amount, payer, split = "", "", ""
		b.WriteString("> [!WARNING]\n> That input is too long.\n\n")
	}
	if split == "" {
		split = "all"
	}
	b.WriteString("Try an expense before logging it: no wallet, no transaction.\n\n<gno-form path=\"" + id + "/whatif\">\n" +
		"  <gno-input name=\"amount\" placeholder=\"30\" description=\"Amount\" value=\"" + attr(amount) + "\" />\n" +
		"  <gno-input name=\"payer\" placeholder=\"" + attr(k.argName(k.Creator)) + "\" description=\"Who paid (or ada:20,bo:10)\" value=\"" + attr(payer) + "\" />\n" +
		"  <gno-input name=\"split\" description=\"For whom: all, ada,bo, ada*2,bo or ada:10,bo:20\" value=\"" + attr(split) + "\" />\n</gno-form>\n\n")
	if p := normNick(payer); amount == "" && !strings.Contains(payer, ":") || p == "" || p == "me" {
		return b.String() + "Give an amount and who paid (a nickname or address).\n"
	}
	e, msg := k.tryExpense(amount, payer, split)
	if msg != "" {
		return b.String() + "> [!WARNING]\n> " + md(msg) + "\n"
	}
	after := map[address]int64{}
	for _, p := range e.Payers() {
		after[p.Member] += p.Amount
	}
	for i, a := range e.SharedBy {
		after[a] -= e.ShareAmt[i]
	}
	bs := []settle.Balance{}
	b.WriteString("If " + k.payerNames(e) + " paid **" + gnot(e.Amount) + u + "**, shared by " + strconv.Itoa(len(e.SharedBy)) + ":\n\n")
	b.WriteString("| Member | Now | After | Change |\n|---|---|---|---|\n")
	for _, m := range k.Members {
		d := after[m.Addr]
		bs = append(bs, settle.Balance{ID: string(m.Addr), Amount: m.Net + d})
		if m.Net != 0 || d != 0 {
			b.WriteString("| " + k.label(m.Addr) + " | " + signedGNOT(m.Net) + " | " + signedGNOT(m.Net+d) + " | " + signedGNOT(d) + " |\n")
		}
	}
	ts, err := settle.MinimalN(bs, pageExactLimit)
	check(err)
	b.WriteString("\n**Who pays whom then** (" + strconv.Itoa(len(ts)) + " payments, now " + strconv.Itoa(len(k.transfers())) + "):\n\n")
	if len(ts) == 0 {
		b.WriteString("Everyone would be square.\n")
	}
	b.WriteString(k.planList(ts) + "\nNothing was saved.")
	if !k.Closed {
		b.WriteString(" [Log it for real](" + helpLink("AddExpense", "id", id, "amount", amount, "payer", payer, "splitAmong", split, "note", "") + ").")
	}
	return b.String() + "\n"
}

// tryExpense builds an expense like AddExpense would, without logging it,
// and turns a parse error into a message.
func (k *Kitty) tryExpense(amount, payer, split string) (e *Event, msg string) {
	defer func() {
		if r := recover(); r != nil {
			msg, _ = r.(string)
			msg = strings.TrimPrefix(msg, "kitty: ")
			if msg == "" || len(msg) > 120 {
				msg = "could not read that expense"
			}
		}
	}()
	return k.newExpense("", amount, payer, split, "", ""), ""
}

// renderSummary is a plain-text summary to paste into a group chat.
func renderSummary(k *Kitty) string {
	var b strings.Builder
	st := k.stats()
	ts := k.transfers()
	u := " " + k.unit()
	b.WriteString(k.head("summary") + "Copy this into your group chat:\n\n```text\n")
	b.WriteString(strings.ReplaceAll(k.Name, "`", "'") + " (Kitty #" + strconv.Itoa(k.ID) + ")\n")
	b.WriteString("Spent: " + gnot(st.Total) + u + " over " + strconv.Itoa(st.Expenses) + " expenses\n\n")
	switch {
	case len(ts) == 0:
		b.WriteString("All square: nobody owes anything.\n")
	default:
		b.WriteString("Who pays whom:\n")
		for _, t := range ts {
			b.WriteString("- " + k.name(t.From) + " pays " + k.name(t.To) + " " + gnot(t.Amount) + u + "\n")
		}
	}
	if st.Expenses > 0 {
		b.WriteString("\nPaid / share:\n")
		for _, m := range k.Members {
			if p, s := st.Paid[m.Addr], st.Share[m.Addr]; p != 0 || s != 0 {
				b.WriteString("- " + k.label(m.Addr) + ": " + gnot(p) + " / " + gnot(s) + "\n")
			}
		}
	}
	b.WriteString("\nDetails and pay buttons: " + realmPath() + ":" + strconv.Itoa(k.ID) + "\n```\n")
	return b.String()
}

// cashUnit is the step of the cash-friendly plan: 0.5 of the kitty's unit.
const cashUnit = ugnotPerGNOT / 2

// renderCash is the plan rounded to cashUnit by settle.RoundPlan, with the
// leftovers (dust) it leaves.
func renderCash(k *Kitty) string {
	var b strings.Builder
	id := strconv.Itoa(k.ID)
	u := " " + k.unit()
	b.WriteString("# " + md(k.Name) + " — cash-friendly plan\n\n")
	b.WriteString("[Exact plan](" + realmLink(id) + ") · every amount below is a multiple of 0.5" + u + ", easy to pay in notes and coins.\n\n")
	plan, dust, err := settle.RoundPlan(k.transfers(), cashUnit)
	if err != nil {
		return b.String() + "> [!WARNING]\n> " + md(err.Error()) + "\n"
	}
	if len(plan) == 0 && len(dust) == 0 {
		return b.String() + "All square: nobody owes anything.\n"
	}
	for _, t := range plan {
		from, to := address(t.From), address(t.To)
		b.WriteString("- **" + k.label(from) + "** pays **" + k.label(to) + "** " + gnot(t.Amount) + u)
		if !k.Closed {
			rec := t.Amount // never record more than is owed
			if p := k.payable(from, to); rec > p {
				rec = p
			}
			b.WriteString(" · [" + k.label(to) + ": got it](" +
				helpLink("RecordPayment", "id", id, "from", k.argName(from), "amount", gnot(rec), "note", "cash") + ")")
		}
		b.WriteString("\n")
	}
	if len(dust) > 0 {
		b.WriteString("\n**Left after rounding** (each under 0.5" + u + "):\n\n")
		for _, d := range dust {
			if d.Amount > 0 {
				b.WriteString("- " + k.label(address(d.ID)) + " is still owed " + gnot(d.Amount) + u + "\n")
			} else {
				b.WriteString("- " + k.label(address(d.ID)) + " still owes " + gnot(-d.Amount) + u + "\n")
			}
		}
		b.WriteString("\nRounding moves at most 0.5" + u + " per person. Forgive the crumbs, or settle them with the [exact plan](" +
			realmLink(id) + "). The *got it* links record at most what is owed, so the books stay exact.\n")
	}
	return b.String()
}

// head is the title and back link of a kitty's sub-pages.
func (k *Kitty) head(title string) string {
	return "# " + md(k.Name) + " — " + title + "\n\n[Back to the kitty](" + realmLink(strconv.Itoa(k.ID)) + ")\n\n"
}

// name labels a settle ID (an address) for display.
func (k *Kitty) name(id string) string { return k.label(address(id)) }
