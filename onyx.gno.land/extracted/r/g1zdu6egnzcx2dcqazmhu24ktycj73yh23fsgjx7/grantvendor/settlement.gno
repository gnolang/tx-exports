package grantvendor

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
)

const invoicePaid = "paid"
const treasuryHostPath = "gno.land/r/g1zdu6egnzcx2dcqazmhu24ktycj73yh23fsgjx7/grantrooms"

type Settlement struct {
	InvoiceID int64
	Room      address
	Recipient address
	Amount    int64
	Denom     string
	Height    int64
}

type settlementCheckpoint struct {
	roomBalance      int64
	recipientBalance int64
}

var (
	checkpoints = make(map[int64]settlementCheckpoint)
	settlements = make(map[int64]Settlement)
)

func assertSettlementCaller(cur realm, room address) {
	caller := cur.Previous()
	host, _, isSubrealm := chain.SplitPkgSubPath(caller.PkgPath())
	if !isSubrealm || host != treasuryHostPath || caller.Address() != room {
		panic("authorized room sub-realm required")
	}
}

// BeginSettlement records native balances immediately before a room pays.
func BeginSettlement(cur realm, invoiceID int64) {
	invoice := ReadPayableInvoice(invoiceID)
	assertSettlementCaller(cur, invoice.Room)
	if invoice.Room == invoice.Recipient {
		panic("room and recipient must differ")
	}
	if _, exists := checkpoints[invoiceID]; exists {
		panic("settlement already in progress")
	}
	bank := banker.NewReadonlyBanker()
	checkpoints[invoiceID] = settlementCheckpoint{
		roomBalance: bank.GetCoin(invoice.Room, invoice.Denom),
		recipientBalance: bank.GetCoin(invoice.Recipient, invoice.Denom),
	}
}

// FinalizeSettlement verifies the room debit and vendor credit before marking the invoice paid.
func FinalizeSettlement(cur realm, invoiceID int64) {
	invoice := ReadPayableInvoice(invoiceID)
	assertSettlementCaller(cur, invoice.Room)
	before, exists := checkpoints[invoiceID]
	if !exists {
		panic("settlement checkpoint required")
	}
	bank := banker.NewReadonlyBanker()
	roomBalance := bank.GetCoin(invoice.Room, invoice.Denom)
	recipientBalance := bank.GetCoin(invoice.Recipient, invoice.Denom)
	if roomBalance > before.roomBalance || before.roomBalance-roomBalance != invoice.Amount ||
		recipientBalance < before.recipientBalance || recipientBalance-before.recipientBalance != invoice.Amount {
		panic("invoice settlement balance mismatch")
	}

	height := runtime.ChainHeight()
	settlements[invoiceID] = Settlement{
		InvoiceID: invoiceID, Room: invoice.Room, Recipient: invoice.Recipient,
		Amount: invoice.Amount, Denom: invoice.Denom, Height: height,
	}
	invoice.State = invoicePaid
	invoices[invoiceID] = invoice
	delete(checkpoints, invoiceID)
	chain.Emit("InvoiceSettled", "invoice_id", strconv.FormatInt(invoiceID, 10),
		"room", string(invoice.Room), "recipient", string(invoice.Recipient),
		"amount", strconv.FormatInt(invoice.Amount, 10), "denom", invoice.Denom,
		"height", strconv.FormatInt(height, 10))
}

// ReadSettlement returns the committed receipt for a paid invoice.
func ReadSettlement(invoiceID int64) Settlement {
	receipt, exists := settlements[invoiceID]
	if !exists {
		panic("settlement not found")
	}
	return receipt
}
