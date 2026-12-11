package grantvendor

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/bech32"
	"strconv"
	"strings"
	"unicode"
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
	lastInvoiceID       int64
	invoices            = make(map[int64]Invoice)
	roomInvoices        = make(map[address]map[int64]int64)
	roomInvoiceCounts   = make(map[address]int64)
	issuerInvoices      = make(map[address]map[int64]int64)
	issuerInvoiceCounts = make(map[address]int64)
	references          = make(map[string]int64)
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
	return issueInvoice(cur, roomAddress, amount, reference)
}
func issueInvoice(cur realm, roomAddress address, amount int64, reference string) int64 {
	issuer := invoiceSigner(cur)
	checkRoomAddress(roomAddress)
	if amount <= 0 {
		panic("invoice amount must be positive")
	}
	reference = strings.TrimSpace(reference)
	if len(reference) == 0 || len(reference) > maxReferenceBytes || !utf8.ValidString(reference) {
		panic("invoice reference must contain 1 to 80 UTF-8 bytes")
	}
	for _, r := range reference {
		if unicode.IsControl(r) {
			panic("control characters not allowed")
		}
	}
	if lastInvoiceID == maxInvoiceID {
		panic("invoice ID range exhausted")
	}
	key := string(issuer) + string(roomAddress) + reference
	if previous := references[key]; previous != 0 && invoices[previous].State != invoiceVoided {
		panic("duplicate vendor invoice reference")
	}
	id := lastInvoiceID + 1
	invoices[id] = Invoice{
		ID: id, Reference: reference, Room: roomAddress, Issuer: issuer,
		Recipient: issuer, Amount: amount, Denom: invoiceDenom, State: invoiceOpen,
	}
	lastInvoiceID = id
	references[key] = id
	if roomInvoices[roomAddress] == nil {
		roomInvoices[roomAddress] = make(map[int64]int64)
	}
	if issuerInvoices[issuer] == nil {
		issuerInvoices[issuer] = make(map[int64]int64)
	}
	roomInvoiceCounts[roomAddress]++
	issuerInvoiceCounts[issuer]++
	roomInvoices[roomAddress][roomInvoiceCounts[roomAddress]] = id
	issuerInvoices[issuer][issuerInvoiceCounts[issuer]] = id
	chain.Emit("InvoiceIssued", "invoice_id", strconv.FormatInt(id, 10), "room", string(roomAddress), "issuer", string(issuer))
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

func InvoiceCount() int64                 { return lastInvoiceID }
func RoomInvoiceCount(room address) int64 { return roomInvoiceCounts[room] }
func RoomInvoiceID(room address, position int64) int64 {
	if position < 1 || position > roomInvoiceCounts[room] {
		panic("room invoice position out of range")
	}
	return roomInvoices[room][position]
}
func IssuerInvoiceCount(issuer address) int64 { return issuerInvoiceCounts[issuer] }
func IssuerInvoiceID(issuer address, position int64) int64 {
	if position < 1 || position > issuerInvoiceCounts[issuer] {
		panic("issuer invoice position out of range")
	}
	return issuerInvoices[issuer][position]
}

var issueRequests = make(map[address]map[string]int64)

func checkIssueRequest(key string) {
	if len(key) < 16 || len(key) > 64 {
		panic("request key must be 16 to 64 characters")
	}
	for _, r := range key {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '-' || r == '_') {
			panic("invalid request key")
		}
	}
}
func ReadIssueRequest(signer address, key string) int64 {
	checkIssueRequest(key)
	return issueRequests[signer][key]
}
func IssueInvoiceOnce(cur realm, roomAddress address, amount int64, reference string, key string) int64 {
	runtime.AssertOriginCall()
	issuer := invoiceSigner(cur)
	checkIssueRequest(key)
	if issueRequests[issuer][key] != 0 {
		panic("request already committed")
	}
	id := issueInvoice(cur, roomAddress, amount, reference)
	if issueRequests[issuer] == nil {
		issueRequests[issuer] = make(map[string]int64)
	}
	issueRequests[issuer][key] = id
	return id
}
