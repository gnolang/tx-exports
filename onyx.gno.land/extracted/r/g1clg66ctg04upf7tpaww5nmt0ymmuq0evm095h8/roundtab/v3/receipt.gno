package roundtab

import (
	"strings"
)

// The receipt is the tavern side of RoundTab: a tab printed the way a bar
// prints one. It renders as a monospace block so columns line up in gnoweb,
// and it carries the same numbers as the ledger page, derived from the same
// state.

const receiptWidth = 44

// renderReceipt renders tab/{id}/receipt as a printable card.
func renderReceipt(t *Tab) string {
	var b strings.Builder
	rule := "+" + strings.Repeat("-", receiptWidth) + "+\n"
	row := func(text string) string {
		return "|" + padRight(text, receiptWidth) + "|\n"
	}
	money := func(label string, amount string) string {
		gap := receiptWidth - runeLen(label) - runeLen(amount)
		if gap < 1 {
			gap = 1
		}
		return "|" + label + strings.Repeat(" ", gap) + amount + "|\n"
	}

	b.WriteString("```\n")
	b.WriteString(rule)
	b.WriteString(row(centerText("THE ROUND TAB", receiptWidth)))
	b.WriteString(row(centerText(t.Name, receiptWidth)))
	b.WriteString(row(centerText("tab #"+itoa(t.ID)+"  -  "+t.CreatedAt.Format("2006-01-02"), receiptWidth)))
	b.WriteString(rule)

	if len(t.Expenses) == 0 {
		b.WriteString(row("  (nothing on the tab yet)"))
	}
	from := 0
	if len(t.Expenses) > 30 {
		from = len(t.Expenses) - 30
		b.WriteString(row("  (earlier items omitted)"))
	}
	voids := 0
	for i, e := range t.Expenses[from:] {
		who := "  paid by " + nameOf(t, e.Payer)
		if len(e.Participants) != len(t.Members) {
			who += " - split with " + itoa(len(e.Participants))
		}
		memo := truncate(e.Memo, 24)
		if isVoided(t, e.ID) {
			memo = truncate(e.Memo, 19) + " VOID"
			voids++
		}
		b.WriteString(money(itoa(from+i+1)+". "+memo, FormatAmount(e.Amount)))
		b.WriteString(row(who))
	}

	b.WriteString(rule)
	b.WriteString(money("TOTAL", FormatAmount(TotalSpent(t.ID))+" GNOT"))
	if voids > 0 {
		b.WriteString(row("  (VOID rows are not in the total)"))
	}
	var settled int64
	for _, s := range t.Settlements {
		settled += s.Amount
	}
	if settled > 0 {
		b.WriteString(money("PAID SO FAR", FormatAmount(settled)+" GNOT"))
	}
	b.WriteString(rule)

	for _, r := range Balances(t.ID) {
		b.WriteString(money("  "+truncate(r.Name, 18), signed(r.Net)+" GNOT"))
	}
	b.WriteString(rule)

	if t.Closed {
		b.WriteString(row(centerText("* TAB CLOSED AND SETTLED *", receiptWidth)))
	} else {
		plan := SuggestedSettlements(t.ID)
		if len(plan) == 0 {
			b.WriteString(row(centerText("everyone is even", receiptWidth)))
		} else {
			b.WriteString(row("SETTLE UP"))
			for _, p := range plan {
				b.WriteString(money("  "+truncate(nameOf(t, p.From), 14)+" -> "+truncate(nameOf(t, p.To), 14), FormatAmount(p.Amount)))
			}
		}
	}
	b.WriteString(rule)
	b.WriteString(row(centerText("thank you, come again", receiptWidth)))
	b.WriteString("```\n")
	b.WriteString("\n[← Back to the tab](" + selfLink() + ":tab/" + itoa(t.ID) + ")\n")
	return b.String()
}

// padRight pads s with spaces to width runes, truncating when longer.
func padRight(s string, width int) string {
	n := runeLen(s)
	if n >= width {
		return truncate(s, width)
	}
	return s + strings.Repeat(" ", width-n)
}

// centerText centers s inside width runes.
func centerText(s string, width int) string {
	s = truncate(s, width)
	n := runeLen(s)
	left := (width - n) / 2
	if left < 0 {
		left = 0
	}
	return strings.Repeat(" ", left) + s
}

// runeLen counts characters rather than bytes, so a name with non-ASCII text
// still lines up in the receipt.
func runeLen(s string) int {
	n := 0
	for i := 0; i < len(s); {
		n++
		i++
		for i < len(s) && !utf8Start(s[i]) {
			i++
		}
	}
	return n
}
