package hocku_sim

import (
	"chain"
	"strconv"
	"strings"
)

// These build values describe the local package. P11 supplies the approved
// release path, revision, and strategy binding before pinning any manifest.
const (
	deployedPackage      = "gno.land/r/g1ephear6dy5qel6pvse67fv25tnvxfv390su0zj/hocku_sim"
	deployedRevision     = "575a2e370f1ea6709913ff2f82f972abeb2ce5aa"
	deployedStrategyID   = "onyx-fixture-v1"
	deployedStrategyMode = "simulation"
)

func DeploymentIdentityJSON() string {
	return `{"address":` + strconv.Quote(chain.PackageAddress(deployedPackage).String()) +
		`,"revision":` + strconv.Quote(deployedRevision) +
		`,"asset":"ugnot","strategyId":` + strconv.Quote(deployedStrategyID) +
		`,"strategyMode":` + strconv.Quote(deployedStrategyMode) + `}`
}

func quoteInt(value int64) string {
	return strconv.Quote(strconv.FormatInt(value, 10))
}

func GetInvoiceJSON(id string) string {
	entry, exists := GetInvoice(id)
	if !exists {
		return "null"
	}
	return invoiceJSON(entry)
}

func ListInvoicesJSON(owner address, offset, limit int) string {
	ids := ListInvoiceIDs(owner, offset, limit)
	values := make([]string, 0, len(ids))
	for _, id := range ids {
		entry, _ := GetInvoice(id)
		values = append(values, invoiceJSON(entry))
	}
	return "[" + strings.Join(values, ",") + "]"
}

func invoiceJSON(entry InvoiceView) string {
	payment := "null"
	if entry.Status == invoicePaid {
		payment = `{"height":` + quoteInt(entry.Payment.Height) +
			`,"spendable":` + quoteInt(entry.Payment.Spendable) +
			`,"reserve":` + quoteInt(entry.Payment.Reserve) + `}`
	}
	// Persisted string fields are restricted to generated IDs, canonical
	// addresses and the state constants; none contain user-provided text.
	return `{"id":` + strconv.Quote(entry.ID) +
		`,"payee":` + strconv.Quote(entry.Payee.String()) + `,"asset":"ugnot"` +
		`,"amount":` + quoteInt(entry.Amount) +
		`,"reserveBps":` + strconv.FormatInt(entry.ReserveBps, 10) +
		`,"createdHeight":` + quoteInt(entry.CreatedHeight) +
		`,"expiryHeight":` + quoteInt(entry.ExpiryHeight) +
		`,"status":` + strconv.Quote(entry.Status) + `,"payment":` + payment + `}`
}
