package grantvendor

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/bech32"
	"strings"
	"unicode/utf8"
)

const invoiceOpen = "open"
const invoiceVoided = "voided"
const invoiceDenom = "ugnot"
const maxInvoiceID = 9223372036854775807
const maxReferenceBytes = 80

type Invoice struct {
	ID        int64
	Reference string
	Room      address
	Issuer    address
	Recipient address
	Amount    int64
	Denom     string
	State     string
}

var (
	lastInvoiceID int64
	invoices      = make(map[int64]Invoice)
)

func invoiceSigner(cur realm) address {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("direct vendor call required")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("invoice management does not accept attached funds")
	}
	return caller.Address()
}

func checkRoomAddress(room address) {
	value := string(room)
	if len(value) != 40 || value != strings.ToLower(value) {
		panic("invalid room address")
	}
	prefix, payload, err := bech32.DecodeToBase256(value)
	if err != nil || prefix != "g" || len(payload) != 20 || strings.Trim(string(payload), "\x00") == "" {
		panic("invalid room address")
	}
}

// IssueInvoice fixes the terms and sets the authenticated vendor as recipient.
func IssueInvoice(cur realm, roomAddress address, amount int64, reference string) int64 {
	runtime.AssertOriginCall()
	issuer := invoiceSigner(cur)
	checkRoomAddress(roomAddress)
	if amount <= 0 {
		panic("invoice amount must be positive")
	}
	reference = strings.TrimSpace(reference)
	if len(reference) == 0 || len(reference) > maxReferenceBytes || !utf8.ValidString(reference) {
		panic("invoice reference must contain 1 to 80 UTF-8 bytes")
	}
	if lastInvoiceID == maxInvoiceID {
		panic("invoice ID range exhausted")
	}
	id := lastInvoiceID + 1
	invoices[id] = Invoice{
		ID: id, Reference: reference, Room: roomAddress, Issuer: issuer,
		Recipient: issuer, Amount: amount, Denom: invoiceDenom, State: invoiceOpen,
	}
	lastInvoiceID = id
	return id
}

// VoidInvoice closes an open invoice while preserving its original terms.
func VoidInvoice(cur realm, invoiceID int64) {
	runtime.AssertOriginCall()
	issuer := invoiceSigner(cur)
	invoice := ReadInvoice(invoiceID)
	if invoice.Issuer != issuer {
		panic("invoice issuer required")
	}
	if invoice.State != invoiceOpen {
		panic("invoice is not open")
	}
	invoice.State = invoiceVoided
	invoices[invoiceID] = invoice
}

// ReadInvoice returns a copy of an invoice, including its committed state.
func ReadInvoice(invoiceID int64) Invoice {
	invoice, exists := invoices[invoiceID]
	if !exists {
		panic("invoice not found")
	}
	return invoice
}

// ReadPayableInvoice returns the immutable terms of an open invoice.
func ReadPayableInvoice(invoiceID int64) Invoice {
	invoice := ReadInvoice(invoiceID)
	if invoice.State != invoiceOpen {
		panic("invoice is not open")
	}
	return invoice
}
