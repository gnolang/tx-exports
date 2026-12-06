package turnup

import (
	"chain/runtime"
)

// CheckIn records attendance for the caller and refunds the caller's
// deposit immediately, in the same transaction.
//
// The application obtains the shared event QR authorization (event ID plus
// secret), the guest connects their wallet, and the wallet calls this
// function. The QR alone proves nothing: the contract independently
// verifies that
//
//   - the organizer has activated check-in (the QR is live),
//   - the block time is within [CheckInOpen, EndTime), regardless of any
//     frontend behaviour,
//   - the provided secret matches the current shared secret,
//   - the caller owns an active reservation (a reservationless wallet can
//     never check in),
//   - the reservation has not already been checked in.
//
// The same mechanism works for physical events and online meetings; the QR
// is simply displayed at the venue or in the online meeting room.
func CheckIn(cur realm, eventID uint64, secret string) {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	now := nowSec()
	ev := mustGetEvent(eventID)

	// ---- guards ----
	if ev.Status != StatusCheckInActive {
		panic("turnup: check-in is not active for this event")
	}
	if now >= ev.EndTime {
		panic("turnup: the event has ended; check-in is closed")
	}
	if secret == "" || secret != ev.CheckInSecret {
		panic("turnup: invalid check-in authorization")
	}
	res, ok := ev.Reservations[caller]
	if !ok {
		panic("turnup: the caller holds no reservation for this event")
	}
	if res.Status != ResActive {
		panic("turnup: the reservation is not active (already checked in, refunded or forfeited)")
	}

	// ---- mutations and payout ----
	res.Status = ResCheckedIn
	res.CheckedInAt = now
	res.OfferedTo = "" // a pending offer is void once checked in
	ev.Attendees = append(ev.Attendees, caller)
	sendUGNOT(cur, caller, res.DepositAmount)
}
