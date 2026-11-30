package hisaab

import (
	"strconv"
	"strings"

	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves these pages in gnoweb:
//
//	""                 overview and latest entries
//	"addr/<g1...>"     one person's khata: totals, per-person net, entries
//	"pair/<g1>/<g1>"   everything between two people
//	"entry/<id>"       one entry with its history and action links
func Render(path string) string {
	path = strings.Trim(path, "/")
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case parts[0] == "addr" && len(parts) == 2:
		return renderAddr(address(parts[1]))
	case parts[0] == "pair" && len(parts) == 3:
		return renderPair(address(parts[1]), address(parts[2]))
	case parts[0] == "entry" && len(parts) == 2:
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return notFound()
		}
		return renderEntry(id)
	}
	return notFound()
}

// self is this realm's path without the domain, used for links. It is only
// used to build page URLs, never to decide who may do what.
func self() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:6] + "…" + s[len(s)-4:]
	}
	return s
}

func addrLink(a address) string {
	return "[" + shortAddr(a) + "](" + self() + ":addr/" + a.String() + ")"
}

func entryLink(id uint64) string {
	return "[#" + strconv.FormatUint(id, 10) + "](" + self() + ":entry/" + strconv.FormatUint(id, 10) + ")"
}

func notFound() string {
	return "# Not found\n\nTry the [overview](" + self() + ") or `:addr/<your g1 address>`.\n"
}

func statusCell(e *Entry) string {
	s := e.Status.String()
	if e.Claimed > 0 {
		s += ", " + formatAmount(e.Claimed) + " claimed"
	}
	return s
}

func amountCell(e *Entry) string {
	if e.Status == Confirmed && e.Paid > 0 {
		return formatAmount(e.Amount-e.Paid) + " of " + formatAmount(e.Amount)
	}
	return formatAmount(e.Amount)
}

func entryTable(list []*Entry) string {
	if len(list) == 0 {
		return "_No entries yet._\n"
	}
	var sb strings.Builder
	sb.WriteString("| # | Owes | To | Amount | Status | Note |\n")
	sb.WriteString("|---|---|---|---|---|---|\n")
	for _, e := range list {
		sb.WriteString(ufmt.Sprintf("| %s | %s | %s | %s | %s | %s |\n",
			entryLink(e.ID), addrLink(e.Debtor), addrLink(e.Creditor),
			amountCell(e), statusCell(e), e.Note))
	}
	return sb.String()
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Hisaab\n\n")
	sb.WriteString("A shared udhaar khata on gno.land. You record that someone owes you, they confirm or dispute it, and either of you logs repayments until it is settled. Amounts are plain rupees. Nothing is held or moved on chain; this is the record both sides agree on.\n\n")

	var outstanding int64
	open := 0
	entries.Iterate("", "", func(_ string, v any) bool {
		e := v.(*Entry)
		if e.Status == Confirmed {
			outstanding += e.Amount - e.Paid
		}
		if e.Status == Pending || e.Status == Confirmed {
			open++
		}
		return false
	})
	sb.WriteString(ufmt.Sprintf("**%d** entries, **%d** open, **%s** confirmed and still owed.\n\n", entries.Size(), open, formatAmount(outstanding)))

	sb.WriteString("## How it works\n\n")
	sb.WriteString("1. [Record](" + txlink.Call("Record") + ") a debt: the debtor's address, the amount (`500`, `1,200` or `99.50`) and a short note.\n")
	sb.WriteString("2. The debtor opens their page and hits **Confirm** or **Dispute**. Only confirmed entries count toward balances.\n")
	sb.WriteString("3. Repay with [Settle](" + txlink.Call("Settle") + "). When the creditor settles it is final. When the debtor settles it waits for the creditor to accept or reject.\n")
	sb.WriteString("4. The creditor can [Cancel](" + txlink.Call("Cancel") + ") an entry at any time to withdraw it or waive what is left.\n\n")
	sb.WriteString("Your page: `" + self() + ":addr/<your g1 address>`. Two people: `" + self() + ":pair/<g1>/<g1>`.\n\n")

	sb.WriteString("## Latest entries\n\n")
	var latest []*Entry
	entries.ReverseIterate("", "", func(_ string, v any) bool {
		latest = append(latest, v.(*Entry))
		return len(latest) >= 15
	})
	sb.WriteString(entryTable(latest))
	return sb.String()
}

func renderAddr(a address) string {
	if !a.IsValid() {
		return "# Invalid address\n\n`" + a.String() + "` is not a valid g1 address.\n"
	}
	bal, perPeer := balanceOf(a)
	var sb strings.Builder
	sb.WriteString("# Khata of " + shortAddr(a) + "\n\n")
	sb.WriteString("`" + a.String() + "` · [← overview](" + self() + ")\n\n")
	sb.WriteString("| Owed to you | You owe | Net |\n|---:|---:|---:|\n")
	sb.WriteString(ufmt.Sprintf("| %s | %s | **%s** |\n\n", formatAmount(bal.OwedToMe), formatAmount(bal.IOwe), formatAmount(bal.Net())))

	if perPeer.Size() > 0 {
		sb.WriteString("## By person\n\n| Person | Balance | |\n|---|---|---|\n")
		perPeer.Iterate("", "", func(k string, v any) bool {
			n := v.(int64)
			line := "owes you " + formatAmount(n)
			if n < 0 {
				line = "you owe " + formatAmount(-n)
			} else if n == 0 {
				line = "even"
			}
			sb.WriteString("| " + addrLink(address(k)) + " | " + line + " | [details](" + self() + ":pair/" + a.String() + "/" + k + ") |\n")
			return false
		})
		sb.WriteString("\n")
	}

	var mine, waiting []*Entry
	for _, id := range idsFor(a) {
		e, _ := getEntry(id)
		mine = append(mine, e)
		if (e.Debtor == a && e.Status == Pending) || (e.Creditor == a && e.Claimed > 0) {
			waiting = append(waiting, e)
		}
	}
	if len(waiting) > 0 {
		sb.WriteString("## Waiting on you\n\n")
		for _, e := range waiting {
			if e.Status == Pending {
				sb.WriteString(ufmt.Sprintf("- %s %s says you owe %s for \"%s\": [Confirm](%s) · [Dispute](%s)\n",
					entryLink(e.ID), addrLink(e.Creditor), formatAmount(e.Amount), e.Note,
					txlink.Call("Confirm", "id", strconv.FormatUint(e.ID, 10)),
					txlink.Call("Dispute", "id", strconv.FormatUint(e.ID, 10))))
			} else {
				sb.WriteString(ufmt.Sprintf("- %s %s says they paid you %s: [Accept](%s) · [Reject](%s)\n",
					entryLink(e.ID), addrLink(e.Debtor), formatAmount(e.Claimed),
					txlink.Call("AcceptPayment", "id", strconv.FormatUint(e.ID, 10)),
					txlink.Call("RejectPayment", "id", strconv.FormatUint(e.ID, 10))))
			}
		}
		sb.WriteString("\n")
	}
	sb.WriteString("## All entries\n\n")
	sb.WriteString(entryTable(mine))
	return sb.String()
}

func renderPair(a, b address) string {
	if !a.IsValid() || !b.IsValid() {
		return "# Invalid address\n"
	}
	net, list := pairNet(a, b)
	var sb strings.Builder
	sb.WriteString("# " + shortAddr(a) + " and " + shortAddr(b) + "\n\n")
	switch {
	case net > 0:
		sb.WriteString("**" + addrLink(b) + " owes " + addrLink(a) + " " + formatAmount(net) + "**\n\n")
	case net < 0:
		sb.WriteString("**" + addrLink(a) + " owes " + addrLink(b) + " " + formatAmount(-net) + "**\n\n")
	default:
		sb.WriteString("**All square.** No confirmed money is owed either way.\n\n")
	}
	sb.WriteString(entryTable(list))
	return sb.String()
}

func renderEntry(id uint64) string {
	e, err := getEntry(id)
	if err != nil {
		return notFound()
	}
	ids := strconv.FormatUint(id, 10)
	var sb strings.Builder
	sb.WriteString("# Entry #" + ids + "\n\n")
	sb.WriteString(addrLink(e.Debtor) + " owes " + addrLink(e.Creditor) + " **" + formatAmount(e.Amount) + "**")
	if e.Note != "" {
		sb.WriteString(" for \"" + e.Note + "\"")
	}
	sb.WriteString("\n\n")
	sb.WriteString(ufmt.Sprintf("- Status: **%s**\n- Paid so far: %s\n- Left: %s\n- Recorded at block %d\n",
		statusCell(e), formatAmount(e.Paid), formatAmount(left(e)), e.Created))
	if e.Reason != "" {
		sb.WriteString("- Last reason given: " + e.Reason + "\n")
	}
	sb.WriteString("\n## Actions\n\n")
	switch e.Status {
	case Pending:
		sb.WriteString("- Debtor: [Confirm](" + txlink.Call("Confirm", "id", ids) + ") · [Dispute](" + txlink.Call("Dispute", "id", ids) + ")\n")
		sb.WriteString("- Creditor: [Cancel](" + txlink.Call("Cancel", "id", ids) + ")\n")
	case Confirmed:
		sb.WriteString("- Either side: [Settle](" + txlink.Call("Settle", "id", ids) + ")\n")
		if e.Claimed > 0 {
			sb.WriteString("- Creditor: [Accept payment](" + txlink.Call("AcceptPayment", "id", ids) + ") · [Reject payment](" + txlink.Call("RejectPayment", "id", ids) + ")\n")
		}
		sb.WriteString("- Creditor: [Waive the rest](" + txlink.Call("Cancel", "id", ids) + ")\n")
	case Disputed:
		sb.WriteString("- Creditor: [Cancel](" + txlink.Call("Cancel", "id", ids) + ") and record a corrected entry if needed\n")
	default:
		sb.WriteString("_Closed. Nothing left to do._\n")
	}
	sb.WriteString("\n## History\n\n")
	for _, h := range e.History {
		sb.WriteString("- " + h + "\n")
	}
	sb.WriteString("\n[Both sides](" + self() + ":pair/" + e.Creditor.String() + "/" + e.Debtor.String() + ")\n")
	return sb.String()
}

// left is what remains unpaid, or zero once the entry is closed.
func left(e *Entry) int64 {
	if e.Status == Settled || e.Status == Cancelled || e.Status == Disputed {
		return 0
	}
	return e.Amount - e.Paid
}
