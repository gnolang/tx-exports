package aevumpay

import "strconv"

const (
	StatusOpen      = "OPEN"
	StatusSettled   = "SETTLED"
	StatusCancelled = "CANCELLED"
)

type Invoice struct {
	ID                  string
	Merchant            address
	ExternalInvoiceID   string
	AmountMicroUSD      int64
	Memo                string
	Status              string
	SettlementReference string
}

var invoices = map[string]Invoice{}

func CreateInvoice(cur realm, externalInvoiceID string, amountMicroUSD int64, memo string) string {
	if !cur.IsCurrent() {
		return ""
	}
	merchant := cur.Previous().Address()
	if externalInvoiceID == "" || amountMicroUSD <= 0 {
		return ""
	}

	id := merchant.String() + "/" + externalInvoiceID
	if _, exists := invoices[id]; exists {
		return ""
	}

	invoices[id] = Invoice{
		ID:                 id,
		Merchant:           merchant,
		ExternalInvoiceID:  externalInvoiceID,
		AmountMicroUSD:     amountMicroUSD,
		Memo:               memo,
		Status:             StatusOpen,
	}
	return id
}

func SettleInvoice(cur realm, invoiceID string, settlementReference string) bool {
	if !cur.IsCurrent() {
		return false
	}
	caller := cur.Previous().Address()
	invoice, exists := invoices[invoiceID]
	if !exists || invoice.Merchant != caller || invoice.Status != StatusOpen || settlementReference == "" {
		return false
	}

	invoice.Status = StatusSettled
	invoice.SettlementReference = settlementReference
	invoices[invoiceID] = invoice
	return true
}

func CancelInvoice(cur realm, invoiceID string) bool {
	if !cur.IsCurrent() {
		return false
	}
	caller := cur.Previous().Address()
	invoice, exists := invoices[invoiceID]
	if !exists || invoice.Merchant != caller || invoice.Status != StatusOpen {
		return false
	}

	invoice.Status = StatusCancelled
	invoices[invoiceID] = invoice
	return true
}

func GetInvoice(invoiceID string) (Invoice, bool) {
	invoice, exists := invoices[invoiceID]
	return invoice, exists
}

func InvoiceCount() int {
	return len(invoices)
}

func Render(path string) string {
	return "# AevumPay Invoice Registry\n\n" +
		"On-chain invoice references: **" + strconv.Itoa(len(invoices)) + "**\n\n" +
		"Create an invoice with CreateInvoice, then retrieve it with GetInvoice. " +
		"Only the creating merchant can mark an open invoice settled or cancel it.\n\n" +
		"Settlement references are merchant-submitted attestations; this realm does not independently verify transactions on QDay Aevum or transfer tokens."
}
