package escrow

import (
	"fmt"
	"strings"
)

// Render is the realm's whole UI: a list at the root and one page per deal.
func Render(path string) string {
	switch {
	case path == "" || path == "/":
		return renderHome()
	case strings.HasPrefix(path, "deal/"):
		id, ok := parseID(strings.TrimPrefix(path, "deal/"))
		if !ok || id > len(deals) {
			return "# Not found\n\nNo deal lives at this path.\n"
		}
		return renderDeal(deals[id-1])
	}
	return "# Not found\n\nNo page lives at this path.\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# GnoEscrow\n\n")
	b.WriteString("Two parties, one arbiter, no custodian. A buyer locks GNOT against a memo; ")
	b.WriteString("the buyer releases it, the seller returns it, and a dispute can only be closed by ")
	b.WriteString("the arbiter named when the deal was opened. Each deal pays out in the transaction ")
	b.WriteString("that changes its state, so the realm never holds the money.\n\n")
	b.WriteString("Open a deal from a wallet call: `Open(\"g1seller…\", \"g1arbiter…\", \"design work\")` ")
	b.WriteString("with the amount attached. Release with `Release(id)`; hand back with `Refund(id, note)`; ")
	b.WriteString("freeze with `Dispute(id, reason)`; rule with `Resolve(id, true|false, note)`.\n\n")
	if len(deals) == 0 {
		b.WriteString("_No deals yet._\n")
		return b.String()
	}
	b.WriteString("## Deals\n\n")
	b.WriteString("| id | amount (GNOT) | state | buyer | seller | memo |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	for _, d := range deals {
		fmt.Fprintf(&b, "| [%d](/r/simsue/escrow/deal/%d) | %.2f | %s | %s | %s | %s |\n",
			d.ID, d.ID, float64(d.Amount)/1e6, d.State, short(d.Buyer), short(d.Seller), d.Memo)
	}
	return b.String()
}

func renderDeal(d *Deal) string {
	var b strings.Builder
	fmt.Fprintf(&b, "# Deal %d — %s\n\n", d.ID, d.State)
	fmt.Fprintf(&b, "**Amount:** %.6f GNOT\n\n", float64(d.Amount)/1e6)
	fmt.Fprintf(&b, "**Memo:** %s\n\n", d.Memo)
	fmt.Fprintf(&b, "| role | address |\n| --- | --- |\n")
	fmt.Fprintf(&b, "| buyer | `%s` |\n| seller | `%s` |\n| arbiter | `%s` |\n\n", d.Buyer, d.Seller, d.Arbiter)
	fmt.Fprintf(&b, "**Opened:** %s\n\n", d.OpenedAt.UTC().Format("2006-01-02 15:04 UTC"))
	if d.Reason != "" {
		fmt.Fprintf(&b, "**Dispute reason:** %s\n\n", d.Reason)
	}
	if d.State == Released || d.State == Refunded {
		fmt.Fprintf(&b, "**Closed:** %s by `%s`\n\n", d.ClosedAt.UTC().Format("2006-01-02 15:04 UTC"), d.ClosedBy)
		if d.Note != "" {
			fmt.Fprintf(&b, "**Note:** %s\n\n", d.Note)
		}
	}
	switch d.State {
	case Held:
		b.WriteString("Buyer: `Release(" + itoa(d.ID) + ")` pays the seller. Seller: `Refund(" +
			itoa(d.ID) + ", note)` returns it. Either side: `Dispute(" + itoa(d.ID) + ", reason)`.\n")
	case Disputed:
		b.WriteString("Waiting on the arbiter: `Resolve(" + itoa(d.ID) +
			", true|false, note)` pays the seller or refunds the buyer.\n")
	}
	return b.String()
}

func short(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func itoa(n int) string { return fmt.Sprintf("%d", n) }
