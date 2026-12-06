package turnup

import (
	"chain/runtime"
)

// Settle finalizes an ended event. Anyone may call it once EndTime has
// passed; settlement is permissionless so no organizer can hold guest funds
// hostage. It is rejected for events that are already settled or cancelled
// (no double payout is possible).
//
// Two distinct outcomes, recorded in Outcome:
//
// Organizer failure (check-in never activated): every active reservation is
// refunded its deposit, and the bond is distributed equally among current
// reservation holders (remainder ugnot to the earliest holders; with no
// holders, back to the organizer).
//
// Completed (check-in was activated):
//   - Zero attendance (nobody checked in before the end): all active
//     deposits are refunded, the no-show policy is overridden, and the bond
//     returns to the organizer.
//   - Otherwise: active reservations are no-shows. Their deposits are
//     forfeited and distributed according to the immutable policy:
//     PolicyAttendees (equal split among checked-in wallets, remainder
//     ugnot to the earliest attendees in check-in order),
//     PolicyOrganizer, or PolicyBeneficiary. The bond returns to the
//     organizer.
func Settle(cur realm, eventID uint64) {
	runtime.AssertOriginCall()
	now := nowSec()
	ev := mustGetEvent(eventID)

	// ---- guards ----
	if now < ev.EndTime {
		panic("turnup: the event has not ended yet")
	}
	switch ev.Status {
	case StatusOpen, StatusCheckInActive:
		// settleable
	case StatusCancelled, StatusSettled:
		panic("turnup: the event is already settled; funds cannot move again")
	default:
		panic("turnup: the event cannot be settled from its current state")
	}

	// ---- mutations and payouts ----
	switch ev.Status {
	case StatusOpen:
		// The organizer failed to activate check-in before the end.
		ev.Outcome = OutcomeOrganizerFailed
		recipients := ev.activeHoldersInOrder()
		refundOutstanding(cur, ev, recipients)
		distributeBond(cur, ev, recipients)

	case StatusCheckInActive:
		ev.Outcome = OutcomeCompleted
		outstanding := ev.activeHoldersInOrder()
		if len(ev.Attendees) == 0 {
			// Zero-attendance protection: refund all deposits, override the
			// no-show policy, return the bond to the organizer.
			refundOutstanding(cur, ev, outstanding)
			sendUGNOT(cur, ev.Organizer, ev.BondAmount)
		} else {
			forfeited := int64(0)
			for _, h := range outstanding {
				res := ev.Reservations[h]
				res.Status = ResForfeited
				res.OfferedTo = ""
				// Sum cannot overflow: capacity * deposit < 2^62 was
				// enforced at creation.
				forfeited += res.DepositAmount
			}
			distributeForfeits(cur, ev, forfeited)
			sendUGNOT(cur, ev.Organizer, ev.BondAmount)
		}
	}

	ev.Status = StatusSettled
	ev.CheckInSecret = ""
}

// refundOutstanding refunds the deposit of each listed reservation and
// voids any pending transfer offers on them.
func refundOutstanding(cur realm, ev *Event, holders []address) {
	for _, h := range holders {
		res := ev.Reservations[h]
		res.OfferedTo = ""
		res.Status = ResRefunded
		sendUGNOT(cur, h, res.DepositAmount)
	}
}

// distributeForfeits pays the forfeited no-show deposits according to the
// event's immutable policy. For PolicyAttendees the split is equal, with
// the indivisible remainder ugnot going one-by-one to the earliest
// attendees in check-in order; no ugnot is ever lost to rounding.
func distributeForfeits(cur realm, ev *Event, forfeited int64) {
	if forfeited <= 0 {
		return
	}
	switch ev.Policy {
	case PolicyAttendees:
		n := int64(len(ev.Attendees))
		per := forfeited / n
		rem := forfeited % n
		for i, a := range ev.Attendees {
			amt := per
			if int64(i) < rem {
				amt++
			}
			sendUGNOT(cur, a, amt)
		}
	case PolicyOrganizer:
		sendUGNOT(cur, ev.Organizer, forfeited)
	case PolicyBeneficiary:
		sendUGNOT(cur, ev.Beneficiary, forfeited)
	}
}
