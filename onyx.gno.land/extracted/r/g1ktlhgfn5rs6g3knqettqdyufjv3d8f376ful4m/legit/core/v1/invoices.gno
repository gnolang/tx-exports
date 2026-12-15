package core

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/codeproof/v1"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/registry/v1"
)

const (
	InvOpen      = "open"
	InvPaid      = "paid"
	InvCancelled = "cancelled"
	maxTTL       = CoolingBlocks * 30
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
	invoices   avl.Tree // pad(seq) -> Invoice
	invoiceSeq int
	disputes   avl.Tree // receiptID -> DisputeRec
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
func Pay(cur realm, invoiceID string) {
	requireDirectUser(cur)
	inv, ok := getInvoice(invoiceID)
	if !ok {
		fail("UNKNOWN_INVOICE")
	}
	if inv.Status != InvOpen {
		fail("NOT_OPEN")
	}
	if runtime.ChainHeight() > inv.Expires {
		fail("EXPIRED")
	}
	requireExactUgnot(inv.Amount)
	if !registry.IsActiveActor(inv.Issuer) {
		fail("ISSUER_INACTIVE")
	}
	payee := PayeeOf(inv.Issuer)
	if payee == "" {
		fail("NO_PAYEE")
	}
	// effects first
	rid := addReceipt(Receipt{
		Kind: KindInvoice, Settlement: SettleOnchain, Issuer: inv.Issuer, PayerAddr: caller(cur),
		Amount: inv.Amount, Denom: "ugnot", Label: inv.Label, PurposeHash: inv.PurposeHash,
		Ref: inv.Ref, Zone: inv.Zone,
	})
	inv.Status, inv.ReceiptID, inv.Payer = InvPaid, rid, caller(cur)
	setInvoice(inv)
	// interaction last
	forward(cur, payee, inv.Amount)
}

// Cancel an open invoice. Issuer only.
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
// Creates a refund receipt linked to the original.
func Refund(cur realm, receiptID string) {
	requireDirectUser(cur)
	r, ok := getReceipt(receiptID)
	if !ok {
		fail("UNKNOWN_RECEIPT")
	}
	if caller(cur) != r.Issuer {
		fail("NOT_ALLOWED")
	}
	if r.Settlement != SettleOnchain || r.PayerAddr == "" || (r.Kind != KindInvoice && r.Kind != KindLevy) {
		fail("NOT_REFUNDABLE")
	}
	if r.Status != StatusValid && r.Status != StatusDisputed {
		fail("NOT_REFUNDABLE")
	}
	requireExactUgnot(r.Amount)
	r.Status = StatusRefunded
	setReceipt(r)
	addReceipt(Receipt{
		Kind: KindRefund, Settlement: SettleOnchain, Issuer: r.Issuer, PayerAddr: r.PayerAddr,
		Amount: r.Amount, Denom: r.Denom, Label: r.Label, PurposeHash: r.PurposeHash, Ref: r.Ref,
		Zone: r.Zone, Links: r.ID,
	})
	forward(cur, r.PayerAddr, r.Amount)
}

// Dispute is raised by the on-chain payer. It sets the status to disputed and stores a
// linked dispute record; the receipt's other fields are never changed.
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
	chain.Emit("ReceiptDisputed", "id", r.ID)
}

// Correct creates a correction receipt linked to the original with a new purpose hash.
// The original is marked corrected and otherwise unchanged. Issuer only.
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
	if r.Kind == KindCorrection || r.Kind == KindRefund || (r.Status != StatusValid && r.Status != StatusDisputed) {
		fail("NOT_CORRECTABLE")
	}
	r.Status = StatusCorrected
	setReceipt(r)
	addReceipt(Receipt{
		Kind: KindCorrection, Settlement: r.Settlement, Issuer: r.Issuer, PayerAddr: r.PayerAddr, PayerRef: r.PayerRef,
		Amount: r.Amount, Denom: r.Denom, Label: r.Label, PurposeHash: newPurposeHash, Ref: r.Ref,
		Zone: r.Zone, Links: r.ID,
	})
}

// ---------- invoice reads ----------

func GetInvoice(id string) (Invoice, bool) { return getInvoice(id) }

// InvoicePayer returns the payer of a paid invoice, or "".
func InvoicePayer(id string) address {
	inv, ok := getInvoice(id)
	if !ok {
		return ""
	}
	return inv.Payer
}

// DisputeOf returns "payer|reasonHash|height" for a disputed receipt, or "".
func DisputeOf(receiptID string) string {
	v := disputes.Get(receiptID)
	if v == nil {
		return ""
	}
	d := v.(DisputeRec)
	return string(d.Payer) + "|" + d.ReasonHash + "|" + strconv.FormatInt(d.Height, 10)
}
