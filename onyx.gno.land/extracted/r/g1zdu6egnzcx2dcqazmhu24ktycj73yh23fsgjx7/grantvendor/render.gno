package grantvendor

import (
	"strconv"
	"strings"
	"unicode"
)

const vendorURL = "/r/g1zdu6egnzcx2dcqazmhu24ktycj73yh23fsgjx7/grantvendor"
const invoicesPerView = 10

// Render exposes the committed invoice terms and receipts to gnoweb.
func Render(path string) string {
	if path == "" {
		return renderInvoices(lastInvoiceID)
	}
	if len(path) > 40 {
		return vendorViewMissing()
	}
	view, value, ok := strings.Cut(path, "/")
	if !ok {
		return vendorViewMissing()
	}
	id, err := strconv.ParseInt(value, 10, 64)
	if err != nil || id < 1 || id > lastInvoiceID {
		return vendorViewMissing()
	}
	invoice := invoices[id]
	switch view {
	case "invoices":
		return renderInvoices(id)
	case "invoice":
		return renderInvoice(invoice)
	case "receipt":
		if receipt, exists := settlements[id]; exists {
			return renderReceipt(receipt)
		}
		return "# Receipt unavailable\n\nA receipt appears after payment settles.\n\n[View invoice](" + vendorPath("invoice", id) + ")\n"
	}
	return vendorViewMissing()
}

func vendorViewMissing() string {
	return "# Vendor view unavailable\n\n[Browse vendor invoices](" + vendorURL + ")\n"
}

func vendorPath(view string, id int64) string {
	return vendorURL + ":" + view + "/" + strconv.FormatInt(id, 10)
}

func renderInvoices(last int64) string {
	var page strings.Builder
	page.WriteString("# Vendor invoices\n\n")
	if last == 0 {
		page.WriteString("No invoices have been issued.\n")
		return page.String()
	}
	for id := last; id > 0 && last-id < invoicesPerView; id-- {
		invoice := invoices[id]
		page.WriteString("- [" + publicInvoiceText(invoice.Reference) + "](" + vendorPath("invoice", id) + ") · " + invoice.State + "\n")
	}
	if last > invoicesPerView {
		page.WriteString("\n[Older invoices](" + vendorPath("invoices", last-invoicesPerView) + ")\n")
	}
	return page.String()
}

func renderInvoice(invoice Invoice) string {
	page := "[Vendor invoices](" + vendorURL + ")\n\n# Invoice " + strconv.FormatInt(invoice.ID, 10) + "\n\n" +
		"- **Reference:** " + publicInvoiceText(invoice.Reference) + "\n" +
		"- **Status:** " + invoice.State + "\n" +
		"- **Authorized room treasury:** `" + string(invoice.Room) + "`\n" +
		"- **Issuer:** `" + string(invoice.Issuer) + "`\n" +
		"- **Recipient:** `" + string(invoice.Recipient) + "`\n" +
		"- **Amount:** " + strconv.FormatInt(invoice.Amount, 10) + " " + invoice.Denom + "\n"
	if receipt, exists := settlements[invoice.ID]; exists {
		page += "- **Verified paying room:** `" + string(receipt.Room) + "`\n\n" +
			"[View settlement receipt](" + vendorPath("receipt", invoice.ID) + ")\n"
	}
	return page
}

func renderReceipt(receipt Settlement) string {
	id := strconv.FormatInt(receipt.InvoiceID, 10)
	return "[Invoice " + id + "](" + vendorPath("invoice", receipt.InvoiceID) + ")\n\n# Settlement receipt\n\n" +
		"- **Status:** paid\n" +
		"- **Verified paying room:** `" + string(receipt.Room) + "`\n" +
		"- **Recipient:** `" + string(receipt.Recipient) + "`\n" +
		"- **Amount:** " + strconv.FormatInt(receipt.Amount, 10) + " " + receipt.Denom + "\n" +
		"- **Confirmed block height:** " + strconv.FormatInt(receipt.Height, 10) + "\n"
}

// Decode punctuation as text only, after the Markdown parser recognizes structure.
func publicInvoiceText(label string) string {
	var text strings.Builder
	for _, char := range strings.Join(strings.Fields(label), " ") {
		if unicode.IsControl(char) {
			continue
		}
		if char <= '~' && (unicode.IsPunct(char) || unicode.IsSymbol(char)) {
			text.WriteString("&#" + strconv.Itoa(int(char)) + ";")
		} else {
			text.WriteRune(char)
		}
	}
	return text.String()
}
