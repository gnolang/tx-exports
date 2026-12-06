package turnup

import (
	"chain/runtime"
)

// Reserve buys one spot by attaching exactly the event's deposit amount in
// ugnot to this call. The coins are held by the realm until the reservation
// is resolved (check-in refund, cancellation refund, organizer-failure
// refund, zero-attendance refund, or no-show forfeiture).
//
// Rules enforced here:
//   - one reservation per wallet per event
//   - reservations close when capacity is reached or the reservation cutoff
//     (== transfer cancellation cutoff) passes
//   - the attached amount must be exactly the deposit, in ugnot only
//   - the first reservation locks all financial and schedule parameters
func Reserve(cur realm, eventID uint64) {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	now := nowSec()
	ev := mustGetEvent(eventID)

	// ---- guards: no state mutation before all checks pass ----
	if ev.Status != StatusOpen {
		panic("turnup: the event is not open for reservations")
	}
	if now > ev.ReservationCutoff {
		panic("turnup: the reservation deadline has passed")
	}
	if len(ev.Reservations) >= ev.Capacity {
		panic("turnup: the event is full")
	}
	if _, exists := ev.Reservations[caller]; exists {
		panic("turnup: this wallet already holds a reservation for the event")
	}
	if attachedUGNOT() != ev.DepositAmount {
		panic("turnup: attach exactly the deposit amount in ugnot")
	}

	// ---- mutations ----
	ev.Reservations[caller] = &Reservation{
		Holder:        caller,
		DepositAmount: ev.DepositAmount,
		Status:        ResActive,
		CreatedAt:     now,
	}
	ev.HolderOrder = append(ev.HolderOrder, caller)
	// The first reservation locks the financial configuration.
	ev.Locked = true
}

// OfferTransfer proposes moving the caller's reservation to another wallet.
// The reservation itself and its deposit stay locked in the realm. The
// receiving wallet must explicitly accept before the reservation moves.
// A new offer replaces any previous pending offer.
//
// Offers are only possible while the event is open and the cancellation
// cutoff has not passed. Only an active reservation can be offered. The
// receiving wallet must not already hold a reservation for the event.
func OfferTransfer(cur realm, eventID uint64, toWallet address) {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	now := nowSec()
	ev := mustGetEvent(eventID)

	// ---- guards ----
	if ev.Status != StatusOpen {
		panic("turnup: transfers require an open event")
	}
	if now > ev.ReservationCutoff {
		panic("turnup: the cancellation cutoff has passed; transfers are closed")
	}
	res, ok := ev.Reservations[caller]
	if !ok {
		panic("turnup: the caller holds no reservation for this event")
	}
	if res.Status != ResActive {
		panic("turnup: only an active reservation can be transferred")
	}
	if toWallet == caller {
		panic("turnup: a reservation cannot be transferred to its current holder")
	}
	if !validAddress(toWallet) {
		panic("turnup: invalid receiving wallet address")
	}
	if _, exists := ev.Reservations[toWallet]; exists {
		panic("turnup: the receiving wallet already holds a reservation for this event")
	}

	// ---- mutations ----
	res.OfferedTo = toWallet
}

// RevokeTransferOffer clears a pending transfer offer by the reservation
// holder. This is the holder's way out of an unwanted pending offer; it is
// the exact inverse of OfferTransfer. (Addition to the approved product
// rules, flagged for confirmation in handoff.md.)
func RevokeTransferOffer(cur realm, eventID uint64) {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	ev := mustGetEvent(eventID)

	// ---- guards ----
	res, ok := ev.Reservations[caller]
	if !ok {
		panic("turnup: the caller holds no reservation for this event")
	}
	if res.OfferedTo == "" {
		panic("turnup: there is no pending transfer offer")
	}

	// ---- mutations ----
	res.OfferedTo = ""
}

// AcceptTransfer completes a transfer: the calling wallet must be the
// receiver of a pending offer. Ownership moves from the original holder to
// the receiver:
//
//   - the original wallet loses all rights to the reservation
//   - the receiver inherits the reservation and its existing deposit
//     liability; no additional deposit is paid
//   - the receiver becomes eligible for check-in, refund and compensation
//
// The reservation must still be active (the offer is void if the original
// holder checked in in the meantime), the event must be open, and the
// cancellation cutoff must not have passed. If two holders simultaneously
// offered to the same wallet, acceptance is rejected as ambiguous; either
// holder can revoke their offer to resolve it.
func AcceptTransfer(cur realm, eventID uint64) {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	now := nowSec()
	ev := mustGetEvent(eventID)

	// ---- guards ----
	if ev.Status != StatusOpen {
		panic("turnup: transfers require an open event")
	}
	if now > ev.ReservationCutoff {
		panic("turnup: the cancellation cutoff has passed; transfers are closed")
	}
	var holder address
	var res *Reservation
	for _, h := range ev.HolderOrder {
		r := ev.Reservations[h]
		if r != nil && r.Status == ResActive && r.OfferedTo == caller {
			if res != nil {
				panic("turnup: multiple pending offers to this wallet; ask a holder to revoke one")
			}
			holder = h
			res = r
		}
	}
	if res == nil {
		panic("turnup: no pending transfer offer to this wallet")
	}
	if _, exists := ev.Reservations[caller]; exists {
		panic("turnup: the accepting wallet already holds a reservation for this event")
	}

	// ---- mutations ----
	delete(ev.Reservations, holder)
	res.Holder = caller
	res.OfferedTo = ""
	res.CreatedAt = res.CreatedAt // deposit liability preserved; reservation untouched otherwise
	ev.Reservations[caller] = res
	for i, h := range ev.HolderOrder {
		if h == holder {
			ev.HolderOrder[i] = caller // receiver takes the holder's position
			break
		}
	}
}
