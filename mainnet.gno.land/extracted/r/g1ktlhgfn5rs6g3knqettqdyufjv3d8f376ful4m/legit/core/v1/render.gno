package core

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/registry/v1"
)

const qualityNote = "\n\n_A valid code does not prove the product's physical quality._\n"

// Render routes: "", invoice/<id>, receipt/<id>, batch/<id>, levies/<zone>, line/<id>, recalls.
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "recalls":
		return renderAlerts()
	case len(parts) == 2 && parts[0] == "line":
		return renderLine(parts[1])
	case len(parts) == 2 && parts[0] == "invoice":
		return renderInvoice(parts[1])
	case len(parts) == 2 && parts[0] == "receipt":
		return renderReceipt(parts[1])
	case len(parts) == 2 && parts[0] == "batch":
		return renderBatch(parts[1])
	case len(parts) == 2 && parts[0] == "levies":
		return renderLevies(parts[1])
	}
	return "404"
}

// base is this realm's gnoweb path, used for links.
const base = "/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/core/v1"

// link is only called with ids that passed validID or were generated here.
func link(route, id string) string { return "[" + id + "](" + base + ":" + route + "/" + id + ")" }

func renderHome() string {
	out := "# Legit\n\n**Check it's real. Pay the right person. Turn honest trade into credit.**\n\n" +
		"Every sale, levy, payment and loan repayment here is a verifiable receipt. Demo issuers are samples, not real companies.\n\n"
	out += ufmt.Sprintf("| Receipts | Invoices | Batches | Credit lines |\n|---|---|---|---|\n| %d | %d | %d | %d |\n\n", receiptSeq, invoiceSeq, batches.Size(), lineSeq)
	out += "## Latest receipts\n\n"
	if receiptSeq == 0 {
		out += "None yet.\n"
	} else {
		out += "| Receipt | Kind | Issuer | Settlement | Status |\n|---|---|---|---|---|\n"
		receipts.ReverseIterateByOffset(0, 10, func(k string, v any) bool {
			r := decode(v.(string))
			out += "| " + link("receipt", r.ID) + " | " + r.Kind + " | " + sanitize.InlineText(registry.NameOf(r.Issuer)) + " | " + r.Settlement + " | " + r.Status + " |\n"
			return false
		})
	}
	out += "\n## Batches\n\n"
	if batches.Size() == 0 {
		out += "None yet.\n"
	}
	batches.IterateByOffset(0, 10, func(k string, v any) bool {
		b := v.(Batch)
		note := ""
		if b.Recalled {
			note = " **RECALLED**"
		} else if b.Expiry < Today() {
			note = " **EXPIRED**"
		}
		out += "- " + link("batch", b.ID) + " (" + sanitize.InlineText(b.Category) + ")" + note + "\n"
		return false
	})
	return out + "\n[Recalls and clone alerts](" + base + ":recalls)\n" + qualityNote
}

func renderAlerts() string {
	out := "# Recalls and clone alerts\n\n"
	if alerts.Size() == 0 {
		return out + "None yet.\n"
	}
	alerts.ReverseIterateByOffset(0, pageSize, func(k string, v any) bool {
		p := strings.Split(v.(string), "|")
		out += "- **" + p[0] + "** batch " + link("batch", p[1]) + " " + sanitize.InlineText(p[2]) + " (block " + p[3] + ")\n"
		return false
	})
	return out
}

func renderLine(id string) string {
	l, ok := getLine(id)
	if !ok {
		return "404"
	}
	return ufmt.Sprintf("# Credit line %s\n\n- lender: **%s**\n- borrower: **%s**\n- limit: %d ugnot\n- outstanding: %d ugnot\n- status: **%s**\n- borrower today: %s\n\n_The score informs lenders. It can be gamed and never approves credit._\n",
		l.ID, sanitize.InlineText(registry.NameOf(l.Lender)), sanitize.InlineText(registry.NameOf(l.Borrower)), l.Limit, l.Outstanding, l.Status, Eligibility(l.Borrower))
}

func renderInvoice(id string) string {
	inv, ok := getInvoice(id)
	if !ok {
		return "404"
	}
	out := "# Invoice " + sanitize.InlineText(inv.ID) + "\n\n"
	out += ufmt.Sprintf("- issuer: **%s** (`%s`)\n- amount: **%s** · **%s GNOT** (%d ugnot; the naira figure is entered by the issuer)\n- status: **%s**\n- expires at block: %d\n",
		sanitize.InlineText(registry.NameOf(inv.Issuer)), string(inv.Issuer), sanitize.InlineText(inv.Label), gnot(inv.Amount), inv.Amount, inv.Status, inv.Expires)
	payee := PayeeOf(inv.Issuer)
	if payee == "" {
		out += "- payee: **none active: do not pay**\n"
	} else {
		out += "- pays to (active payee): `" + string(payee) + "`\n"
	}
	if inv.ReceiptID != "" {
		out += "- receipt: " + link("receipt", inv.ReceiptID) + "\n"
	}
	return out
}

func renderReceipt(id string) string {
	r, ok := getReceipt(id)
	if !ok {
		return "404"
	}
	out := "# Receipt " + sanitize.InlineText(r.ID) + "\n\n"
	out += ufmt.Sprintf("- kind: %s\n- settlement: **%s**\n- issuer: **%s** (`%s`)\n- amount: %s\n- zone: %s\n- height: %d\n- status: **%s**\n",
		r.Kind, r.Settlement, sanitize.InlineText(registry.NameOf(r.Issuer)), string(r.Issuer), amountText(r),
		sanitize.InlineText(r.Zone), r.Height, r.Status)
	if r.Links != "" {
		out += "- linked to: " + link("receipt", r.Links) + "\n"
	}
	if r.Via != "" {
		out += "- paid through: `" + r.Via + "`\n"
	}
	if r.Settlement == SettleAttested {
		out += "\n_Attested: recorded by the issuer, not settled on-chain._\n"
	}
	return out
}

// renderBatch shows batch facts only (never per-pack data).
func renderBatch(id string) string {
	b, ok := getBatch(id)
	if !ok {
		return "404"
	}
	out := "# Batch " + sanitize.InlineText(b.ID) + "\n\n"
	out += ufmt.Sprintf("- category: %s\n- product: %s\n- maker: **%s**\n- provider: **%s**\n- expiry: %d\n- packs: %d\n- recalled: %t\n",
		sanitize.InlineText(b.Category), sanitize.InlineText(b.Product), sanitize.InlineText(registry.NameOf(b.Maker)),
		sanitize.InlineText(registry.NameOf(b.Provider)), b.Expiry, b.Count, b.Recalled)
	if b.Recalled {
		out += "- recall reason: " + sanitize.InlineText(b.RecallReason) + "\n"
	}
	if b.Expiry < Today() {
		out += "- **expired**\n"
	}
	out += "- root: `" + b.Root + "`\n"
	if c := Corrections(id); c != "" {
		out += "\n## Corrections (visible log)\n\n" + sanitize.Block(c) + "\n"
	}
	return out + qualityNote
}

func renderLevies(zone string) string {
	out := "# Levies in " + sanitize.InlineText(zone) + "\n\n"
	n := 0
	levies.Iterate(zone+"|", zone+"}", func(k string, v any) bool {
		lv := v.(Levy)
		n++
		out += ufmt.Sprintf("- **%s** `%s`: %d ugnot, %s, period %s\n", sanitize.InlineText(lv.Name), lv.ID, lv.Amount, sanitize.InlineText(lv.Label), lv.Period)
		return n >= pageSize
	})
	if n == 0 {
		return "404"
	}
	return out
}

// gnot formats ugnot as GNOT with up to 6 decimals, e.g. 50000 -> "0.05".
func gnot(u int64) string {
	sign := ""
	if u < 0 {
		sign, u = "-", -u
	}
	whole, frac := strconv.FormatInt(u/1000000, 10), strconv.FormatInt(u%1000000, 10)
	if frac == "0" {
		return sign + whole
	}
	frac = strings.TrimRight(strings.Repeat("0", 6-len(frac))+frac, "0")
	return sign + whole + "." + frac
}

// amountText shows the GNOT amount next to the issuer's naira label. Attested receipts
// moved no coins, so they show the label only.
func amountText(r Receipt) string {
	if r.Denom == "" && r.Label == "" && r.Amount == 0 {
		return "none recorded (this receipt records a sale, not a payment)"
	}
	label := sanitize.InlineText(r.Label)
	switch r.Denom {
	case "ugnot":
		return "**" + label + "** · **" + gnot(r.Amount) + " GNOT** (" + strconv.FormatInt(r.Amount, 10) + " ugnot; the naira figure is entered by the issuer)"
	case WugnotKey:
		return "**" + label + "** · **" + gnot(r.Amount) + " wrapped GNOT** (the naira figure is entered by the issuer)"
	}
	return "**" + label + "** (" + sanitize.InlineText(r.Denom) + ", entered by the issuer)"
}
