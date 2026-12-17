package core

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/codeproof/v1"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/registry/v1"
	"gno.land/r/gnoland/wugnot"
)

const (
	InvOpen      = "open"
	InvPaid      = "paid"
	InvCancelled = "cancelled"

	// WugnotKey is the receipt denom for invoices settled in wrapped GNOT.
	WugnotKey = "gno.land/r/gnoland/wugnot.wugnot"

	maxTTL       = 700000 // blocks, about 30 days
)

type Invoice struct {
	ID          string
	Issuer      address
	Amount      int64
	Label       string
	PurposeHash string
	Kind        string
	Ref         string
	Zone        string
	Created     int64
	Expires     int64
	Status      string
	ReceiptID   string
	Payer       address
}

type DisputeRec struct {
	Payer      address
	ReasonHash string
	Height     int64
}

var (
	invoices   = bptree.NewBPTreeN(fanout) // pad(seq) -> Invoice
	invoiceSeq int
	disputes   = bptree.NewBPTreeN(fanout) // receiptID -> DisputeRec
)

func invKey(id string) (string, bool) {
	if len(id) < 2 || id[0] != 'I' {
		return "", false
	}
	n, err := strconv.Atoi(id[1:])
	if err != nil || n < 1 {
		return "", false
	}
	return pad(n), true
}

func getInvoice(id string) (Invoice, bool) {
	k, ok := invKey(id)
	if !ok {
		return Invoice{}, false
	}
	v := invoices.Get(k)
	if v == nil {
		return Invoice{}, false
	}
	return v.(Invoice), true
}

func setInvoice(inv Invoice) {
	k, _ := invKey(inv.ID)
	invoices.Set(k, inv)
}

// CreateInvoice: active outlet/collector/issuer with an active payee. Returns the invoice id.
// @auth active issuer, outlet or collector with a bound payee
func CreateInvoice(cur realm, amountUgnot int64, label, purposeHashHex string, ttlBlocks int64, kind, refHashed string) string {
	by := caller(cur)
	if !registry.IsActiveActor(by) || PayeeOf(by) == "" {
		fail("NOT_ALLOWED")
	}
	if amountUgnot <= 0 {
		fail("BAD_AMOUNT")
	}
	if !validName(label) || !validID(kind) {
		fail("BAD_INPUT")
	}
	if !optHash(purposeHashHex) || !optHash(refHashed) {
		fail("BAD_HASH")
	}
	if ttlBlocks < 1 || ttlBlocks > maxTTL {
		fail("BAD_TTL")
	}
	invoiceSeq++
	h := runtime.ChainHeight()
	inv := Invoice{
		ID: "I" + strconv.Itoa(invoiceSeq), Issuer: by, Amount: amountUgnot, Label: label,
		PurposeHash: purposeHashHex, Kind: kind, Ref: refHashed, Zone: registry.ZoneOf(by),
		Created: h, Expires: h + ttlBlocks, Status: InvOpen,
	}
	setInvoice(inv)
	chain.Emit("InvoiceCreated", "id", inv.ID, "issuer", string(by), "amount", strconv.FormatInt(amountUgnot, 10))
	return inv.ID
}

// Pay settles an invoice on-chain: exact amount, open, unexpired. Funds are forwarded
// to the issuer's active payee in the same transaction.
// @auth anyone
// @payable
func Pay(cur realm, invoiceID string) {
	requireDirectUser(cur)
	inv, ok := getInvoice(invoiceID)
	if !ok {
		fail("UNKNOWN_INVOICE")
	}
	payee := payableTo(inv)
	requireExactUgnot(inv.Amount)
	settleInvoice(inv, caller(cur), "ugnot", "") // effects first
	forward(cur, payee, inv.Amount)              // interaction last
}

// payableTo checks an invoice can be paid now and returns the issuer's active payee.
func payableTo(inv Invoice) address {
	if inv.Status != InvOpen {
		fail("NOT_OPEN")
	}
	if runtime.ChainHeight() > inv.Expires {
		fail("EXPIRED")
	}
	if !registry.IsActiveActor(inv.Issuer) {
		fail("ISSUER_INACTIVE")
	}
	payee := PayeeOf(inv.Issuer)
	if payee == "" {
		fail("NO_PAYEE")
	}
	return payee
}

// settleInvoice marks the invoice paid and writes its receipt. It moves no coins.
func settleInvoice(inv Invoice, payer address, denom, via string) {
	rid := addReceipt(Receipt{
		Kind: KindInvoice, Settlement: SettleOnchain, Issuer: inv.Issuer, PayerAddr: payer,
		Amount: inv.Amount, Denom: denom, Label: inv.Label, PurposeHash: inv.PurposeHash,
		Ref: inv.Ref, Zone: inv.Zone, Via: via,
	})
	inv.Status, inv.ReceiptID, inv.Payer = InvPaid, rid, payer
	setInvoice(inv)
}

// PayFor settles an invoice in wrapped GNOT (1:1 with GNOT) for payer. Only realms
// allowlisted for PayFor may call it, after approving this realm for the amount.
// Core pulls the tokens straight to the payee itself, so a receipt cannot exist
// without the transfer.
// @auth integrator allowlisted for PayFor
func PayFor(cur realm, invoiceID string, payerAddr address) {
	prev := cur.Previous()
	if prev.PkgPath() == "" || !registry.IntegratorAllowed(prev.PkgPath(), "PayFor") {
		fail("NOT_ALLOWED")
	}
	if !payerAddr.IsValid() {
		fail("BAD_ADDRESS")
	}
	inv, ok := getInvoice(invoiceID)
	if !ok {
		fail("UNKNOWN_INVOICE")
	}
	payee := payableTo(inv)
	settleInvoice(inv, payerAddr, WugnotKey, prev.PkgPath())
	wugnot.TransferFrom(cross(cur), prev.Address(), payee, inv.Amount)
}

// Cancel an open invoice. Issuer only.
// @auth the invoice's issuer
func Cancel(cur realm, invoiceID string) {
	inv, ok := getInvoice(invoiceID)
	if !ok {
		fail("UNKNOWN_INVOICE")
	}
	if caller(cur) != inv.Issuer {
		fail("NOT_ALLOWED")
	}
	if inv.Status != InvOpen {
		fail("NOT_OPEN")
	}
	inv.Status = InvCancelled
	setInvoice(inv)
	chain.Emit("InvoiceCancelled", "id", inv.ID)
}

// Refund returns exactly the original on-chain amount to the payer. Issuer only, payable.
// Creates a refund receipt linked to the original. Receipts settled in wrapped GNOT
// are refunded in native GNOT, 1:1.
// @auth the receipt's issuer
// @payable
func Refund(cur realm, receiptID string) {
	requireDirectUser(cur)
	r, ok := getReceipt(receiptID)
	if !ok {
		fail("UNKNOWN_RECEIPT")
	}
	if caller(cur) != r.Issuer {
		fail("NOT_ALLOWED")
	}
	if r.Settlement != SettleOnchain || r.PayerAddr == "" || (r.Kind != KindInvoice && r.Kind != KindLevy && r.Kind != KindCorrection) {
		fail("NOT_REFUNDABLE")
	}
	if r.Status != StatusValid && r.Status != StatusDisputed {
		fail("NOT_REFUNDABLE")
	}
	requireExactUgnot(r.Amount)
	r.Status = StatusRefunded
	setReceipt(r)
	if k, ok := paidKeyOf(r); ok { // a refunded levy is no longer paid
		levyPaid.Remove(k)
	}
	addReceipt(Receipt{
		Kind: KindRefund, Settlement: SettleOnchain, Issuer: r.Issuer, PayerAddr: r.PayerAddr,
		Amount: r.Amount, Denom: "ugnot", Label: r.Label, PurposeHash: r.PurposeHash, Ref: r.Ref,
		Zone: r.Zone, Links: r.ID,
	})
	forward(cur, r.PayerAddr, r.Amount)
}

// Dispute is raised by the on-chain payer. It sets the status to disputed and stores a
// linked dispute record; the receipt's other fields are never changed.
// @auth the receipt's payer
func Dispute(cur realm, receiptID, reasonHash string) {
	r, ok := getReceipt(receiptID)
	if !ok {
		fail("UNKNOWN_RECEIPT")
	}
	if r.PayerAddr == "" || caller(cur) != r.PayerAddr {
		fail("NOT_ALLOWED")
	}
	if !codeproof.IsHashHex(reasonHash) {
		fail("BAD_HASH")
	}
	if r.Status != StatusValid {
		fail("NOT_DISPUTABLE")
	}
	r.Status = StatusDisputed
	setReceipt(r)
	disputes.Set(r.ID, DisputeRec{Payer: r.PayerAddr, ReasonHash: reasonHash, Height: runtime.ChainHeight()})
	st := issuerStat(r.Issuer)
	st.Disputes++
	issuerStats.Set(string(r.Issuer), st)
	chain.Emit("ReceiptDisputed", "id", r.ID)
}

// Correct creates a correction receipt linked to the original with a new purpose hash.
// The original is marked corrected and otherwise unchanged. Issuer only.
// @auth the receipt's issuer
func Correct(cur realm, receiptID, newPurposeHash string) {
	r, ok := getReceipt(receiptID)
	if !ok {
		fail("UNKNOWN_RECEIPT")
	}
	if caller(cur) != r.Issuer {
		fail("NOT_ALLOWED")
	}
	if !codeproof.IsHashHex(newPurposeHash) {
		fail("BAD_HASH")
	}
	if (r.Kind != KindInvoice && r.Kind != KindLevy && r.Kind != KindPurchase) || (r.Status != StatusValid && r.Status != StatusDisputed) {
		fail("NOT_CORRECTABLE")
	}
	r.Status = StatusCorrected
	setReceipt(r)
	id := addReceipt(Receipt{
		Kind: KindCorrection, Settlement: r.Settlement, Issuer: r.Issuer, PayerAddr: r.PayerAddr, PayerRef: r.PayerRef,
		Amount: r.Amount, Denom: r.Denom, Label: r.Label, PurposeHash: newPurposeHash, Ref: r.Ref,
		Zone: r.Zone, Links: r.ID, CodeHash: r.CodeHash, Via: r.Via,
	})
	if k, ok := paidKeyOf(r); ok {
		levyPaid.Set(k, id)
	}
	if r.PayerAddr != "" && r.Zone != "" {
		lastByZone.Set(string(r.PayerAddr)+"|"+r.Zone, id)
	}
}

// ---------- invoice reads ----------

// GetInvoice returns a copy of an invoice; false for unknown ids.
// @public
func GetInvoice(id string) (Invoice, bool) { return getInvoice(id) }

// InvoicePayer returns the payer of a paid invoice, or "".
// @public
func InvoicePayer(id string) address {
	inv, ok := getInvoice(id)
	if !ok {
		return ""
	}
	return inv.Payer
}

// DisputeOf returns "payer|reasonHash|height" for a disputed receipt, or "".
// @public
func DisputeOf(receiptID string) string {
	v := disputes.Get(receiptID)
	if v == nil {
		return ""
	}
	d := v.(DisputeRec)
	return string(d.Payer) + "|" + d.ReasonHash + "|" + strconv.FormatInt(d.Height, 10)
}
