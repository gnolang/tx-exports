package kitty

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/settle"
)

func renderKitty(k *Kitty) string {
	var b strings.Builder
	id := strconv.Itoa(k.ID)
	st := k.stats()
	ts := k.transfers()
	u := " " + k.unit()

	b.WriteString("# " + k.title() + "\n\n")
	if k.Desc != "" {
		b.WriteString("*" + md(k.Desc) + "*\n\n")
	}
	b.WriteString("Kitty #" + id + " · " + k.status() + " · opened " + time.Unix(k.Created, 0).UTC().Format("2 Jan 2006") +
		" by " + k.label(k.Creator) + " · " + strconv.Itoa(len(k.active())) + " members · " +
		strconv.Itoa(st.Expenses) + " expenses · " + gnot(st.Total) + u + " spent" + "\n\n")
	b.WriteString(k.recurringNotice())
	b.WriteString(k.budgetBlock())
	if k.Closed {
		b.WriteString("> [!SUCCESS] Closed\n> Everyone was square when " + k.label(k.Creator) +
			" closed this kitty. It is read-only until it is reopened.\n\n")
	}
	// Join requests are the creator's to-do: right under the header.
	b.WriteString(k.pendingBlock())
	b.WriteString(k.disputeBlock())
	if !k.Closed {
		b.WriteString(k.welcomeTips())
	}

	// Who pays whom first: it is what people come here for.
	b.WriteString("## Who pays whom\n\n")
	switch {
	case len(ts) == 0 && st.Expenses == 0 && k.Closed:
		b.WriteString("Nothing to settle: no expenses were logged.\n\n")
	case len(ts) == 0 && st.Expenses == 0:
		b.WriteString("Nothing to settle yet. Add the first expense below.\n\n")
	case len(ts) == 0:
		b.WriteString("> [!SUCCESS] All square\n> Nobody owes anything.\n\n")
	default:
		if !k.Closed {
			b.WriteString("*Each button opens a prefilled call form: sign it with a browser wallet (e.g. Adena) " +
				"connected to this network, or copy the gnokey command it shows.*\n\n")
		}
		b.WriteString(k.planCards(ts))
		if !k.Closed && k.Unit == "" {
			b.WriteString(k.payAllButtons(ts))
		}
		b.WriteString(k.planNote(ts) + " Paying cash? See the [cash-friendly plan](" + realmLink(id+"/cash") + "), rounded to 0.5" + u + ".\n\n")
		if len(ts) > 1 {
			b.WriteString(debtGraph(ts, k.name) + "\n\n")
		}
		if k.openCount() <= pageExactLimit {
			b.WriteString(groupsNote(k.balances(), k.name))
		}
		b.WriteString("[How was this plan found?](" + realmLink(id+"/explain") + ") · [Summary for the group chat](" + realmLink(id+"/summary") + ")\n\n")
	}
	if st.Expenses == 0 {
		cells := []string{}
		for _, m := range k.Members {
			cells = append(cells, k.memberCell(m))
		}
		b.WriteString("**Members:** " + strings.Join(cells, ", ") + "\n\n")
	}

	if st.Expenses > 0 {
		b.WriteString("## Balances\n\n")
		bars := []bar{}
		for _, m := range k.Members {
			bars = append(bars, bar{Label: k.label(m.Addr), Value: k.balance(m.Addr)})
		}
		b.WriteString(balanceChart(bars) + "\n\n")
		b.WriteString("| Member | Paid | Share | Balance |\n|---|---|---|---|\n")
		for _, m := range k.Members {
			bal := k.balance(m.Addr)
			status := signedGNOT(bal)
			switch {
			case bal > 0:
				status += " (is owed)"
			case bal < 0:
				status += " (owes)"
			}
			b.WriteString("| " + k.memberCell(m) + " | " + gnot(st.Paid[m.Addr]) + " | " + gnot(st.Share[m.Addr]) + " | " + status + " |\n")
		}
		b.WriteString("\nAmounts in" + u + ". *Paid* and *Share* count expenses; *Balance* also counts payments made.\n\n")
	}

	if !k.Closed {
		b.WriteString("## Add an expense\n\n")
		b.WriteString("Members only. Log what you paid; everyone ticked shares it equally.\n\n")
		if who, ok := k.nextRound(st); ok {
			b.WriteString("> [!TIP] Next round's on **" + k.label(who) + "** (owes " + gnotShort(-k.balance(who)) + u + ")\n" +
				"> Whoever owes the most buys the next round: it shrinks their debt without anyone paying back.\n\n")
			b.WriteString(button(helpLink("AddExpense", "id", id, "payer", k.argName(who), "splitAmong", "all", "note", "#drinks round"),
				k.label(who)+" pays the next round", "tip") + "\n")
		}
		b.WriteString(k.expenseForm())
		b.WriteString("\nNot sure yet? [See what it would change](" + realmLink(id+"/whatif") + ") before logging it.\n")
		b.WriteString("\nUntick people who were not part of it. For other splits use the " +
			"[full form](" + helpLink("AddExpense", "id", id, "amount", "", "payer", "me", "splitAmong", "all", "note", "") + "): " +
			"`all` splits equally among everyone, `ada*2,bo,cy` splits by weight, `ada:10,bo:2.5` gives exact amounts, `ada:40%,bo:60%` percentages. " +
			"Add a tip or tax in the amount: `84+10%` or `84+5`. Start the note with a tag like `#food` to see where the money went.\n\n")
		payers := ""
		for i, m := range k.active() {
			if i < 2 {
				payers += k.argName(m.Addr) + ":" + strconv.Itoa(50-20*i) + ","
			}
		}
		b.WriteString("Several people paid one bill? [Split the payment](" + helpLink("AddExpense", "id", id, "amount", "", "payer", strings.TrimSuffix(payers, ","), "splitAmong", "all", "note", "") +
			"). Shared a receipt? [Log it item by item](" + helpLink("AddItems", "id", id, "payer", "me", "items", "pizza 12 all; wine 20 all; tip 5 all", "note", "") +
			"). To fix, repeat, comment on or dispute an expense, open it in the history.\n\n")
	}

	if st.Expenses > 0 {
		b.WriteString("## Where the money went\n\n")
		b.WriteString("Total **" + gnot(st.Total) + u + "** over " + strconv.Itoa(st.Expenses) + " expenses")
		if st.Biggest != nil {
			b.WriteString(" · biggest: " + gnot(st.Biggest.Amount) + u)
			if st.Biggest.Note != "" {
				b.WriteString(" (" + md(st.Biggest.Note) + ")")
			}
			b.WriteString(", paid by " + k.payerNames(st.Biggest))
		}
		b.WriteString("\n\n")
		untagged := false
		for _, t := range st.Tags {
			if t.Tag == "" {
				untagged = true
			}
		}
		if len(st.Tags) > 1 || (len(st.Tags) == 1 && st.Tags[0].Tag != "") {
			tagBars := []bar{}
			for _, t := range st.Tags {
				tagBars = append(tagBars, bar{Label: tagLabel(t.Tag), Value: t.Amount})
			}
			b.WriteString(barChart("Spending by tag", tagBars, u) + "\n\n")
			b.WriteString("| Tag | Spent (" + k.unit() + ") | Share | Expenses |\n|---|---|---|---|\n")
			for _, t := range st.Tags {
				b.WriteString("| " + k.tagLink(t.Tag) + " | " + gnot(t.Amount) + " | " + percent(t.Amount, st.Total) + " | " + strconv.Itoa(t.Count) + " |\n")
			}
			b.WriteString("\n")
		}
		b.WriteString("[More stats](" + realmLink(id+"/stats") + "): paid vs share, top payers, spending over time.\n\n")
		if untagged {
			b.WriteString("Tag an expense by starting its note with `#food` (or `#drinks`, `#transport`, `#stay`...).\n\n")
		}
	}

	b.WriteString("## Recent activity\n\n")
	if k.count == 0 {
		b.WriteString("No activity yet.\n\n")
	} else {
		k.writeEvents(&b, k.count, 10)
		b.WriteString("\n[Full history (" + strconv.Itoa(k.count) + " events)](" + realmLink(id+"/history") + ") · " +
			"[Export CSV](" + realmLink(id+"/csv") + ") · [JSON](" + realmLink(id+"/json") + ") · [Badge](" + realmLink(id+"/badge") + ")\n\n")
		b.WriteString(k.pageLinks() + "\n\n")
	}

	if !k.Closed {
		b.WriteString("## Not in this kitty yet?\n\n")
		b.WriteString("<gno-form exec=\"RequestJoin\">\n")
		b.WriteString("  <gno-input name=\"id\" value=\"" + id + "\" placeholder=\"Kitty number\" readonly=\"true\" description=\"" + attr(k.joinHint()) + "\" />\n")
		b.WriteString("  <gno-input name=\"nickname\" placeholder=\"your nickname\" required=\"true\" />\n")
		b.WriteString("</gno-form>\n\n")
	}

	b.WriteString("## Manage\n\n")
	b.WriteString("<gno-details summary=\"Nickname, members, settings, mistakes, closing\">\n\n")
	if !k.Closed {
		b.WriteString("- [Set your nickname](" + helpLink("SetNickname", "id", id, "nickname", "") + ")\n")
		b.WriteString("- [Add a member by address](" + helpLink("AddMember", "id", id, "member", "", "nickname", "") + ") (creator, admins)\n")
		if k.money == 0 {
			// Same condition RemoveMember checks: only before money moves.
			b.WriteString("- [Remove a member](" + helpLink("RemoveMember", "id", id, "member", "") +
				") (creator, only until the first expense: fixes a mistyped address)\n")
		}
		b.WriteString("- [Void a wrong expense or payment](" + helpLink("Void", "id", id, "eventID", "", "reason", "") +
			") (within " + strconv.Itoa(k.voidHours()) + " hours, by whoever logged it, its payer, anyone it charges, or the creator; it stays in the history, struck through)\n")
		b.WriteString("- [Leave the kitty](" + helpLink("Leave", "id", id) + ") (once your balance is 0; ask to join to come back)" +
			" · [confirm you are in](" + helpLink("Confirm", "id", id) + ") (if someone added you: clears your *invited* badge)\n")
		b.WriteString("- [Close the kitty](" + helpLink("Close", "id", id) + ") (creator, once everyone is square)\n")
		b.WriteString(k.settingsLinks())
	} else {
		b.WriteString("- [Reopen the kitty](" + helpLink("Reopen", "id", id) + ") (creator)\n")
	}
	b.WriteString("- Check the books: `" + realmPath() + ".Audit(" + id + ")` replays every event and must return `\"ok\"`\n\n")
	b.WriteString("</gno-details>\n\n")

	if k.Closed {
		return b.String()
	}
	b.WriteString("<gno-details summary=\"Same actions with gnokey\">\n\n```sh\n")
	b.WriteString("# log 30" + u + " you paid, split equally among everyone\n")
	b.WriteString(gnokeyCmd("AddExpense", "", id, "30", "", "all", "#food dinner") + "\n\n")
	switch {
	case k.Unit != "" && len(ts) > 0:
		t := ts[0]
		b.WriteString("# " + k.label(address(t.To)) + " records the cash " + k.label(address(t.From)) + " paid\n")
		b.WriteString(gnokeyCmd("RecordPayment", "", id, k.argName(address(t.From)), gnot(t.Amount), "cash") + "\n")
	case k.Unit != "": // payments are recorded, never sent in GNOT
	case len(ts) > 0:
		t := ts[0]
		b.WriteString("# " + k.label(address(t.From)) + " pays " + k.label(address(t.To)) + " in GNOT\n")
		b.WriteString(gnokeyCmd("Settle", strconv.FormatInt(t.Amount, 10)+"ugnot", id, k.argName(address(t.To))) + "\n")
	default:
		b.WriteString("# pay what you owe in GNOT (empty 'to' = your first creditor; with more than " +
			strconv.Itoa(txExactLimit) + " people not square, name who to pay)\n")
		b.WriteString(gnokeyCmd("Settle", "1000000ugnot", id, "") + "\n")
	}
	b.WriteString("```\n\n</gno-details>\n")
	return b.String()
}

// pendingBlock lists join requests with the creator's buttons. A closed
// kitty cannot approve anyone (Approve needs it open), so it only offers
// Decline there.
func (k *Kitty) pendingBlock() string {
	if len(k.Pending) == 0 {
		return ""
	}
	var b strings.Builder
	id := strconv.Itoa(k.ID)
	b.WriteString("## Asking to join\n\n")
	for _, r := range k.Pending {
		who := shortAddr(r.Addr)
		arg := string(r.Addr)
		if r.Nickname != "" {
			who = r.Nickname + " (" + who + ")"
			arg = r.Nickname
		}
		b.WriteString("**" + who + "** asked on " + time.Unix(r.Unix, 0).UTC().Format("2 Jan 15:04") + "\n\n")
		if !k.Closed {
			b.WriteString(button(helpLink("Approve", "id", id, "who", arg), "Approve "+who, "success"))
		}
		b.WriteString(button(helpLink("Decline", "id", id, "who", arg), "Decline", "outline"))
		b.WriteString("\n")
	}
	if k.Closed {
		b.WriteString("This kitty is closed: Reopen the kitty to approve requests (Manage, below). Declining works now.\n\n")
	} else {
		b.WriteString("Only " + k.label(k.Creator) + " (the creator) or an admin can approve.\n\n")
	}
	b.WriteString(button(helpLink("CancelRequest", "id", id), "Withdraw my request", "outline") + "\n")
	return b.String()
}

// welcomeTips helps a new kitty get going: invite friends while the creator
// is alone, and pick nicknames so the forms do not show raw addresses.
func (k *Kitty) welcomeTips() string {
	var b strings.Builder
	id := strconv.Itoa(k.ID)
	if len(k.Members) == 1 {
		b.WriteString("> [!TIP] Invite your friends\n> Share this page: `" + realmPath() + ":" + id +
			"`. Friends open this page and ask to join; you approve them here.\n\n")
	}
	for _, m := range k.active() {
		if m.Nickname == "" {
			b.WriteString("> [!TIP]\n> Some members show up as long `g1...` addresses. Pick a nickname so everyone can tell who is who.\n\n")
			b.WriteString(button(helpLink("SetNickname", "id", id, "nickname", ""), "Set your nickname", "outline") + "\n")
			break
		}
	}
	return b.String()
}

// planCards shows each transfer of the plan as a card (a gno-frame in a
// gno-columns grid, which wraps on small screens) with its buttons.
// Sentences and labels use short amounts; the .send value and the call
// arguments stay exact.
func (k *Kitty) planCards(ts []settle.Transfer) string {
	var b strings.Builder
	id := strconv.Itoa(k.ID)
	b.WriteString("<gno-columns>\n")
	for i, t := range ts {
		if i > 0 {
			b.WriteString("<gno-columns-sep />\n")
		}
		from, to := address(t.From), address(t.To)
		b.WriteString("<gno-frame>\n\n")
		b.WriteString("**" + k.label(from) + "** pays **" + k.label(to) + "** " + gnotShort(t.Amount) + " " + k.unit() + "\n\n")
		if !k.Closed {
			if k.Due != 0 {
				b.WriteString("⏰ " + k.dueText() + "\n\n")
			}
			if k.Unit == "" {
				b.WriteString(button(helpLinkSend("Settle", t.Amount, "id", id, "to", string(to)), k.label(from)+": pay "+gnotShort(t.Amount)+" GNOT", "success"))
			}
			cashHref := helpLink("RecordPayment", "id", id, "from", k.argName(from), "amount", gnot(t.Amount), "note", "cash")
			b.WriteString(button(cashHref, k.label(to)+": got it in cash", "outline"))
			b.WriteString(button(helpLink("Nudge", "id", id, "who", k.argName(from)), k.label(to)+": nudge "+k.label(from), "outline"))
			b.WriteString("\n")
		}
		b.WriteString(k.nudgeNote(from, to))
		b.WriteString("</gno-frame>\n")
	}
	b.WriteString("</gno-columns>\n\n")
	return b.String()
}

// payAllButtons offers SettleAll, with the whole debt attached, to each
// debtor who has several payments on the plan.
func (k *Kitty) payAllButtons(ts []settle.Transfer) string {
	n := map[string]int{}
	sum := map[string]int64{}
	order := []string{}
	for _, t := range ts {
		if n[t.From] == 0 {
			order = append(order, t.From)
		}
		n[t.From]++
		sum[t.From] += t.Amount
	}
	s := ""
	for _, f := range order {
		if n[f] > 1 {
			s += button(helpLinkSend("SettleAll", sum[f], "id", strconv.Itoa(k.ID)),
				k.label(address(f))+": pay all "+strconv.Itoa(n[f])+" at once ("+gnotShort(sum[f])+" GNOT)", "success")
		}
	}
	if s == "" {
		return ""
	}
	return s + "\nOne transaction pays every creditor on your line; anything extra comes back.\n\n"
}

// planNote explains the payment plan, and how many payments the usual greedy
// method would have needed when ours is shorter.
func (k *Kitty) planNote(ts []settle.Transfer) string {
	n := len(ts)
	s := strconv.Itoa(n) + " payments settle everything"
	if n == 1 {
		s = "One payment settles everything"
	}
	open := 0
	for _, m := range k.Members {
		if k.balance(m.Addr) != 0 {
			open++
		}
	}
	if open > pageExactLimit {
		return s + " (at most one fewer than the people involved)."
	}
	s += ", the fewest possible"
	if g, err := settle.Greedy(k.balances()); err == nil && len(g) > n {
		s += " (the usual greedy method would need " + strconv.Itoa(len(g)) + ")"
	}
	return s + "."
}

// nextRound picks who should buy the next round: the member with the most
// negative balance; ties go to whoever paid least so far, then to member
// order. ok is false when nobody owes anything.
func (k *Kitty) nextRound(st kittyStats) (address, bool) {
	if st.Expenses == 0 {
		return "", false
	}
	var best *Member
	var bestBal int64
	for _, m := range k.Members {
		bal := k.balance(m.Addr)
		if bal >= 0 {
			continue
		}
		if best == nil || bal < bestBal || (bal == bestBal && st.Paid[m.Addr] < st.Paid[best.Addr]) {
			best, bestBal = m, bal
		}
	}
	if best == nil {
		return "", false
	}
	return best.Addr, true
}

// expenseForm is an inline form that calls AddExpense. gnoweb joins ticked
// checkboxes with commas, which is exactly the splitAmong format.
func (k *Kitty) expenseForm() string {
	var b strings.Builder
	b.WriteString("<gno-form exec=\"AddExpense\">\n")
	b.WriteString("  <gno-input name=\"id\" value=\"" + strconv.Itoa(k.ID) + "\" placeholder=\"Kitty number\" readonly=\"true\" description=\"Kitty\" />\n")
	b.WriteString("  <gno-input name=\"amount\" placeholder=\"" + k.unit() + ", e.g. 12.5\" description=\"Amount\" required=\"true\" />\n")
	b.WriteString("  <gno-select name=\"payer\" value=\"me\" description=\"Who paid?\" selected=\"true\" />\n")
	act := k.active()
	for _, m := range act {
		b.WriteString("  <gno-select name=\"payer\" value=\"" + attr(k.argName(m.Addr)) + "\" />\n")
	}
	for i, m := range act {
		desc := ""
		if i == 0 {
			desc = ` description="For whom?"`
		}
		b.WriteString("  <gno-input name=\"splitAmong\" type=\"checkbox\" value=\"" + attr(k.argName(m.Addr)) + "\" checked=\"true\"" + desc + " />\n")
	}
	b.WriteString("  <gno-input name=\"note\" placeholder=\"#food dinner at Mama's\" description=\"Note\" />\n")
	b.WriteString("</gno-form>\n")
	return b.String()
}

// pageLinks links the kitty's other views from its page.
func (k *Kitty) pageLinks() string {
	id := strconv.Itoa(k.ID)
	l := func(sub, label string) string { return "[" + label + "](" + realmLink(id+"/"+sub) + ")" }
	return "More: " + strings.Join([]string{
		l("members", "Members"), l("search", "Search"), l("months", "By month"), l("ledger", "Running ledger"),
		l("payments", "Payments"), l("comments", "Comments"), l("disputes", "Disputes"), l("voids", "Voided"),
		l("settings", "Settings"), l("presets", "Saved splits"), l("recurring", "Recurring"),
	}, " · ")
}

func (k *Kitty) memberCell(m *Member) string {
	s := "[`" + shortAddr(m.Addr) + "`](" + realmLink("u/"+string(m.Addr)) + ")"
	if m.Nickname != "" {
		s = "**" + m.Nickname + "** " + s
	}
	if m.Addr == k.Creator {
		s += " ★"
	} else if k.isAdmin(m.Addr) {
		s += " (admin)"
	}
	if m.Left {
		s += " *left*"
	} else if m.Invited {
		s += " *invited*"
	}
	return s + " · [activity](" + realmLink(strconv.Itoa(k.ID)+"/m/"+k.argName(m.Addr)) + ")"
}

func (k *Kitty) status() string {
	if k.Closed {
		return "closed ✓"
	}
	return "open"
}

// argName is how to refer to a member in a function argument: the nickname
// if there is one, else the address.
func (k *Kitty) argName(a address) string {
	if m := k.member(a); m != nil && m.Nickname != "" {
		return m.Nickname
	}
	return string(a)
}

// title is the kitty's name, escaped for markdown.
func (k *Kitty) title() string { return md(k.Name) }
