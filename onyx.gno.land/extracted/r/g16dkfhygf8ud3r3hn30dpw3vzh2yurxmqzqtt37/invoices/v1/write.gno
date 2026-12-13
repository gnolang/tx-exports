package invoices

import (
	"chain/runtime"
	"strconv"

	fee "gno.land/p/g16dkfhygf8ud3r3hn30dpw3vzh2yurxmqzqtt37/fee/v0"
	ivc "gno.land/p/g16dkfhygf8ud3r3hn30dpw3vzh2yurxmqzqtt37/invoice/v0"
	"gno.land/r/nt/grc20reg/v0"
	storage "gno.land/r/g16dkfhygf8ud3r3hn30dpw3vzh2yurxmqzqtt37/invoices"
)

type writer struct{}

var _ storage.InvoiceWriter = writer{}

// Create creates a new invoice with the given parameters.
func (writer) Create(_ int, rlm realm, merchant address, a storage.CreateArgs) uint64 {
	cfg := storage.GetConfig()
	if !storage.IsDenomAllowed(a.Denom) {
		panic("v1: asset not allowed: " + a.Denom)
	}
	kind := deadlineKind(a.DeadlineKind, a.Deadline)
	if a.FeeMode < 0 || a.FeeMode > int(storage.FeeOUR) {
		panic("v1: fee mode must be 0 (BEN), 1 (SHA) or 2 (OUR)")
	}
	if a.OperatorBps < 0 || a.OperatorBps > int(cfg.MaxOperatorBps) {
		panic("v1: operator fee must be 0.." + strconv.Itoa(int(cfg.MaxOperatorBps)) + " bps")
	}
	if a.Operator != "" && !a.Operator.IsValid() {
		panic("v1: invalid operator address")
	}
	mode := storage.FeeMode(a.FeeMode)
	if a.Amount > 0 && !payableInFull(ratesFor(mode, cfg.FeeBps, uint16(a.OperatorBps)), a.Amount) {
		panic("v1: amount too small to cover its fees")
	}
	payTo, payBps := ivc.ParsePayees(a.PayTo, merchant)
	id := storage.Insert(0, rlm,
		merchant, a.Denom, a.Amount, ivc.MinPay(a.Amount, a.MinPayDivisor),
		kind, a.Deadline,
		mode, cfg.FeeBps, a.Operator, uint16(a.OperatorBps),
		payTo, payBps, ivc.ParsePayers(a.Payers), ivc.ParseDetails(a.Details),
	)
	storage.Emit(0, rlm, "InvoiceCreated",
		"id", itoa(id),
		"merchant", string(merchant),
		"denom", a.Denom,
		"amount", i64(a.Amount),
		"operator", string(a.Operator),
	)
	return id
}

// Pay: native coins, already received by the invoices realm (-send).
func (writer) Pay(_ int, rlm realm, payer address, id uint64, denom string, sent int64) {
	inv := storage.MustGet(id)
	assertRail(inv, false)
	b := checkPay(inv, payer, denom, sent)
	settlePayment(0, rlm, inv, payer, b, func(to address, amount int64) int64 {
		storage.Payout(cross(rlm), to, denom, amount)
		return 0 // coins always move, even back to the payer
	})
}

// PayToken: a GRC20 token, pulled from the payer's allowance to the invoices
// realm straight to each recipient. If the allowance or balance is short, the
// token panics and the whole payment is undone.
func (writer) PayToken(_ int, rlm realm, payer address, id uint64, amount int64) {
	inv := storage.MustGet(id)
	assertRail(inv, true)
	b := checkPay(inv, payer, inv.Denom, amount)
	settlePayment(0, rlm, inv, payer, b, func(to address, amt int64) int64 {
		// to == payer: the share is already where it belongs (and GRC20
		// refuses transfers to self, which would block the whole payment).
		if to == payer {
			return amt
		}
		if amt > 0 {
			grc20reg.TransferFrom(0, rlm, inv.Denom, payer, to, amt)
		}
		return 0
	})
}

// settlePayment records an accepted payment, then moves the money with move
// (native payout or token pull) and emits the event. Records first, then
// money: if anything panics, the whole transaction is undone anyway.
//
// move returns how much of amount stayed with the payer without moving (a
// token share owed to the payer themselves). The event reports it as "kept",
// so "sent" minus "kept" is what actually left the payer. A payment where
// nothing would leave the payer at all is refused: it would mark the invoice
// paid with no funds behind it.
func settlePayment(_ int, rlm realm, inv storage.Invoice, payer address, b fee.Breakdown, move func(to address, amount int64) int64) {
	paid := inv.Paid + b.Credit
	status := storage.StatusOpen
	if paid == inv.Amount {
		status = storage.StatusPaid
	}
	storage.SetProgress(0, rlm, inv.ID, paid, status, 0)

	kept := move(storage.GetConfig().FeeRecipient, b.ProtocolFee)
	kept += move(inv.Operator, b.OperatorFee)
	for i, amt := range fee.Shares(b.ToPayees, inv.PayBps) {
		kept += move(inv.PayTo[i], amt)
	}
	if kept == b.Sent {
		panic("v1: nothing would leave your balance; you are the only recipient of this payment")
	}

	attrs := []string{
		"id", itoa(inv.ID),
		"payer", string(payer),
		"denom", inv.Denom,
		"sent", i64(b.Sent),
		"kept", i64(kept),
		"credit", i64(b.Credit),
		"protocol_fee", i64(b.ProtocolFee),
		"operator_fee", i64(b.OperatorFee),
		"paid", i64(paid),
		"remaining", i64(inv.Amount - paid),
		"status", status.String(),
	}
	storage.Emit(0, rlm, "InvoicePaid", append(attrs, detailAttrs(inv.Details)...)...)
}

func (writer) Cancel(_ int, rlm realm, caller address, id uint64) {
	inv := mustOwn(caller, id)
	if inv.Status != storage.StatusOpen {
		panic("v1: only an open invoice can be cancelled")
	}
	if inv.Paid > 0 {
		panic("v1: a payment has been made; the invoice runs until paid in full or expired")
	}
	storage.SetProgress(0, rlm, id, 0, storage.StatusCancelled, runtime.ChainHeight())
	storage.Emit(0, rlm, "InvoiceCancelled", "id", itoa(id))
}

func (writer) Confirm(_ int, rlm realm, caller address, id uint64) {
	inv := mustOwn(caller, id)
	if inv.Status != storage.StatusPaid {
		panic("v1: only a paid invoice can be confirmed")
	}
	storage.SetProgress(0, rlm, id, inv.Paid, storage.StatusConfirmed, runtime.ChainHeight())
	storage.Emit(0, rlm, "InvoiceConfirmed", "id", itoa(id))
}

func (writer) Settle(_ int, rlm realm, caller address, id uint64, note string) {
	inv := mustOwn(caller, id)
	if inv.Status != storage.StatusOpen || !expired(inv) || inv.Paid == 0 {
		panic("v1: only an expired, part-paid invoice can be settled")
	}
	if len(note) > ivc.MaxDetailValue {
		panic("v1: note longer than " + strconv.Itoa(ivc.MaxDetailValue) + " bytes")
	}
	storage.SetProgress(0, rlm, id, inv.Paid, storage.StatusSettled, runtime.ChainHeight())
	storage.Emit(0, rlm, "InvoiceSettled",
		"id", itoa(id),
		"paid", i64(inv.Paid),
		"unpaid", i64(inv.Amount-inv.Paid),
		"note", note,
	)
}

func (writer) Cleanup(_ int, rlm realm, caller address, id uint64) {
	inv := mustOwn(caller, id)
	if why := notCleanable(inv); why != "" {
		panic("v1: cannot clean up yet: " + why)
	}
	storage.Delete(0, rlm, id)
	storage.Emit(0, rlm, "InvoiceCleanedUp", "id", itoa(id), "status", inv.Status.String())
}
