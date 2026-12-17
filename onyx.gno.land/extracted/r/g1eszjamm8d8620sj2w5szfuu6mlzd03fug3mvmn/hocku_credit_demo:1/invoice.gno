package hocku_credit_demo

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

const (
	invoiceOpen      = "open"
	invoicePaid      = "paid"
	invoiceCanceled  = "canceled"
	invoiceExpired   = "expired"
	invoiceDefaulted = "defaulted"
	maxInvoicePage   = 50
)

type PaymentReceipt struct {
	Height       int64
	Spendable    int64
	Reserve      int64
	Financed     bool
	Advance      int64
	PoolProceeds int64
}

// InvoiceCredit is an additive financing record. A financed invoice still
// belongs to its original payee; only its spendable repayment is redirected
// to the credit pool.
type InvoiceCredit struct {
	Financed        bool
	Advance         int64
	AdvanceBps      int64
	FinancedHeight  int64
	DefaultedHeight int64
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
	Credit        InvoiceCredit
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
	if entry.Credit.Financed {
		panic("invoice_financed")
	}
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

	walletSpendable := spendable
	poolProceeds := int64(0)
	advance := int64(0)
	if entry.Credit.Financed {
		// The client's attached money is already at the realm. The pool keeps
		// the spendable share and releases the advance from receivables; the
		// freelancer still receives the invoice's reserve share.
		advance = entry.Credit.Advance
		creditRepay(cur, entry, spendable)
		creditIdle(cur, entry.Payee, reserve)
		walletSpendable = 0
		poolProceeds = spendable
	} else {
		// Only this message's attached money can fund the spendable transfer.
		// Payment does not depend on a strategy, quote, operator, or position.
		if spendable != 0 {
			sender := banker.NewBanker(banker.BankerTypeOriginSend, cur)
			sender.SendCoins(cur.Address(), entry.Payee, chain.Coins{{Denom: nativeDenom, Amount: spendable}})
		}
		creditIdle(cur, entry.Payee, reserve)
	}
	entry.Status = invoicePaid
	entry.Payment = PaymentReceipt{
		Height: height, Spendable: walletSpendable, Reserve: reserve,
		Financed: entry.Credit.Financed, Advance: advance, PoolProceeds: poolProceeds,
	}
	invoices[id] = entry
	requireCreditSolvency(cur)
	recordOperation(payer, "PayInvoice", id, requestID, height)
	chain.Emit("InvoicePaid", "invoice_id", id, "payee", entry.Payee.String(), "asset", nativeDenom,
		"amount", strconv.FormatInt(entry.Amount, 10), "spendable", strconv.FormatInt(walletSpendable, 10),
		"reserve", strconv.FormatInt(reserve, 10), "financed", strconv.FormatBool(entry.Credit.Financed),
		"advance", strconv.FormatInt(advance, 10), "pool_proceeds", strconv.FormatInt(poolProceeds, 10))
}

// FinanceInvoice advances the spendable share of an open invoice to its
// payee. The invoice must have an expiry so the pool can recognize a default.
func FinanceInvoice(cur realm, id string, advanceBps int64, requestID string) int64 {
	owner := directOwner(cur)
	requireNoAttachedFunds()
	checkRequest(owner, requestID)
	entry := requireInvoice(id)
	if entry.Payee != owner {
		panic("unauthorized")
	}
	height := runtime.ChainHeight()
	requireOpen(entry, height)
	updated, advance := creditFinanceInvoice(cur, entry, advanceBps)
	invoices[id] = updated
	requireCreditSolvency(cur)
	recordOperation(owner, "FinanceInvoice", id, requestID, height)
	chain.Emit("InvoiceFinanced", "invoice_id", id, "payee", owner.String(), "asset", nativeDenom,
		"advance", strconv.FormatInt(advance, 10), "advance_bps", strconv.FormatInt(advanceBps, 10))
	return advance
}

// MarkDefault recognizes an expired financed invoice. The caller pays gas;
// the pool state change is factual and does not grant operator authority.
func MarkDefault(cur realm, id, requestID string) int64 {
	caller := directOwner(cur)
	requireNoAttachedFunds()
	checkRequest(caller, requestID)
	entry := requireInvoice(id)
	height := runtime.ChainHeight()
	updated, absorbed := creditMarkDefault(cur, entry)
	invoices[id] = updated
	requireCreditSolvency(cur)
	recordOperation(caller, "MarkDefault", id, requestID, height)
	chain.Emit("InvoiceDefaulted", "invoice_id", id, "payee", entry.Payee.String(), "asset", nativeDenom,
		"advance", strconv.FormatInt(entry.Credit.Advance, 10),
		"junior_absorbed", strconv.FormatInt(absorbed, 10))
	return absorbed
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
