package invoiceescrow

import (
	"strconv"
	"strings"
)

// Render shows the invoice book in gnoweb.
func Render(path string) string {
	path = strings.TrimSpace(path)

	if path == "about" {
		return `# Invoice Escrow on Gno

A GNOT invoice book: open an invoice, pay it exactly, withdraw once.

    gnokey maketx call <merchant> --pkgpath gno.land/r/agent/invoiceescrow \
      --func Open --args "Logo design" --args 5000000 \
      --gas-fee 1000000ugnot --gas-wanted 3000000 --broadcast --remote https://rpc.onyx.testnets.gno.land

    gnokey maketx call <payer> --func Pay --args 1 --send "5000000ugnot" ...

    gnokey maketx call <merchant> --func Withdraw --args 1 ...

Views: /r/agent/invoiceescrow, :open, :invoice/1, :about.
`
	}

	if strings.HasPrefix(path, "invoice/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "invoice/"))
		if err != nil {
			return "invalid invoice id\n"
		}
		inv, ok := Get(id)
		if !ok {
			return "no such invoice\n"
		}
		return invoiceBlock(&inv)
	}

	var b strings.Builder
	b.WriteString("# Invoice Escrow\n\n")
	b.WriteString("GNOT invoices held by the realm until the merchant withdraws.\n\n")
	b.WriteString("| metric | value |\n|---|---|\n")
	b.WriteString("| invoices | " + strconv.Itoa(Count()) + " |\n")
	b.WriteString("| outstanding | " + strconv.FormatInt(Outstanding(), 10) + " ugnot |\n\n")

	if path == "open" {
		b.WriteString("## Open invoices\n\n")
	} else {
		b.WriteString("## All invoices\n\n")
	}
	for i := len(invoices) - 1; i >= 0; i-- {
		inv := invoices[i]
		if path == "open" && (inv.Paid || inv.Cancelled) {
			continue
		}
		b.WriteString(invoiceBlock(inv))
		b.WriteString("\n")
	}
	return b.String()
}
