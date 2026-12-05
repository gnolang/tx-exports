package tavernescrow

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// realmPath is the on-chain path of this realm, so links and commands in the
// rendered pages stay correct wherever the realm is deployed.
func realmPath() string {
	p := unsafe.CurrentRealm().PkgPath()
	if p == "" {
		return "gno.land/r/arknet/tavernescrow"
	}
	return p
}

func localPath() string { return strings.TrimPrefix(realmPath(), "gno.land") }

func link(label, sub string) string {
	return "[" + label + "](" + localPath() + ":" + sub + ")"
}

func partyLink(a address) string {
	return link("`"+short(a)+"`", "party/"+a.String())
}

func stateOf(m *Milestone) string {
	switch m.State {
	case MilestonePending:
		return "⏳ Waiting for delivery"
	case MilestoneDelivered:
		return "📦 Delivered, in review"
	case MilestoneReleased:
		return "✅ Paid"
	case MilestoneRefunded:
		return "↩️ Refunded"
	}
	return "?"
}

// status gives one short label for the whole invoice.
func status(inv *Invoice) string {
	open := 0
	paid := 0
	back := 0
	for _, m := range inv.Milestones {
		switch m.State {
		case MilestoneReleased:
			paid++
		case MilestoneRefunded:
			back++
		default:
			open++
		}
	}
	switch {
	case inv.Cancelled && !funded(inv):
		return "🚫 Cancelled"
	case inv.Cancelled:
		return "🚫 Cancelled and settled"
	case !funded(inv):
		return "💬 Awaiting payment"
	case open == 0 && back == 0:
		return "🎉 Complete"
	case open == 0:
		return "🏁 Settled"
	case now() > inv.Deadline:
		return "⚠️ Past deadline"
	}
	return "🔒 In escrow"
}

func bar(done, total int64, width int) string {
	if total <= 0 {
		return strings.Repeat("░", width)
	}
	n := int(done * int64(width) / total)
	return strings.Repeat("█", n) + strings.Repeat("░", width-n)
}

func paidOut(inv *Invoice) int64 {
	var t int64
	for _, m := range inv.Milestones {
		if m.State == MilestoneReleased {
			t += m.Amount
		}
	}
	return t
}

// Render serves the gnoweb pages:
//
//	""                  home with stats and the latest invoices
//	"invoice/<id>"      one invoice
//	"party/<address>"   every invoice an address is part of
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "invoice/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "invoice/"))
		if err != nil || invoices.Get(pad(id)) == nil {
			return notFound("There is no invoice " + esc(strings.TrimPrefix(path, "invoice/")) + ".")
		}
		return renderInvoice(mustGet(id))
	case strings.HasPrefix(path, "party/"):
		a := address(strings.TrimPrefix(path, "party/"))
		if !a.IsValid() {
			return notFound("That is not a valid address.")
		}
		return renderParty(a)
	}
	return notFound("There is no page called " + esc(path) + ".")
}

func notFound(msg string) string {
	return "# Not found\n\n" + msg + "\n\n" + link("Back to the tavern tab", "") + "\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🍺 Tavern Tab\n")
	b.WriteString("### Invoices with milestone escrow, settled in GNOT\n\n")
	b.WriteString("A payee writes an invoice in milestones. The payer funds it once. The realm holds the money and pays each milestone only when the work is approved, or when the payer goes quiet for 7 days after delivery. No owner, no admin key, no fee.\n\n")

	rb := banker.NewReadonlyBanker()
	escrowed := rb.GetCoin(chain.PackageAddress(realmPath()), denom)
	b.WriteString("| Invoices | Held in escrow now | Paid out to payees | Refunded to payers |\n")
	b.WriteString("|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(InvoiceCount()) + " | " + gnot(escrowed) + " | " + gnot(totalPaid) + " | " + gnot(totalBack) + " |\n\n")

	b.WriteString("## Latest invoices\n\n")
	if InvoiceCount() == 0 {
		b.WriteString("_No invoices yet. Create the first one with the command at the bottom of this page._\n\n")
	} else {
		b.WriteString("| # | Invoice | Status | Total | Progress |\n|---|---|---|---|---|\n")
		shown := 0
		invoices.ReverseIterate("", "", func(_ string, v any) bool {
			inv := v.(*Invoice)
			b.WriteString("| " + link(strconv.Itoa(inv.ID), "invoice/"+strconv.Itoa(inv.ID)) +
				" | " + esc(inv.Title) + " | " + status(inv) + " | " + gnot(inv.Total) +
				" | `" + bar(paidOut(inv), inv.Total, 10) + "` |\n")
			shown++
			return shown >= 10
		})
		b.WriteString("\n")
	}

	b.WriteString("## How it works\n\n")
	b.WriteString("1. The payee calls `CreateInvoice` with the payer's address and a list of milestones.\n")
	b.WriteString("2. The payer calls `Fund` and sends the exact total. The deadline clock starts.\n")
	b.WriteString("3. The payee calls `Deliver` when a milestone is done. The payer then has 7 days to answer.\n")
	b.WriteString("4. `Approve` pays the payee at once. `Reject` sends the milestone back with a reason, up to 3 times.\n")
	b.WriteString("5. If the payer says nothing for 7 days, the payee can `Claim` the milestone.\n")
	b.WriteString("6. If the deadline passes, the payer can call `Refund` to take back every milestone that was never delivered.\n\n")

	b.WriteString("> [!NOTE]\n> Amounts are written in `ugnot`. 1 GNOT = 1000000 ugnot. This is a testnet demo, nobody is using it for real invoices.\n\n")

	b.WriteString("## Try it\n\n")
	b.WriteString("```sh\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + realmPath() + "\" -func CreateInvoice \\\n")
	b.WriteString("  -args \"<payer g1... address>\" -args \"Logo design\" -args \"Two rounds of revisions\" \\\n")
	b.WriteString("  -args \"Concept:1000000|Final files:2000000\" -args 14 \\\n")
	b.WriteString("  -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 \\\n")
	b.WriteString("  -remote https://rpc.onyx.testnets.gno.land:443 <your key name>\n")
	b.WriteString("```\n\n")
	b.WriteString("Every invoice page shows the exact commands for the next step.\n")
	return b.String()
}

func renderParty(a address) string {
	var b strings.Builder
	b.WriteString("# Invoices for `" + short(a) + "`\n\n")
	b.WriteString("`" + a.String() + "`\n\n")
	v := byParty.Get(a.String())
	if v == nil {
		b.WriteString("_This address is not part of any invoice yet._\n\n" + link("Back to the tavern tab", "") + "\n")
		return b.String()
	}
	ids := v.([]int)
	b.WriteString("| # | Invoice | Role | Status | Total |\n|---|---|---|---|---|\n")
	for i := len(ids) - 1; i >= 0; i-- {
		inv := mustGet(ids[i])
		role := "Payer"
		if inv.Payee == a {
			role = "Payee"
		}
		b.WriteString("| " + link(strconv.Itoa(inv.ID), "invoice/"+strconv.Itoa(inv.ID)) + " | " + esc(inv.Title) +
			" | " + role + " | " + status(inv) + " | " + gnot(inv.Total) + " |\n")
	}
	b.WriteString("\n" + link("Back to the tavern tab", "") + "\n")
	return b.String()
}

func cmd(fn string, id int, extra string, send string) string {
	s := "gnokey maketx call -pkgpath \"" + realmPath() + "\" -func " + fn + " -args " + strconv.Itoa(id)
	if extra != "" {
		s += " " + extra
	}
	if send != "" {
		s += " -send " + send
	}
	return s + " -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key name>"
}

func renderInvoice(inv *Invoice) string {
	var b strings.Builder
	b.WriteString("# Invoice #" + strconv.Itoa(inv.ID) + ": " + esc(inv.Title) + "\n\n")
	b.WriteString("**" + status(inv) + "**\n\n")
	if inv.Note != "" {
		b.WriteString("> " + esc(inv.Note) + "\n\n")
	}

	b.WriteString("| Detail | Value |\n|---|---|\n")
	b.WriteString("| Payee (gets paid) | " + partyLink(inv.Payee) + " |\n")
	b.WriteString("| Payer (funds and approves) | " + partyLink(inv.Payer) + " |\n")
	b.WriteString("| Total | " + gnot(inv.Total) + " |\n")
	b.WriteString("| Held in escrow | " + gnot(held(inv)) + " |\n")
	b.WriteString("| Paid to payee | " + gnot(paidOut(inv)) + " |\n")
	b.WriteString("| Created | " + stamp(inv.CreatedAt) + " |\n")
	if funded(inv) {
		b.WriteString("| Funded | " + stamp(inv.FundedAt) + " |\n")
		b.WriteString("| Delivery deadline | " + stamp(inv.Deadline) + " |\n")
	} else {
		b.WriteString("| Delivery deadline | " + strconv.FormatInt(inv.TermDays, 10) + " days after funding |\n")
	}
	b.WriteString("\n`" + bar(paidOut(inv), inv.Total, 20) + "` ")
	pct := int64(0)
	if inv.Total > 0 {
		pct = paidOut(inv) * 100 / inv.Total
	}
	b.WriteString(strconv.FormatInt(pct, 10) + "% paid\n\n")

	b.WriteString("## Milestones\n\n")
	b.WriteString("| Step | Milestone | Amount | State | Latest note |\n|---|---|---|---|---|\n")
	for i, m := range inv.Milestones {
		note := "-"
		if m.Note != "" {
			note = esc(m.Note)
		}
		state := stateOf(m)
		if m.State == MilestoneDelivered {
			state += ", payer answers by " + stamp(m.DeliveredAt+reviewWindowSecs)
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + esc(m.Title) + " | " + gnot(m.Amount) + " | " + state + " | " + note + " |\n")
	}
	b.WriteString("\n")

	b.WriteString("## History\n\n")
	for _, e := range inv.Log {
		line := "- `" + stamp(e.At) + "` " + partyLink(e.Who) + ": " + e.Text
		if e.Detail != "" {
			line += ": " + esc(e.Detail)
		}
		b.WriteString(line + "\n")
	}
	b.WriteString("\n")

	b.WriteString("## Next step\n\n")
	b.WriteString(nextStep(inv))
	b.WriteString("\n" + link("Back to the tavern tab", "") + "\n")
	return b.String()
}

func nextStep(inv *Invoice) string {
	var b strings.Builder
	switch {
	case inv.Cancelled:
		return "This invoice is closed.\n"
	case !funded(inv):
		b.WriteString("The payer funds the invoice with the exact total:\n\n```sh\n")
		b.WriteString(cmd("Fund", inv.ID, "", strconv.FormatInt(inv.Total, 10)+denom) + "\n```\n\n")
		b.WriteString("Either side can close it before funding:\n\n```sh\n" + cmd("Cancel", inv.ID, "", "") + "\n```\n")
		return b.String()
	}
	for i, m := range inv.Milestones {
		n := strconv.Itoa(i + 1)
		switch m.State {
		case MilestonePending:
			b.WriteString("Milestone " + n + ", payee delivers:\n\n```sh\n")
			b.WriteString(cmd("Deliver", inv.ID, "-args "+n+" -args \"what you built\"", "") + "\n```\n\n")
		case MilestoneDelivered:
			b.WriteString("Milestone " + n + ", payer approves:\n\n```sh\n")
			b.WriteString(cmd("Approve", inv.ID, "-args "+n, "") + "\n```\n\n")
			b.WriteString("Or sends it back (payer), or claims after the review window (payee):\n\n```sh\n")
			b.WriteString(cmd("Reject", inv.ID, "-args "+n+" -args \"what is missing\"", "") + "\n")
			b.WriteString(cmd("Claim", inv.ID, "-args "+n, "") + "\n```\n\n")
		}
	}
	if now() > inv.Deadline {
		b.WriteString("The deadline passed. The payer can take back the undelivered milestones:\n\n```sh\n")
		b.WriteString(cmd("Refund", inv.ID, "", "") + "\n```\n")
	}
	if b.Len() == 0 {
		return "Every milestone is settled.\n"
	}
	return b.String()
}
