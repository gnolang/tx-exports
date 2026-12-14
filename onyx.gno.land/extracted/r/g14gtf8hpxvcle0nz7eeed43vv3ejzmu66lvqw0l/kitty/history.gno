package kitty

import (
	"chain/runtime"
	"net/url"
	"strconv"
	"strings"
	"time"
)

const (
	historyPageSize = 100
	pageRows        = 100 // rows on the list-style pages
	maxSearchLen    = 64
	ledgerCols      = 8 // members shown as columns on the ledger page
)

func renderHistory(k *Kitty, page int) string {
	var b strings.Builder
	id := strconv.Itoa(k.ID)
	pages := (k.count + historyPageSize - 1) / historyPageSize
	if pages == 0 {
		pages = 1
	}
	if page > pages {
		return notFound()
	}
	b.WriteString("# " + md(k.Name) + " — history\n\n")
	b.WriteString("[Back to the kitty](" + realmLink(id) + ") · [Export CSV](" + realmLink(id+"/csv") + ")\n\n")
	b.WriteString("Every event, newest first: an append-only log, and the balances come only from it. Voided entries stay visible and no longer count.\n\n")
	if k.count == 0 {
		b.WriteString("No activity yet.\n")
		return b.String()
	}
	k.writeEvents(&b, k.count-(page-1)*historyPageSize, historyPageSize)
	if pages > 1 {
		b.WriteString("\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(pages))
		if page > 1 {
			b.WriteString(" · [newer](" + realmLink(id+"/history/"+strconv.Itoa(page-1)) + ")")
		}
		if page < pages {
			b.WriteString(" · [older](" + realmLink(id+"/history/"+strconv.Itoa(page+1)) + ")")
		}
		b.WriteString("\n")
	}
	return b.String()
}

func renderEvent(k *Kitty, e *Event) string {
	var b strings.Builder
	id := strconv.Itoa(k.ID)
	b.WriteString("# " + md(k.Name) + " — event #" + strconv.Itoa(e.ID) + "\n\n")
	// A plain lead paragraph first: gnoweb uses it as the page description,
	// so a shared event link previews what happened.
	lead := k.describe(e)
	if e.Note != "" {
		lead += ": " + md(e.Note)
	}
	b.WriteString(lead + ", logged on " + e.When().Format("2 Jan 2006 at 15:04 UTC") + ".\n\n")
	b.WriteString("[Back to the kitty](" + realmLink(id) + ") · [History](" + realmLink(id+"/history") + ")\n\n")
	b.WriteString("- **Logged by:** " + k.label(e.Author) + " (`" + string(e.Author) + "`)\n")
	b.WriteString("- **When:** " + e.When().Format("2006-01-02 15:04 UTC") + ", block " + strconv.FormatInt(e.Height, 10) + "\n")
	if e.Kind == KindSettle || e.Kind == KindPayment {
		b.WriteString("- **Receipt:** [printable](" + realmLink(id+"/receipt/"+strconv.Itoa(e.ID)) + ")\n")
	}
	if e.Note != "" && e.Kind != KindVoid {
		b.WriteString("- **Note:** " + md(e.Note) + "\n")
	}
	if e.Kind == KindExpense {
		if v := k.recurring.Get(key(e.ID)); v != nil {
			s := v.(*schedule)
			b.WriteString("- **Repeats** every " + strconv.Itoa(s.Days) + " days, next on " + time.Unix(s.Next, 0).UTC().Format("2 Jan 2006") + "\n")
		}
	}
	if e.Kind == KindVoid && e.Note != "" {
		b.WriteString("- **Reason:** " + md(e.Note) + "\n")
	}
	ev := func(n int) string {
		return "[event #" + strconv.Itoa(n) + "](" + realmLink(id+"/e/"+strconv.Itoa(n)) + ")"
	}
	v := k.voidOf(e.ID)
	if v != 0 {
		ve := k.event(v)
		b.WriteString("- **Voided** by " + ev(v))
		if ve.Note != "" {
			b.WriteString(": " + md(ve.Note))
		}
		b.WriteString("\n")
		if ve.Ref != 0 {
			b.WriteString("- **Corrected** by " + ev(ve.Ref) + "\n")
		}
	}
	if e.Kind >= KindComment && e.Target != 0 {
		b.WriteString("- **On:** " + ev(e.Target) + "\n")
	}
	if e.Kind == KindVoid && e.Ref != 0 {
		b.WriteString("- **Replaced** by " + ev(e.Ref) + "\n")
	}
	if e.Kind == KindExpense && e.Ref != 0 {
		if rv := k.event(k.voidOf(e.Ref)); rv != nil && rv.Ref == e.ID {
			b.WriteString("- **Corrects** " + ev(e.Ref) + "\n")
		} else {
			b.WriteString("- **Repeats** " + ev(e.Ref) + "\n")
		}
	}
	u := " " + k.unit()
	if e.Base != 0 {
		b.WriteString("- **Amount:** " + gnot(e.Base) + u + " + " + gnot(e.Amount-e.Base) + u + " tip/tax = " + gnot(e.Amount) + u + "\n")
	}
	if len(e.PaidBy) > 0 {
		b.WriteString("- **Paid by:** " + strings.ReplaceAll(k.pairs(e.Payers(), false), ",", ", ") + u + "\n")
	}
	if e.Items != "" {
		b.WriteString("- **Items:**\n")
		for _, it := range strings.Split(e.Items, "; ") {
			b.WriteString("  - " + md(it) + "\n")
		}
	}
	if e.Kind == KindExpense {
		b.WriteString("\n| Member | Share (" + k.unit() + ") |\n|---|---|\n")
		for _, s := range e.Shares() {
			b.WriteString("| " + k.label(s.Member) + " | " + gnot(s.Amount) + " |\n")
		}
	}
	if (e.Kind == KindExpense || e.Kind == KindPayment) && k.voidOf(e.ID) == 0 && !k.Closed &&
		time.Now().Sub(e.When()) <= k.voidWindow() {
		b.WriteString("\n" + button(helpLink("Void", "id", id, "eventID", strconv.Itoa(e.ID), "reason", ""), "Void this", "caution"))
		who := k.label(e.Author) + " (who logged it) or " + k.label(k.Creator) + " (the creator)"
		if e.Kind == KindExpense {
			who = k.label(e.Author) + " (who logged it), " + k.label(k.Creator) + " (the creator), its payer or anyone it charges"
		}
		b.WriteString("\nIt can be voided by " + who + ", until " + e.When().Add(k.voidWindow()).Format("2006-01-02 15:04 UTC") + ".\n")
		if e.Kind == KindExpense {
			payer := k.argName(e.Payer)
			if len(e.PaidBy) > 0 {
				payer = k.pairs(e.Payers(), false)
			}
			b.WriteString("\n" + button(helpLink("Correct", "id", id, "eventID", strconv.Itoa(e.ID), "amount", gnot(e.Amount),
				"payer", payer, "splitAmong", k.pairs(e.Shares(), false), "note", e.Note), "Correct this", "outline"))
			b.WriteString("\nOnly " + k.label(e.Author) + " (who logged it) can correct it: one call voids it and logs the fixed expense.\n")
		}
	}
	if e.Kind == KindExpense && v == 0 && !k.Closed {
		b.WriteString("\n" + button(helpLink("Repeat", "id", id, "eventID", strconv.Itoa(e.ID), "note", e.Note), "Log it again", "outline"))
		b.WriteString("\nAny member can log a copy (same payers and shares) for the next rent or weekly shop.\n")
	}
	return b.String() + k.socialBlock(e)
}

// renderReceipt is a printable receipt for a GNOT settlement or a recorded
// payment.
func renderReceipt(k *Kitty, e *Event) string {
	if e == nil || (e.Kind != KindSettle && e.Kind != KindPayment) {
		return notFound()
	}
	var b strings.Builder
	id, n := strconv.Itoa(k.ID), strconv.Itoa(e.ID)
	u := " " + k.unit()
	who := func(a address) string { return k.label(a) + " (`" + string(a) + "`)" }
	b.WriteString("# Receipt — " + md(k.Name) + " #" + n + "\n\n")
	if v := k.voidOf(e.ID); v != 0 {
		b.WriteString("> [!CAUTION] Voided\n> Event #" + strconv.Itoa(v) + " voided this payment: it no longer counts.\n\n")
	}
	how := "sent in GNOT through the realm, signed by the payer"
	if e.Kind == KindPayment {
		how = "paid outside the chain, recorded by the receiver"
	}
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| **From** | " + who(e.Payer) + " |\n| **To** | " + who(e.To) + " |\n")
	b.WriteString("| **Amount** | **" + gnot(e.Amount) + u + "** |\n")
	if e.Refund > 0 {
		b.WriteString("| **Refunded** | " + gnot(e.Refund) + u + " sent back to the payer |\n")
	}
	if e.Note != "" {
		b.WriteString("| **Note** | " + md(e.Note) + " |\n")
	}
	b.WriteString("| **How** | " + how + " |\n| **Signed by** | " + who(e.Author) + " |\n")
	b.WriteString("| **Block** | " + strconv.FormatInt(e.Height, 10) + " on " + runtime.ChainID() + " |\n")
	b.WriteString("| **Time** | " + e.When().Format("2 Jan 2006 15:04:05 UTC") + " |\n")
	b.WriteString("| **Kitty** | #" + id + " " + md(k.Name) + ", event #" + n + " |\n\n")
	b.WriteString("To check the books behind this receipt, query `" + realmPath() + ".Audit(" + id + ")`: it replays the whole log and returns `ok` when it matches the balances.\n\n")
	b.WriteString("[Event #" + n + "](" + realmLink(id+"/e/"+n) + ") · [Back to the kitty](" + realmLink(id) + ")\n")
	return b.String()
}

// renderSearch lists the expenses whose note contains q, or that a member
// named q paid or shares, newest first.
func renderSearch(k *Kitty, query string) string {
	vals, _ := url.ParseQuery(query)
	q := strings.TrimSpace(vals.Get("q"))
	if len(q) > maxSearchLen {
		q = q[:maxSearchLen]
	}
	var b strings.Builder
	b.WriteString(k.head("search") + k.searchForm(q))
	if q == "" {
		return b.String() + "Type a word from an expense's note (`pizza`, `#food`) or a member's nickname.\n"
	}
	lq := strings.ToLower(q)
	who := k.find(q)
	var total int64
	n := 0
	rows := []*Event{}
	k.eachEvent(true, func(e *Event) bool {
		if e.Kind != KindExpense || k.voidOf(e.ID) != 0 {
			return true
		}
		hit := strings.Contains(strings.ToLower(e.Note), lq) || strings.Contains(strings.ToLower(e.Items), lq)
		if !hit && who != nil {
			in, out := part(e, who.Addr)
			hit = in != 0 || out != 0
		}
		if hit {
			total += e.Amount
			if n++; n <= pageRows {
				rows = append(rows, e)
			}
		}
		return true
	})
	if n == 0 {
		return b.String() + "No expense matches \"" + md(q) + "\".\n"
	}
	b.WriteString("**" + strconv.Itoa(n) + "** expenses match, **" + gnot(total) + " " + k.unit() + "** in all.\n\n")
	k.expenseTable(&b, rows)
	if n > pageRows {
		b.WriteString("\nThe " + strconv.Itoa(pageRows) + " newest of " + strconv.Itoa(n) + ".\n")
	}
	return b.String()
}

func renderMonths(k *Kitty) string {
	var b strings.Builder
	b.WriteString(k.head("by month"))
	ms := k.months()
	if len(ms) == 0 {
		return b.String() + "No expenses yet.\n"
	}
	bars := []bar{}
	for _, m := range ms {
		bars = append(bars, bar{Label: m.Month, Value: m.Amount})
	}
	u := " " + k.unit()
	b.WriteString(barChart("Spending by month", bars, u) + "\n\n")
	b.WriteString("| Month | Spent (" + k.unit() + ") | Expenses | Share |\n|---|---|---|---|\n")
	for _, m := range ms {
		b.WriteString("| [" + m.Month + "](" + realmLink(strconv.Itoa(k.ID)+"/month/"+m.Month) + ") | " + gnot(m.Amount) + " | " +
			strconv.Itoa(m.Count) + " | " + percent(m.Amount, k.spent) + " |\n")
	}
	return b.String()
}

// renderMonth lists one month's expenses, "2026-12".
func renderMonth(k *Kitty, month string) string {
	if _, err := time.Parse("2006-01", month); err != nil || len(month) != 7 {
		return notFound()
	}
	var total int64
	rows := []*Event{}
	n := 0
	k.eachEvent(false, func(e *Event) bool {
		if e.Kind == KindExpense && k.voidOf(e.ID) == 0 && e.When().Format("2006-01") == month {
			total += e.Amount
			if n++; n <= pageRows {
				rows = append(rows, e)
			}
		}
		return true
	})
	var b strings.Builder
	b.WriteString(k.head(month) + "[All months](" + realmLink(strconv.Itoa(k.ID)+"/months") + ")\n\n")
	if n == 0 {
		return b.String() + "No expenses in " + month + ".\n"
	}
	b.WriteString("**" + gnot(total) + " " + k.unit() + "** over " + strconv.Itoa(n) + " expenses.\n\n")
	k.expenseTable(&b, rows)
	if n > pageRows {
		b.WriteString("\nThe first " + strconv.Itoa(pageRows) + " of " + strconv.Itoa(n) + ".\n")
	}
	return b.String()
}

// renderPayments lists GNOT settlements and recorded payments, newest first.
func renderPayments(k *Kitty) string {
	var b strings.Builder
	b.WriteString(k.head("payments"))
	var gn, off, forgiven int64
	n := 0
	rows := strings.Builder{}
	k.eachEvent(true, func(e *Event) bool {
		if e.Kind != KindSettle && e.Kind != KindPayment {
			return true
		}
		voided := k.voidOf(e.ID) != 0
		if !voided {
			switch {
			case e.Kind == KindSettle:
				gn += e.Amount
			case e.Field == "forgive":
				forgiven += e.Amount
			default:
				off += e.Amount
			}
		}
		if n++; n <= pageRows {
			what := k.describe(e)
			if voided {
				what = "~~" + what + "~~"
			}
			rows.WriteString("| " + k.evLink(e.ID) + " | " + e.When().Format("2006-01-02 15:04") + " | " + what +
				" | [receipt](" + realmLink(strconv.Itoa(k.ID)+"/receipt/"+strconv.Itoa(e.ID)) + ") |\n")
		}
		return true
	})
	if n == 0 {
		return b.String() + "No payments yet.\n"
	}
	u := " " + k.unit()
	b.WriteString("| Paid in GNOT here | Recorded (off-chain) | Forgiven |\n|---|---|---|\n| " +
		gnot(gn) + " GNOT | " + gnot(off) + u + " | " + gnot(forgiven) + u + " |\n\n")
	b.WriteString("| # | When (UTC) | What | |\n|---|---|---|---|\n" + rows.String())
	if n > pageRows {
		b.WriteString("\nThe " + strconv.Itoa(pageRows) + " newest of " + strconv.Itoa(n) + ".\n")
	}
	return b.String()
}

// renderComments lists every comment, newest first.
func renderComments(k *Kitty) string {
	var b strings.Builder
	b.WriteString(k.head("comments"))
	n := 0
	k.eachEvent(true, func(e *Event) bool {
		if e.Kind != KindComment && e.Kind != KindDispute {
			return true
		}
		if n++; n <= pageRows {
			lead := "**" + k.label(e.Author) + "**"
			if e.Kind == KindDispute {
				lead = "⚠️ " + lead + " disputed"
			}
			b.WriteString("- " + lead + " on " + k.evLink(e.Target) + " · " + e.When().Format("2 Jan 15:04") + ": " + md(e.Note) + "\n")
		}
		return true
	})
	if n == 0 {
		return b.String() + "No comments yet. Open an expense in the history to comment on it.\n"
	}
	if n > pageRows {
		b.WriteString("\nThe " + strconv.Itoa(pageRows) + " newest of " + strconv.Itoa(n) + ".\n")
	}
	return b.String()
}

// renderVoids lists voided events with who voided them and why.
func renderVoids(k *Kitty) string {
	var b strings.Builder
	b.WriteString(k.head("voided"))
	n := 0
	var total int64
	rows := strings.Builder{}
	k.eachEvent(true, func(e *Event) bool {
		if e.Kind != KindVoid {
			return true
		}
		t := k.event(e.Target)
		if t == nil {
			return true
		}
		if t.Kind == KindExpense {
			total += t.Amount
		}
		if n++; n <= pageRows {
			why := md(e.Note)
			if e.Ref != 0 {
				why += " → corrected by " + k.evLink(e.Ref)
			}
			rows.WriteString("| " + k.evLink(t.ID) + " | " + k.describe(t) + " | " + k.label(e.Author) + " in " + k.evLink(e.ID) + " | " + why + " |\n")
		}
		return true
	})
	if n == 0 {
		return b.String() + "Nothing was voided.\n"
	}
	b.WriteString(strconv.Itoa(n) + " events voided, " + gnot(total) + " " + k.unit() + " of expenses taken back.\n\n")
	b.WriteString("| Event | What it was | Voided by | Reason |\n|---|---|---|---|\n" + rows.String())
	return b.String()
}

func renderLedger(k *Kitty) string {
	var b strings.Builder
	b.WriteString(k.head("running ledger"))
	cols := k.Members
	if len(cols) > ledgerCols {
		cols = cols[:ledgerCols]
	}
	net := map[address]int64{}
	rows := []string{}
	k.eachEvent(false, func(e *Event) bool {
		var t *Event
		sign := int64(1)
		switch {
		case e.Kind.moves():
			t = e
		case e.Kind == KindVoid:
			t, sign = k.event(e.Target), -1
		default:
			return true
		}
		for _, p := range t.Payers() {
			if t.Kind == KindExpense {
				net[p.Member] += sign * p.Amount
			}
		}
		if t.Kind == KindExpense {
			for _, s := range t.Shares() {
				net[s.Member] -= sign * s.Amount
			}
		} else {
			net[t.Payer] += sign * t.Amount
			net[t.To] -= sign * t.Amount
		}
		r := "| " + k.evLink(e.ID) + " | " + e.When().Format("Jan 2") + " | " + k.describe(e) + " |"
		for _, m := range cols {
			r += " " + signedShort(net[m.Addr]) + " |"
		}
		rows = append(rows, r)
		return true
	})
	if len(rows) == 0 {
		return b.String() + "No money has moved yet.\n"
	}
	b.WriteString("Each member's balance after every expense, payment and void (positive: is owed).")
	if len(rows) > pageRows {
		b.WriteString(" The last " + strconv.Itoa(pageRows) + " of " + strconv.Itoa(len(rows)) + " rows.")
		rows = rows[len(rows)-pageRows:]
	}
	if len(k.Members) > ledgerCols {
		b.WriteString(" First " + strconv.Itoa(ledgerCols) + " members only.")
	}
	b.WriteString("\n\n| # | When | What |")
	sep := "|---|---|---|"
	for _, m := range cols {
		b.WriteString(" " + md(k.label(m.Addr)) + " |")
		sep += "---|"
	}
	b.WriteString("\n" + sep + "\n" + strings.Join(rows, "\n") + "\n\nAmounts in " + k.unit() + ".\n")
	return b.String()
}

// renderUnseen lists the live expenses m shares but has not acknowledged.
func renderUnseen(k *Kitty, m *Member) string {
	if m == nil {
		return notFound()
	}
	var b strings.Builder
	b.WriteString(k.head("not seen by " + k.label(m.Addr)))
	rows := []*Event{}
	k.eachEvent(true, func(e *Event) bool {
		if e.Kind != KindExpense || k.voidOf(e.ID) != 0 || k.saw(e, m.Addr) {
			return true
		}
		for _, s := range e.SharedBy {
			if s == m.Addr {
				rows = append(rows, e)
				break
			}
		}
		return len(rows) < pageRows
	})
	if len(rows) == 0 {
		return b.String() + "✓ " + k.label(m.Addr) + " has seen every expense they share.\n"
	}
	b.WriteString(strconv.Itoa(len(rows)) + " expenses to check, newest first. Open one and press *Seen* (Ack), or dispute it.\n\n")
	k.expenseTable(&b, rows)
	return b.String()
}

func renderDisputes(k *Kitty) string {
	var b strings.Builder
	b.WriteString(k.head("disputes"))
	open := k.disputeBlock()
	if open == "" {
		b.WriteString("No open disputes.\n\n")
	} else {
		b.WriteString(open)
	}
	b.WriteString("## History\n\n")
	n := 0
	k.eachEvent(true, func(e *Event) bool {
		if e.Kind == KindDispute || e.Kind == KindResolve {
			if n == 0 {
				b.WriteString("| # | When (UTC) | What | Reason |\n|---|---|---|---|\n")
			}
			b.WriteString("| " + k.evLink(e.ID) + " | " + e.When().Format("2006-01-02 15:04") + " | " + k.describe(e) + " | " + md(e.Note) + " |\n")
			n++
		}
		return n < pageRows
	})
	if n == 0 {
		b.WriteString("Nobody has disputed an expense.\n")
	}
	return b.String()
}

func (k *Kitty) writeEvents(b *strings.Builder, newest, max int) {
	id := strconv.Itoa(k.ID)
	b.WriteString("| # | When (UTC) | What | Note | Logged by |\n|---|---|---|---|---|\n")
	n := 0
	// ReverseIterate includes its end key.
	k.events.ReverseIterate("", key(newest), func(_ string, v any) bool {
		if n >= max {
			return true
		}
		e := v.(*Event)
		n++
		what := k.describe(e)
		note := md(e.Note)
		if v := k.voidOf(e.ID); v != 0 {
			what = "~~" + what + "~~ *(voided by #" + strconv.Itoa(v) + ")*"
		} else if e.Kind == KindExpense {
			what += k.badges(e)
			note = tagEmoji(tagOf(e.Note)) + note
		}
		b.WriteString("| [" + strconv.Itoa(e.ID) + "](" + realmLink(id+"/e/"+strconv.Itoa(e.ID)) + ") | " +
			e.When().Format("Jan 2 15:04") + " | " + what + " | " + note + " | " + k.label(e.Author) + " |\n")
		return false
	})
}

func (k *Kitty) describe(e *Event) string {
	switch e.Kind {
	case KindExpense:
		s := k.payerNames(e) + " paid " + gnot(e.Amount) + " " + k.unit() + " for "
		if k.coversAll(e) {
			s += "everyone"
		} else {
			names := []string{}
			for _, sh := range e.Shares() {
				names = append(names, k.label(sh.Member))
			}
			s += strings.Join(names, ", ")
		}
		if !evenSplit(e) {
			s += " (uneven split)"
		}
		return s
	case KindSettle:
		s := k.label(e.Payer) + " paid " + k.label(e.To) + " " + gnot(e.Amount) + " GNOT on-chain"
		if e.Refund > 0 {
			s += " (" + gnot(e.Refund) + " GNOT refunded)"
		}
		return s
	case KindPayment:
		if e.Field == "forgive" {
			return "🎁 " + k.label(e.To) + " forgave " + k.label(e.Payer) + " " + gnot(e.Amount) + " " + k.unit()
		}
		return k.label(e.To) + " received " + gnot(e.Amount) + " " + k.unit() + " from " + k.label(e.Payer) + " (off-chain)"
	case KindVoid:
		return "voided #" + strconv.Itoa(e.Target)
	case KindJoin:
		return k.label(e.Payer) + " joined"
	case KindLeave:
		return k.label(e.Payer) + " was removed"
	case KindLeft:
		return k.label(e.Payer) + " left"
	case KindClose:
		return "kitty closed, everyone square"
	case KindReopen:
		return "kitty reopened"
	case KindComment:
		return k.label(e.Author) + " commented on #" + strconv.Itoa(e.Target)
	case KindDispute:
		return "⚠️ " + k.label(e.Author) + " disputed #" + strconv.Itoa(e.Target)
	case KindResolve:
		return k.label(e.Author) + " withdrew a dispute on #" + strconv.Itoa(e.Target)
	case KindAck:
		return k.label(e.Author) + " saw #" + strconv.Itoa(e.Target)
	case KindNudge:
		return k.label(e.To) + " nudged " + k.label(e.Payer) + " to pay"
	case KindSetting:
		return k.settingText(e)
	}
	return "?"
}

// payerNames labels who paid an expense: "ada", or "ada & bo".
func (k *Kitty) payerNames(e *Event) string {
	if len(e.PaidBy) == 0 {
		return k.label(e.Payer)
	}
	names := []string{}
	for _, a := range e.PaidBy {
		names = append(names, k.label(a))
	}
	return strings.Join(names, " & ")
}

// pairs lists "who:amount" as call arguments ("ada:50,bo:30"), or as CSV
// cells in ugnot separated by spaces.
func (k *Kitty) pairs(ss []Share, csv bool) string {
	out := []string{}
	for _, s := range ss {
		if csv {
			out = append(out, k.argName(s.Member)+":"+strconv.FormatInt(s.Amount, 10))
		} else {
			out = append(out, k.argName(s.Member)+":"+gnot(s.Amount))
		}
	}
	if csv {
		return strings.Join(out, " ")
	}
	return strings.Join(out, ",")
}

// evenSplit reports whether all shares are within one ugnot of each other.
func evenSplit(e *Event) bool {
	if len(e.ShareAmt) == 0 {
		return true
	}
	lo, hi := e.ShareAmt[0], e.ShareAmt[0]
	for _, a := range e.ShareAmt {
		if a < lo {
			lo = a
		}
		if a > hi {
			hi = a
		}
	}
	return hi-lo <= 1
}

func (k *Kitty) coversAll(e *Event) bool {
	act := k.active()
	if len(e.SharedBy) != len(act) {
		return false
	}
	in := map[address]bool{}
	for _, a := range e.SharedBy {
		in[a] = true
	}
	for _, m := range act {
		if !in[m.Addr] {
			return false
		}
	}
	return true
}

// part is what a put in and took out in a money event: an expense's paid
// and share, a payment's sent and received. a's balance moves by in-out.
func part(e *Event, a address) (in, out int64) {
	switch e.Kind {
	case KindExpense:
		for _, p := range e.Payers() {
			if p.Member == a {
				in += p.Amount
			}
		}
		for i, s := range e.SharedBy {
			if s == a {
				out += e.ShareAmt[i]
			}
		}
	case KindSettle, KindPayment:
		if e.Payer == a {
			in = e.Amount
		}
		if e.To == a {
			out = e.Amount
		}
	}
	return
}

func (k *Kitty) searchForm(q string) string {
	return "<gno-form path=\"" + strconv.Itoa(k.ID) + "/search\">\n" +
		"  <gno-input name=\"q\" placeholder=\"pizza\" description=\"Words in the note, or a member\" value=\"" + attr(q) + "\" />\n" +
		"</gno-form>\n\n"
}

func (k *Kitty) expenseTable(b *strings.Builder, rows []*Event) {
	b.WriteString("| # | When (UTC) | What | Note |\n|---|---|---|---|\n")
	for _, e := range rows {
		b.WriteString("| " + k.evLink(e.ID) + " | " + e.When().Format("2006-01-02 15:04") + " | " + k.describe(e) + " | " +
			tagEmoji(tagOf(e.Note)) + md(e.Note) + " |\n")
	}
}

type monthTotal struct {
	Month  string // "2026-12"
	Amount int64
	Count  int
}

// months sums non-voided expenses by calendar month (UTC), oldest first.
func (k *Kitty) months() []monthTotal {
	out := []monthTotal{}
	k.eachEvent(false, func(e *Event) bool {
		if e.Kind != KindExpense || k.voidOf(e.ID) != 0 {
			return true
		}
		m := e.When().Format("2006-01")
		if len(out) == 0 || out[len(out)-1].Month != m {
			out = append(out, monthTotal{Month: m})
		}
		out[len(out)-1].Amount += e.Amount
		out[len(out)-1].Count++
		return true
	})
	return out
}
