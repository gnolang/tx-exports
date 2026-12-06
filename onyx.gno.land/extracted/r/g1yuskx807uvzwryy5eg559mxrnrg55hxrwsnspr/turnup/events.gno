package turnup

import (
	"strconv"
	"strings"

	"chain/runtime"
)

// CreateEvent creates a new event. The organizer becomes the caller of this
// transaction. The optional organizer bond is the ugnot attached to this
// call (attach nothing for a zero bond).
//
// checkInSecret is the organizer-chosen shared QR check-in secret. It is
// part of the event QR data from creation (see GetEventQR), but the event
// does not accept check-ins until the organizer activates check-in, and
// only within [CheckInOpen, EndTime). It should be generated with high
// entropy off-chain; realm state is publicly readable, so treat it as a
// shared gate for valid reservation holders, not as a private credential.
//
// Time parameters are unix seconds. Validation requires:
//   - non-empty name; location or online details present
//   - depositAmount > 0 ugnot, capacity >= 1
//   - now < ReservationCutoff <= CheckInOpen < EndTime
//   - 0 < EventTime <= EndTime
//   - policy valid; beneficiary (a valid address) iff PolicyBeneficiary
//   - len(checkInSecret) >= 8
func CreateEvent(cur realm, name string, description string, eventTime int64,
	location string, onlineDetails string, depositAmount int64, capacity int,
	reservationCutoff int64, checkInOpen int64, endTime int64, policy uint8,
	beneficiary address, checkInSecret string) uint64 {

	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	now := nowSec()

	// ---- guards: every check happens before any state mutation ----
	if strings.TrimSpace(name) == "" {
		panic("turnup: event name must not be empty")
	}
	if location == "" && onlineDetails == "" {
		panic("turnup: a physical location or online meeting details are required")
	}
	if depositAmount <= 0 {
		panic("turnup: deposit must be a positive ugnot amount")
	}
	if capacity < 1 {
		panic("turnup: capacity must be at least 1")
	}
	if eventTime <= 0 || eventTime > endTime {
		panic("turnup: event time must be positive and not after the end time")
	}
	if checkInOpen <= 0 || endTime <= checkInOpen {
		panic("turnup: the check-in window must open before it closes at the end time")
	}
	if reservationCutoff <= now {
		panic("turnup: the reservation cutoff must be in the future")
	}
	if reservationCutoff > checkInOpen {
		panic("turnup: the reservation cutoff must not be after the check-in opening time")
	}
	if endTime <= now {
		panic("turnup: the end time must be in the future")
	}
	switch policy {
	case PolicyAttendees, PolicyOrganizer:
		if beneficiary != "" {
			panic("turnup: a beneficiary may only be set for the beneficiary policy")
		}
	case PolicyBeneficiary:
		if !validAddress(beneficiary) {
			panic("turnup: the beneficiary policy requires a valid beneficiary address")
		}
	default:
		panic("turnup: unknown no-show distribution policy")
	}
	if len(checkInSecret) < checkInSecretMinLen {
		panic("turnup: the check-in secret must be at least 8 characters")
	}
	if int64(capacity) > (1<<62)/depositAmount {
		panic("turnup: capacity times deposit amount overflows")
	}

	// The bond is whatever ugnot is attached to this call (0 if none).
	bond := attachedUGNOT()

	// ---- mutations ----
	ev := &Event{
		ID:                nextEventID,
		Organizer:         caller,
		Name:              name,
		Description:       description,
		EventTime:         eventTime,
		Location:          location,
		OnlineDetails:     onlineDetails,
		DepositAmount:     depositAmount,
		Capacity:          capacity,
		ReservationCutoff: reservationCutoff,
		CheckInOpen:       checkInOpen,
		EndTime:           endTime,
		Policy:            policy,
		Beneficiary:       beneficiary,
		BondAmount:        bond,
		Status:            StatusOpen,
		Outcome:           OutcomeNone,
		Locked:            false,
		CheckInSecret:     checkInSecret,
		Reservations:      map[address]*Reservation{},
		HolderOrder:       []address{},
		Attendees:         []address{},
	}
	events[ev.ID] = ev
	organizerIndex[caller] = append(organizerIndex[caller], ev.ID)
	nextEventID++
	return ev.ID
}

// UpdateEventDetails edits purely descriptive event information. This is
// allowed at any time before the event is settled or cancelled because
// these fields cannot affect financial commitments. All financial and
// schedule fields are immutable by construction once the first reservation
// is made (there is no API that can change them).
func UpdateEventDetails(cur realm, eventID uint64, name string, description string,
	location string, onlineDetails string, eventTime int64) {

	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	ev := mustGetEvent(eventID)

	// ---- guards ----
	if ev.Organizer != caller {
		panic("turnup: only the organizer can update event details")
	}
	if ev.Status == StatusCancelled || ev.Status == StatusSettled {
		panic("turnup: a terminal event cannot be updated")
	}
	if strings.TrimSpace(name) == "" {
		panic("turnup: event name must not be empty")
	}
	if location == "" && onlineDetails == "" {
		panic("turnup: a physical location or online meeting details are required")
	}
	if eventTime <= 0 || eventTime > ev.EndTime {
		panic("turnup: event time must be positive and not after the end time")
	}

	// ---- mutations ----
	ev.Name = name
	ev.Description = description
	ev.Location = location
	ev.OnlineDetails = onlineDetails
	ev.EventTime = eventTime
}

// ActivateCheckIn turns on the event's shared check-in QR. Only the
// organizer may call it, only while the event is open (not cancelled or
// already active), and only within the check-in window.
func ActivateCheckIn(cur realm, eventID uint64) {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	now := nowSec()
	ev := mustGetEvent(eventID)

	// ---- guards ----
	if ev.Organizer != caller {
		panic("turnup: only the organizer can activate check-in")
	}
	if ev.Status != StatusOpen {
		panic("turnup: check-in cannot be activated from the current event state")
	}
	if now < ev.CheckInOpen {
		panic("turnup: the check-in opening time has not been reached")
	}
	if now >= ev.EndTime {
		panic("turnup: the event has already ended")
	}

	// ---- mutations ----
	ev.Status = StatusCheckInActive
}

// RotateCheckInSecret revokes the current shared QR secret and replaces it
// with a new one. Useful when a QR photo circulates too widely. Only the
// organizer may rotate, only while check-in is active and the event has not
// ended. The old QR stops working immediately.
func RotateCheckInSecret(cur realm, eventID uint64, newSecret string) {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	now := nowSec()
	ev := mustGetEvent(eventID)

	// ---- guards ----
	if ev.Organizer != caller {
		panic("turnup: only the organizer can rotate the check-in secret")
	}
	if ev.Status != StatusCheckInActive {
		panic("turnup: the check-in secret can only be rotated while check-in is active")
	}
	if now >= ev.EndTime {
		panic("turnup: the event has already ended")
	}
	if len(newSecret) < checkInSecretMinLen {
		panic("turnup: the check-in secret must be at least 8 characters")
	}

	// ---- mutations ----
	ev.CheckInSecret = newSecret
}

// CancelEvent cancels the event and settles every payout in the same
// transaction:
//
//   - Every wallet holding an active (not checked-in) reservation is
//     refunded its deposit.
//   - The organizer bond is distributed equally among those wallets, with
//     indivisible remainder ugnot going one-by-one to the earliest
//     reservation holders in HolderOrder. With no active reservation
//     holders, the bond returns to the organizer.
//   - Previously checked-in guests keep the deposits they were already
//     refunded at check-in and receive no further payout (their
//     reservations are consumed, so they hold nothing outstanding).
//   - Pending transfer offers are void because their reservations are
//     refunded; accept is impossible afterwards.
//
// An organizer can therefore never cancel an event and keep guest deposits.
func CancelEvent(cur realm, eventID uint64) {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	now := nowSec()
	ev := mustGetEvent(eventID)

	// ---- guards ----
	if ev.Organizer != caller {
		panic("turnup: only the organizer can cancel the event")
	}
	if ev.Status != StatusOpen && ev.Status != StatusCheckInActive {
		panic("turnup: the event cannot be cancelled from its current state")
	}
	if now >= ev.EndTime {
		panic("turnup: the event has already ended; settle it instead")
	}

	// ---- mutations and payouts ----
	recipients := ev.activeHoldersInOrder()
	for _, holder := range recipients {
		res := ev.Reservations[holder]
		res.OfferedTo = ""
		res.Status = ResRefunded
		sendUGNOT(cur, holder, res.DepositAmount)
	}
	distributeBond(cur, ev, recipients)

	ev.Status = StatusCancelled
	ev.Outcome = OutcomeCancelled
	ev.CheckInSecret = ""
}

// distributeBond pays out the organizer bond. With recipients it is split
// equally; the indivisible remainder ugnot goes one-by-one to the earliest
// recipients in order. Without recipients it returns to the organizer.
func distributeBond(cur realm, ev *Event, recipients []address) {
	if ev.BondAmount <= 0 {
		return
	}
	if len(recipients) == 0 {
		sendUGNOT(cur, ev.Organizer, ev.BondAmount)
		return
	}
	per := ev.BondAmount / int64(len(recipients))
	rem := ev.BondAmount % int64(len(recipients))
	for i, r := range recipients {
		amt := per
		if int64(i) < rem {
			amt++
		}
		sendUGNOT(cur, r, amt)
	}
}

// eventQRPrefix builds the non-secret prefix of the event QR payload.
func eventQRPrefix(eventID uint64) string {
	return "turnup://event/" + strconv.FormatUint(eventID, 10)
}
