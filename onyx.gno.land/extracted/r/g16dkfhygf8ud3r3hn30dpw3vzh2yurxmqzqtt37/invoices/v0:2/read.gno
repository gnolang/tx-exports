package invoices

import (
	"strconv"
	"strings"
	storage "gno.land/r/g16dkfhygf8ud3r3hn30dpw3vzh2yurxmqzqtt37/invoices"
)

type reader struct{}

var _ storage.InvoiceReader = reader{}

func (reader) Quote(id uint64, credit int64) int64 {
	inv := storage.MustGet(id)
	if credit <= 0 {
		panic("v0: credit must be positive")
	}
	return rates(inv).Gross(credit)
}

func (reader) Render(path string) string {
	if rest, ok := strings.CutPrefix(path, "invoice/"); ok {
		id, err := strconv.ParseUint(rest, 10, 64)
		if err != nil {
			return "# Invalid invoice id\n"
		}
		inv, found := storage.Get(id)
		if !found {
			return "# Invoice " + rest + " not found\n\nIt may have been paid and cleaned up; the indexer keeps its history.\n"
		}
		return renderInvoice(inv)
	}
	cfg := storage.GetConfig()
	return "# Ostracon invoices\n\n" +
		"- Version: " + storage.CurrentVersion() + "\n" +
		"- Stored invoices: " + strconv.Itoa(storage.Count()) + "\n" +
		"- Protocol fee: " + strconv.Itoa(int(cfg.FeeBps)) + " bps\n" +
		"- Max operator fee: " + strconv.Itoa(int(cfg.MaxOperatorBps)) + " bps\n" +
		"- Assets: " + strings.Join(storage.AllowedDenoms(), ", ") + "\n\n" +
		"View one at `:invoice/<id>`.\n"
}

func renderInvoice(inv storage.Invoice) string {
	status := inv.Status.String()
	if inv.Status == storage.StatusOpen && expired(inv) {
		status += " (expired)"
		if inv.Paid > 0 {
			status += ", awaiting settlement"
		}
	}
	remaining := inv.Amount - inv.Paid
	var sb strings.Builder
	sb.WriteString("# Invoice " + itoa(inv.ID) + "\n\n")
	sb.WriteString("- Status: **" + status + "**\n")
	sb.WriteString("- Merchant: " + string(inv.Merchant) + "\n")
	sb.WriteString("- Amount: " + i64(inv.Amount) + inv.Denom + "\n")
	sb.WriteString("- Paid: " + i64(inv.Paid) + inv.Denom + "\n")
	sb.WriteString("- Remaining: " + i64(remaining) + inv.Denom + "\n")
	sb.WriteString("- Minimum payment: " + i64(inv.MinPay) + inv.Denom + "\n")
	sb.WriteString("- Deadline: " + deadlineText(inv) + "\n")
	sb.WriteString("- Fees: " + feeModeText(inv.FeeMode) + "\n")
	if remaining > 0 && inv.Status == storage.StatusOpen && !expired(inv) {
		gross := i64(rates(inv).Gross(remaining))
		if isToken(inv.Denom) {
			sb.WriteString("- To pay the rest: approve the invoices realm for " + gross +
				" of " + inv.Denom + ", then call PayToken(" + itoa(inv.ID) + ", " + gross + ")\n")
		} else {
			sb.WriteString("- To pay the rest, call Pay(" + itoa(inv.ID) + ") and send: " + gross + inv.Denom + "\n")
		}
	}
	keys := sortedKeys(inv.Details)
	if len(keys) > 0 {
		sb.WriteString("\n## Details\n\n")
		for _, k := range keys {
			sb.WriteString("- " + mdText(k) + ": " + mdText(inv.Details[k]) + "\n")
		}
	}
	return sb.String()
}
