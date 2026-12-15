package core

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/registry/v1"
)

const qualityNote = "\n\n_A valid code does not prove the product's physical quality._\n"

// Render routes: "", invoice/<id>, receipt/<id>, batch/<id>, levies/<zone>.
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return "# Legit core\n\nVerifiable receipts for goods, levies and payments. Demo issuers are samples, not real companies.\n\n" +
			ufmt.Sprintf("- receipts: %d\n- invoices: %d\n- batches: %d\n\nRoutes: invoice/<id>, receipt/<id>, batch/<id>, levies/<zone>\n", receiptSeq, invoiceSeq, batches.Size())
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

func renderInvoice(id string) string {
	inv, ok := getInvoice(id)
	if !ok {
		return "404"
	}
	out := "# Invoice " + sanitize.InlineText(inv.ID) + "\n\n"
	out += ufmt.Sprintf("- issuer: **%s** (`%s`)\n- amount: %d ugnot (%s)\n- status: **%s**\n- expires at block: %d\n",
		sanitize.InlineText(registry.NameOf(inv.Issuer)), string(inv.Issuer), inv.Amount, sanitize.InlineText(inv.Label), inv.Status, inv.Expires)
	payee := PayeeOf(inv.Issuer)
	if payee == "" {
		out += "- payee: **none active: do not pay**\n"
	} else {
		out += "- pays to (active payee): `" + string(payee) + "`\n"
	}
	if inv.ReceiptID != "" {
		out += "- receipt: " + inv.ReceiptID + "\n"
	}
	return out
}

func renderReceipt(id string) string {
	r, ok := getReceipt(id)
	if !ok {
		return "404"
	}
	out := "# Receipt " + sanitize.InlineText(r.ID) + "\n\n"
	out += ufmt.Sprintf("- kind: %s\n- settlement: **%s**\n- issuer: **%s** (`%s`)\n- amount: %d %s (%s)\n- zone: %s\n- height: %d\n- status: **%s**\n",
		r.Kind, r.Settlement, sanitize.InlineText(registry.NameOf(r.Issuer)), string(r.Issuer), r.Amount, sanitize.InlineText(r.Denom),
		sanitize.InlineText(r.Label), sanitize.InlineText(r.Zone), r.Height, r.Status)
	if r.Links != "" {
		out += "- links: " + r.Links + "\n"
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

var _ = strconv.Itoa
