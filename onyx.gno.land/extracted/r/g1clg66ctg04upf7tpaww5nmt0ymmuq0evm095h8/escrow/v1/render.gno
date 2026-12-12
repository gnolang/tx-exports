package escrow

import (
	"strconv"
	"strings"

	"chain/runtime/unsafe"
)

// fallbackPath is used only when the realm is rendered outside a realm frame
// (for example from a unit test helper). On chain the path comes from the
// frame, so the same code renders correctly wherever it is deployed.
const fallbackPath = "gno.land/r/simsue/escrow"

// selfLink is the gnoweb prefix of this realm, such as /r/<addr>/escrow.
func selfLink() string {
	p := fallbackPath
	if cur := unsafe.CurrentRealm().PkgPath(); cur != "" {
		p = cur
	}
	return "/" + strings.TrimPrefix(p, "gno.land/")
}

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
	b.WriteString("Open a deal from a wallet call: `Open(\"g1seller\", \"g1arbiter\", \"design work\")` ")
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
		b.WriteString("| [" + itoa(d.ID) + "](" + selfLink() + ":deal/" + itoa(d.ID) + ") | ")
		b.WriteString(amountText(d.Amount) + " | " + d.State + " | ")
		b.WriteString(short(d.Buyer) + " | " + short(d.Seller) + " | " + d.Memo + " |\n")
	}
	return b.String()
}

func renderDeal(d *Deal) string {
	var b strings.Builder
	b.WriteString("# Deal " + itoa(d.ID) + " - " + d.State + "\n\n")
	b.WriteString("**Amount:** " + amountText(d.Amount) + " GNOT\n\n")
	b.WriteString("**Memo:** " + d.Memo + "\n\n")
	b.WriteString("| role | address |\n| --- | --- |\n")
	b.WriteString("| buyer | `" + d.Buyer.String() + "` |\n")
	b.WriteString("| seller | `" + d.Seller.String() + "` |\n")
	b.WriteString("| arbiter | `" + d.Arbiter.String() + "` |\n\n")
	b.WriteString("**Opened:** " + d.OpenedAt.UTC().Format("2006-01-02 15:04 UTC") + "\n\n")
	if d.Reason != "" {
		b.WriteString("**Dispute reason:** " + d.Reason + "\n\n")
	}
	if d.State == Released || d.State == Refunded {
		b.WriteString("**Closed:** " + d.ClosedAt.UTC().Format("2006-01-02 15:04 UTC") +
			" by `" + d.ClosedBy.String() + "`\n\n")
		if d.Note != "" {
			b.WriteString("**Note:** " + d.Note + "\n\n")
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

// amountText writes ugnot as GNOT with at least two decimals and no trailing
// zeros beyond that: 3000000 -> "3.00", 1250000 -> "1.25", 1 -> "0.000001".
func amountText(ugnot int64) string {
	sign := ""
	if ugnot < 0 {
		sign = "-"
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	fracText := itoa64(frac)
	for len(fracText) < 6 {
		fracText = "0" + fracText
	}
	for len(fracText) > 2 && fracText[len(fracText)-1] == '0' {
		fracText = fracText[:len(fracText)-1]
	}
	return sign + itoa64(whole) + "." + fracText
}

func itoa64(n int64) string { return strconv.FormatInt(n, 10) }

func short(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func itoa(n int) string { return strconv.Itoa(n) }
