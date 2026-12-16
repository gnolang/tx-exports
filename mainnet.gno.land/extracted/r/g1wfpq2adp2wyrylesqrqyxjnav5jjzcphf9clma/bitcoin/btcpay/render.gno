package btcpay

import (
	"strconv"
	"strings"

	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcrelay"
)

const webApp = "https://vubui6667.github.io/realm-tap/#"

// payPage is where payers go: real bitcoin has pages of its own, so its invoice numbers are never
// read as test ones.
func payPage() string {
	if realBitcoin() {
		return webApp + "/bitcoin/pay/"
	}
	return webApp + "/pay/"
}

// Render shows btcpay's overview at "" and one invoice at "<id>".
func Render(path string) string {
	if id, err := strconv.ParseUint(strings.TrimSpace(path), 10, 64); err == nil {
		return renderInvoice(id)
	}
	tip, _ := btcrelay.Tip()
	var b strings.Builder
	b.WriteString("# btcpay: take bitcoin in any realm\n\n")
	b.WriteString("Open an invoice for a Bitcoin address and an amount; the payer pays from any wallet; btcpay proves the " +
		"payment against Bitcoin headers verified on Gno by the [relay realm](" + strings.TrimPrefix("gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcrelay", "gno.land") +
		"). No bridge, no custodian, no oracle.\n\n")
	// Bold numbers rather than headings, so they stay out of gnoweb's table of contents.
	b.WriteString("**" + commas(count) + "** invoices opened · **" + commas(paidCount) + "** paid in bitcoin · Bitcoin " +
		strings.TrimPrefix(btcrelay.Network(), "bitcoin-") + " block **" + commas(tip) + "** seen by the relay\n\n")

	b.WriteString("## Use it from your realm\n\n")
	b.WriteString("```go\nimport \"" + strings.TrimPrefix("gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcpay", "") + "\"\n\n" +
		"func Buy(cur realm, item string) uint64 {\n" +
		"\t// your realm becomes the invoice's merchant; 1 = confirmations wanted\n" +
		"\tid := btcpay.Open(cross(cur), \"<your tb1/bc1 address>\", 5_000, \"item \"+item, 1)\n" +
		"\torders[id] = item // remember what the invoice is for\n" +
		"\treturn id // send the payer to " + payPage() + "<id>\n" +
		"}\n\n" +
		"func Deliver(cur realm, id uint64) {\n" +
		"\tif !btcpay.IsPaid(id) { panic(\"not paid yet\") }\n" +
		"\t// ...deliver orders[id]\n" +
		"}\n```\n\n")
	b.WriteString("> [!NOTE] The rules\n")
	b.WriteString("> - Each open invoice to an address has an exact amount of its own (the asked amount, or up to " +
		commas(MaxBump) + " sats more), so one payment settles one invoice.\n")
	b.WriteString("> - The payment must be one transaction, mined within " + commas(PayWindow) + " blocks after the invoice opened.\n")
	if realBitcoin() {
		b.WriteString("> - This is real bitcoin. An invoice may ask for at most " + commas(MaxInvoiceSats) + " sats.\n")
		b.WriteString("> - Bitcoin payments can't be undone: a wrong amount, or one mined too late, reaches the merchant's " +
			"address and settles nothing here.\n")
	}
	b.WriteString("> - Confirmations (1 to 6) are counted by work on testnet4, so free minimum-difficulty blocks barely count.\n")
	b.WriteString("> - Anyone may submit the proof with `Pay`; the relay bot does it automatically.\n")
	b.WriteString("> - An invoice id from a user proves nothing by itself: open invoices from your realm, or check `Terms`.\n\n")

	b.WriteString("## Recent invoices\n\n")
	n := 0
	invoices.ReverseIterate("", "", func(_ string, v any) bool {
		inv := v.(*Invoice)
		if n == 0 {
			b.WriteString("| Invoice | Merchant | Memo | Amount | Status |\n|---|---|---|---|---|\n")
		}
		b.WriteString("| [#" + u64(inv.ID) + "](:" + u64(inv.ID) + ") | " + merchantLabel(inv) + " | " + cell(inv.Memo) +
			" | " + commas(inv.Sats) + " sats | " + statusOf(inv) + " |\n")
		n++
		return n >= 20
	})
	if n == 0 {
		b.WriteString("_No invoices yet._\n")
	}
	return b.String()
}

func renderInvoice(id uint64) string {
	v := invoices.Get(be(id))
	if v == nil {
		return "# No such invoice\n"
	}
	inv := v.(*Invoice)
	status := statusOf(inv)
	est, left := deadline(inv, status)
	var b strings.Builder
	b.WriteString("# Invoice #" + u64(inv.ID) + "\n\n")
	if inv.Memo != "" {
		b.WriteString("**" + escape(inv.Memo) + "**, for " + merchantLabel(inv) + "\n\n")
	}
	switch status {
	case "paid":
		b.WriteString("> [!TIP] Paid\n> Settled by Bitcoin transaction `" + inv.PaidTx + "` in block " + commas(inv.PaidHeight) + ".\n\n")
	case "expired":
		b.WriteString("> [!WARNING] Expired\n> Not paid within its window. Ask the merchant for a new invoice.\n\n")
	default:
		b.WriteString("> [!NOTE] Waiting for payment\n> Pay exactly **" + commas(inv.Sats) + " sats** to `" + inv.Address +
			"` in one transaction, mined within about " + commas(left) + " more blocks (around block " + commas(est) + "). It settles after " +
			commas(inv.Confirmations) + " confirmation(s).\n\n")
		b.WriteString("<gno-button href=\"" + payPage() + u64(inv.ID) + "\" label=\"Pay with QR code and live status\" />\n\n")
	}
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Amount | " + commas(inv.Sats) + " sats (asked " + commas(inv.AskedSats) + ") |\n")
	b.WriteString("| Pay to | `" + inv.Address + "` |\n")
	b.WriteString("| Window | " + commas(inv.Window) + " blocks of work after block " + commas(inv.After) + " |\n")
	b.WriteString("| Confirmations | " + commas(inv.Confirmations) + " |\n")
	b.WriteString("| Merchant | `" + inv.Merchant.String() + "` |\n")
	return b.String()
}

func merchantLabel(inv *Invoice) string {
	if inv.MerchantPkg != "" {
		p := strings.TrimPrefix(inv.MerchantPkg, "gno.land")
		return "[`" + p + "`](" + p + ")"
	}
	s := inv.Merchant.String()
	return "`" + s[:6] + "…" + s[len(s)-4:] + "`"
}

// cell keeps a memo inside its table cell, as plain text.
func cell(s string) string { return strings.ReplaceAll(escape(s), "\\|", "/") }

func escape(s string) string {
	var b strings.Builder
	for _, r := range s {
		if strings.ContainsRune("\\`*_{}[]()<>#+-.!|~", r) {
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

// commas formats 1234567 as 1,234,567.
func commas(v uint64) string {
	s := u64(v)
	var b strings.Builder
	for i, c := range s {
		if i > 0 && (len(s)-i)%3 == 0 {
			b.WriteByte(',')
		}
		b.WriteRune(c)
	}
	return b.String()
}
