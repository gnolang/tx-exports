package grantrooms

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/r/g1zdu6egnzcx2dcqazmhu24ktycj73yh23fsgjx7/grantvendor"
)

// PayInvoice settles a vendor invoice with the assigned manager's room funds.
func PayInvoice(cur realm, roomID int64, invoiceID int64) {
	runtime.AssertOriginCall()
	room := ReadRoom(roomID)
	caller := cur.Previous()
	if !caller.IsUserCall() || caller.Address() != room.Manager {
		panic("assigned room manager required")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("invoice payment does not accept attached funds")
	}
	assertRoomActive(roomID)
	invoice := grantvendor.ReadPayableInvoice(invoiceID)
	payer := cur.Sub(roomSubpath(roomID))
	if payer.Address() != room.Treasury || invoice.Room != payer.Address() {
		panic("invoice belongs to a different room")
	}
	if invoice.Amount <= 0 || invoice.Denom != grantDenom || invoice.Recipient == payer.Address() {
		panic("invalid invoice payment terms")
	}
	if invoice.Amount > ReadRoomBalance(roomID).Available {
		panic("insufficient available room funds")
	}

	checkInvoiceApproval(room, invoiceID, invoice.Amount)
	grantvendor.BeginSettlement(cross(payer), invoiceID)
	coins := chain.NewCoins(chain.NewCoin(invoice.Denom, invoice.Amount))
	banker.NewBanker(banker.BankerTypeRealmSend, payer).SendCoins(payer.Address(), invoice.Recipient, coins)
	grantvendor.FinalizeSettlement(cross(payer), invoiceID)
	room.Spent += invoice.Amount
	rooms[roomID] = room
}
