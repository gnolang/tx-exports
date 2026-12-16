package tablink

import (
	"chain/markdown"
	"strconv"
	"strings"
	"time"
)

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac+1000000, 10)[1:]
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

func statusBadge(inv *Invoice) string {
	if inv.Status == StatusOpen && time.Now().Unix() >= inv.ExpiresAt {
		return "EXPIRED (refundable)"
	}
	return inv.Status
}

func invoiceLine(inv *Invoice) string {
	return "| " + strconv.Itoa(inv.ID) +
		" | " + markdown.EscapeInline(inv.Item) +
		" | " + gnot(inv.Amount) +
		" | " + gnot(inv.Paid) +
		" | " + statusBadge(inv) + " |\n"
}

// Render is the gnoweb page: "" board, "invoice/<id>" detail, "help".
func Render(path string) string {
	if path == "help" {
		return "# TabLink — how it works\n\n" +
			"1. **Seller** calls `CreateInvoice(item, amountUgnot, expirySeconds, buyer)` — `buyer` may be `\"\"` (anyone pays) or a `g1...` address (only they pay).\n" +
			"2. **Share the link** to `invoice/<id>` on this page.\n" +
			"3. **Buyer** calls `Pay(id)` with `-send <amount>ugnot`. Partial payments accumulate in escrow; overpayment aborts.\n" +
			"4. At full payment the tab flips to **PAID** — only then can the **seller** `Release(id)` the escrow.\n" +
			"5. Expired before full payment? Each payer `Refund(id)`s their own contribution. Seller can `Cancel(id)` an untouched tab.\n\n" +
			"Example:\n\n```\n" +
			"gnokey maketx call -pkgpath gno.land/r/g1ys4gxf9eczza60wxvq9vezawg49l4x6hfpmp2k/tablink \\\n" +
			"  -func CreateInvoice -args \"2x coffee\" -args 500000 -args 86400 -args \"\" \\\n" +
			"  -gas-fee 100000ugnot -gas-wanted 2000000 -chainid onyx-1 \\\n" +
			"  -remote https://rpc.onyx.testnets.gno.land:443 -broadcast <key>\n" +
			"gnokey maketx call -pkgpath gno.land/r/g1ys4gxf9eczza60wxvq9vezawg49l4x6hfpmp2k/tablink \\\n" +
			"  -func Pay -args 1 -send 500000ugnot \\\n" +
			"  -gas-fee 100000ugnot -gas-wanted 2000000 -chainid onyx-1 \\\n" +
			"  -remote https://rpc.onyx.testnets.gno.land:443 -broadcast <key>\n```\n"
	}
	if strings.HasPrefix(path, "invoice/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "invoice/"))
		if err != nil {
			return "# TabLink\n\nInvalid invoice id.\n"
		}
		inv, ok := invoices[id]
		if !ok {
			return "# TabLink\n\nInvoice " + strconv.Itoa(id) + " not found.\n"
		}
		buyer := inv.Buyer
		if buyer == "" {
			buyer = "anyone"
		}
		out := "# TabLink invoice #" + strconv.Itoa(inv.ID) + "\n\n" +
			"## " + markdown.EscapeInline(inv.Item) + "\n\n" +
			"- **Status:** " + statusBadge(inv) + "\n" +
			"- **Amount due:** " + gnot(inv.Amount) + " (" + strconv.FormatInt(inv.Amount, 10) + " ugnot)\n" +
			"- **Paid into escrow:** " + gnot(inv.Paid) + "\n" +
			"- **Remaining:** " + gnot(inv.Amount-inv.Paid) + "\n" +
			"- **Seller:** `" + string(inv.Seller) + "`\n" +
			"- **Who can pay:** `" + buyer + "`\n" +
			"- **Payers so far:** " + strconv.Itoa(inv.Payers) + "\n" +
			"- **Expires:** " + time.Unix(inv.ExpiresAt, 0).UTC().Format("2006-01-02 15:04 UTC") + "\n\n"
		switch statusBadge(inv) {
		case StatusOpen:
			out += "Pay this tab with `Pay(" + strconv.Itoa(inv.ID) + ")` and `-send " +
				strconv.FormatInt(inv.Amount-inv.Paid, 10) + "ugnot` (partial payments welcome).\n"
		case StatusPaid:
			out += "Fully paid. The seller can now `Release(" + strconv.Itoa(inv.ID) + ")` the escrow.\n"
		case StatusReleased:
			out += "Escrow released to the seller. Tab closed.\n"
		case "EXPIRED (refundable)":
			out += "Expired before full payment. Payers can `Refund(" + strconv.Itoa(inv.ID) + ")` their contribution.\n"
		}
		return out
	}

	out := "# TabLink — invoice tabs with on-chain escrow\n\n" +
		"Share a tab, get paid in GNOT, escrow holds the money until the tab is **fully** paid. " +
		"Expired tabs refund every payer. Built for the Gnome Tavern Hackathon on Onyx testnet.\n\n" +
		"**" + Stats() + "**\n\n"
	if nextID == 1 {
		out += "No invoices yet. Create the first one — see the `help` page.\n"
		return out
	}
	out += "| # | Item | Due | Paid | Status |\n|---|---|---|---|---|\n"
	start := nextID - 1
	if start > 50 {
		out += "\n_Showing latest 50 of " + strconv.Itoa(nextID-1) + " invoices._\n\n"
	}
	shown := 0
	for id := start; id >= 1 && shown < 50; id-- {
		out += invoiceLine(invoices[id])
		shown++
	}
	out += "\nOpen `invoice/<id>` for detail and payment instructions, `help` for the full flow.\n"
	return out
}
