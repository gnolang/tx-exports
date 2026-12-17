package hocku_credit_demo

import (
	"chain"
	"strconv"
	"strings"
)

// These build values describe the local package. P11 supplies the approved
// release path, revision, and strategy binding before pinning any manifest.
const (
	deployedPackage        = "gno.land/r/g1eszjamm8d8620sj2w5szfuu6mlzd03fug3mvmn/hocku_credit_demo"
	deployedRevision       = "f318d432aa414ab2646565907b3371bba339c6eb"
	deployedStrategyID     = "hocku-credit-v1"
	deployedStrategyMode   = "hocku-credit"
	deployedCreditOperator = "g1eszjamm8d8620sj2w5szfuu6mlzd03fug3mvmn"
	deployedCreditBorrower = "g1eszjamm8d8620sj2w5szfuu6mlzd03fug3mvmn"
)

func DeploymentIdentityJSON() string {
	return `{"address":` + strconv.Quote(chain.PackageAddress(deployedPackage).String()) +
		`,"revision":` + strconv.Quote(deployedRevision) +
		`,"asset":"ugnot","strategyId":` + strconv.Quote(deployedStrategyID) +
		`,"strategyMode":` + strconv.Quote(deployedStrategyMode) +
		`,"creditOperator":` + strconv.Quote(deployedCreditOperator) +
		`,"creditBorrower":` + strconv.Quote(deployedCreditBorrower) + `}`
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

func creditJSON(credit InvoiceCredit) string {
	return `{"financed":` + strconv.FormatBool(credit.Financed) +
		`,"advance":` + quoteInt(credit.Advance) +
		`,"advanceBps":` + strconv.FormatInt(credit.AdvanceBps, 10) +
		`,"financedHeight":` + quoteInt(credit.FinancedHeight) +
		`,"defaultedHeight":` + quoteInt(credit.DefaultedHeight) + `}`
}

func invoiceJSON(entry InvoiceView) string {
	payment := "null"
	if entry.Status == invoicePaid {
		payment = `{"height":` + quoteInt(entry.Payment.Height) +
			`,"spendable":` + quoteInt(entry.Payment.Spendable) +
			`,"reserve":` + quoteInt(entry.Payment.Reserve) +
			`,"financed":` + strconv.FormatBool(entry.Payment.Financed) +
			`,"advance":` + quoteInt(entry.Payment.Advance) +
			`,"poolProceeds":` + quoteInt(entry.Payment.PoolProceeds) + `}`
	}
	// Persisted string fields are restricted to generated IDs, canonical
	// addresses and the state constants; none contain user-provided text.
	return `{"id":` + strconv.Quote(entry.ID) +
		`,"payee":` + strconv.Quote(entry.Payee.String()) + `,"asset":"ugnot"` +
		`,"amount":` + quoteInt(entry.Amount) +
		`,"reserveBps":` + strconv.FormatInt(entry.ReserveBps, 10) +
		`,"createdHeight":` + quoteInt(entry.CreatedHeight) +
		`,"expiryHeight":` + quoteInt(entry.ExpiryHeight) +
		`,"status":` + strconv.Quote(entry.Status) + `,"payment":` + payment +
		`,"credit":` + creditJSON(entry.Credit) + `}`
}
