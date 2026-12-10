package hocku_sim

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

const (
	invoiceOpen     = "open"
	invoicePaid     = "paid"
	invoiceCanceled = "canceled"
	invoiceExpired  = "expired"
	maxInvoicePage  = 50
)

type PaymentReceipt struct {
	Height    int64
	Spendable int64
	Reserve   int64
}

// InvoiceView contains only the fields intentionally shared by a payment link.
// Monetary values are integer ugnot; a zero expiry means no expiry.
type InvoiceView struct {
	ID            string
	Payee         address
	Asset         string
	Amount        int64
	ReserveBps    int64
	CreatedHeight int64
	ExpiryHeight  int64
	Status        string
	Payment       PaymentReceipt
}

var invoices = make(map[string]InvoiceView)
var ownerInvoices = make(map[address][]string)

func CreateInvoice(cur realm, amount, reserveBps, expiryHeight int64, requestID string) string {
	owner := directOwner(cur)
	requireNoAttachedFunds()
	checkRequest(owner, requestID)
	splitAmount(amount, reserveBps) // Validate the amount and rate at creation.
	height := runtime.ChainHeight()
	if expiryHeight != 0 && expiryHeight <= height {
		panic("invalid_invoice_expiry")
	}

	ids := ownerInvoices[owner]
	id := invoiceID(owner, len(ids))
	if _, exists := invoices[id]; exists {
		panic("invoice_id_collision")
	}
	invoices[id] = InvoiceView{
		ID: id, Payee: owner, Asset: nativeDenom, Amount: amount, ReserveBps: reserveBps,
		CreatedHeight: height, ExpiryHeight: expiryHeight, Status: invoiceOpen,
	}
	ownerInvoices[owner] = append(ids, id)
	recordOperation(owner, "CreateInvoice", "new", requestID, height)
	chain.Emit("InvoiceCreated", "invoice_id", id, "payee", owner.String(), "asset", nativeDenom)
	return id
}

func CancelInvoice(cur realm, id, requestID string) {
	owner := directOwner(cur)
	requireNoAttachedFunds()
	entry := requireInvoice(id)
	if entry.Payee != owner {
		panic("unauthorized")
	}
	checkRequest(owner, requestID)
	height := runtime.ChainHeight()
	requireOpen(entry, height)
	entry.Status = invoiceCanceled
	invoices[id] = entry
	recordOperation(owner, "CancelInvoice", id, requestID, height)
	chain.Emit("InvoiceCanceled", "invoice_id", id, "payee", owner.String(), "asset", nativeDenom)
}

func PayInvoice(cur realm, id, requestID string) {
	runtime.AssertOriginCall()
	payer := directOwner(cur)
	entry := requireInvoice(id)
	height := runtime.ChainHeight()
	requireOpen(entry, height)
	checkRequest(payer, requestID)
	requirePayment(cur, entry.Amount)
	reserve, spendable := splitAmount(entry.Amount, entry.ReserveBps)

	// Only this message's attached money can fund the spendable transfer.
	// Payment does not depend on a strategy, quote, operator, or position.
	if spendable != 0 {
		sender := banker.NewBanker(banker.BankerTypeOriginSend, cur)
		sender.SendCoins(cur.Address(), entry.Payee, chain.Coins{{Denom: nativeDenom, Amount: spendable}})
	}
	creditIdle(cur, entry.Payee, reserve)
	entry.Status = invoicePaid
	entry.Payment = PaymentReceipt{Height: height, Spendable: spendable, Reserve: reserve}
	invoices[id] = entry
	recordOperation(payer, "PayInvoice", id, requestID, height)
	chain.Emit("InvoicePaid", "invoice_id", id, "payee", entry.Payee.String(), "asset", nativeDenom,
		"amount", strconv.FormatInt(entry.Amount, 10), "spendable", strconv.FormatInt(spendable, 10),
		"reserve", strconv.FormatInt(reserve, 10))
}

// GetInvoice returns a value copy and derives expiry without writing state.
func GetInvoice(id string) (InvoiceView, bool) {
	entry, exists := invoices[id]
	entry.Status = effectiveStatus(entry, runtime.ChainHeight())
	return entry, exists
}

// ListInvoiceIDs is a public, owner-filtered read, not an authorization check.
// Offset is the zero-based creation index, and limit is capped to bound reads.
func ListInvoiceIDs(owner address, offset, limit int) []string {
	if offset < 0 || limit < 1 || limit > maxInvoicePage {
		panic("invalid_invoice_page")
	}
	ids := ownerInvoices[owner]
	if offset >= len(ids) {
		return []string{}
	}
	if limit > len(ids)-offset {
		limit = len(ids) - offset
	}
	page := make([]string, limit)
	copy(page, ids[offset:offset+limit])
	return page
}

func invoiceID(owner address, index int) string {
	digest := sha256.Sum256([]byte("hocku/invoice/v1:" + owner.String() + ":" + strconv.Itoa(index)))
	return hex.EncodeToString(digest[:])
}

func requireInvoice(id string) InvoiceView {
	entry, exists := invoices[id]
	if !exists {
		panic("invoice_not_found")
	}
	return entry
}

func effectiveStatus(entry InvoiceView, height int64) string {
	if entry.Status == invoiceOpen && entry.ExpiryHeight != 0 && height >= entry.ExpiryHeight {
		return invoiceExpired
	}
	return entry.Status
}

func requireOpen(entry InvoiceView, height int64) {
	switch effectiveStatus(entry, height) {
	case invoiceExpired:
		panic("invoice_expired")
	case invoiceOpen:
		return
	default:
		panic("invoice_closed")
	}
}
