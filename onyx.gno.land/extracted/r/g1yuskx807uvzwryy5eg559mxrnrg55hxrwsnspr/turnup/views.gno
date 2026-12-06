package turnup

import (
	"strconv"
	"strings"
)

// The view functions below return only scalars, fresh slices and fresh value
// structs (EventViewData, ReservationViewData); they never expose internal
// maps, pointers or the Reservation/Event structs themselves, so callers
// cannot mutate realm state through a view.

// AllEventIDs returns the IDs of every existing event in ascending order.
// Events are never deleted, so the order is also creation order. It returns
// an empty (non-nil) slice when no events exist. Read-only: realm state is
// never modified.
func AllEventIDs() []uint64 {
	return eventsMapOrderedIDs()
}

// EventView returns the display-safe snapshot of one event (EventViewData):
// identity, descriptive fields, the locked financial and schedule parameters,
// lifecycle state and the current reservation/attendee counts — everything a
// frontend needs to render an event page and its reservation availability.
// It exposes no check-in secret, no transfer-offer state, no holder or
// attendee addresses and no mutable reference into realm state.
//
// Unknown event IDs return the zero value (ID == 0), mirroring the
// zero-value convention of the other read views (EventStatus, EventOutcome,
// GetEventQR); event IDs start at 1, so the zero ID is unambiguous.
func EventView(eventID uint64) EventViewData {
	ev, ok := events[eventID]
	if !ok {
		return EventViewData{}
	}
	return EventViewData{
		ID:                ev.ID,
		Name:              ev.Name,
		Description:       ev.Description,
		EventTime:         ev.EventTime,
		Location:          ev.Location,
		OnlineDetails:     ev.OnlineDetails,
		DepositAmount:     ev.DepositAmount,
		Capacity:          ev.Capacity,
		ReservationCutoff: ev.ReservationCutoff,
		CheckInOpen:       ev.CheckInOpen,
		EndTime:           ev.EndTime,
		Policy:            ev.Policy,
		Beneficiary:       ev.Beneficiary,
		BondAmount:        ev.BondAmount,
		Status:            ev.Status,
		Outcome:           ev.Outcome,
		Locked:            ev.Locked,
		ReservedCount:     len(ev.Reservations),
		AttendeesCount:    len(ev.Attendees),
		Organizer:         ev.Organizer,
	}
}

// ReservationView returns the display-safe snapshot of one wallet's
// reservation on one event (ReservationViewData): the reservation state,
// the locked deposit (ugnot exactly as stored, still reported by historical
// states), the pending transfer offer target and the audit timestamps.
// This is the frontend's wallet read; it replaces package-state expression
// reads for reservation details.
//
// Unknown events and wallets that hold no reservation for the event return
// the zero value (State == 0), mirroring the zero-value convention of the
// other read views (EventView, ReservationState, HeldDeposit).
func ReservationView(eventID uint64, wallet address) ReservationViewData {
	ev, ok := events[eventID]
	if !ok {
		return ReservationViewData{}
	}
	res, ok := ev.Reservations[wallet]
	if !ok {
		return ReservationViewData{}
	}
	return ReservationViewData{
		State:         res.Status,
		DepositAmount: res.DepositAmount,
		OfferedTo:     res.OfferedTo,
		CreatedAt:     res.CreatedAt,
		CheckedInAt:   res.CheckedInAt,
	}
}

// EventExists reports whether the event ID is known.
func EventExists(eventID uint64) bool {
	_, ok := events[eventID]
	return ok
}

// EventStatus returns the event lifecycle status, or 0 if the event does
// not exist.
func EventStatus(eventID uint64) uint8 {
	ev, ok := events[eventID]
	if !ok {
		return 0
	}
	return ev.Status
}

// EventOutcome returns the recorded settlement outcome (OutcomeNone until
// the event becomes terminal), or 0 if the event does not exist.
func EventOutcome(eventID uint64) uint8 {
	ev, ok := events[eventID]
	if !ok {
		return 0
	}
	return ev.Outcome
}

// IsFull reports whether the event has no remaining capacity.
func IsFull(eventID uint64) bool {
	ev, ok := events[eventID]
	if !ok {
		return true
	}
	return len(ev.Reservations) >= ev.Capacity
}

// ReservationState returns the state of the wallet's reservation for the
// event (ResActive/ResCheckedIn/ResRefunded/ResForfeited), or 0 when the
// wallet holds no reservation for the event.
func ReservationState(eventID uint64, wallet address) uint8 {
	ev, ok := events[eventID]
	if !ok {
		return 0
	}
	res, ok := ev.Reservations[wallet]
	if !ok {
		return 0
	}
	return res.Status
}

// HeldDeposit returns the outstanding deposit liability attached to the
// wallet's reservation for the event: the deposit while the reservation is
// active, and 0 in every other case (no reservation, checked in, refunded,
// forfeited).
func HeldDeposit(eventID uint64, wallet address) int64 {
	ev, ok := events[eventID]
	if !ok {
		return 0
	}
	res, ok := ev.Reservations[wallet]
	if !ok || res.Status != ResActive {
		return 0
	}
	return res.DepositAmount
}

// TotalOutstandingDeposits returns the sum of active deposit liabilities
// currently held by the realm for the event.
func TotalOutstandingDeposits(eventID uint64) int64 {
	ev, ok := events[eventID]
	if !ok {
		return 0
	}
	total := int64(0)
	for _, res := range ev.Reservations {
		if res.Status == ResActive {
			total += res.DepositAmount
		}
	}
	return total
}

// TotalTrackedLiabilities returns the realm-wide sum of outstanding guest
// deposits plus unreturned organizer bonds, as tracked in realm state.
// This must always equal the realm account's actual ugnot balance; the
// test suite verifies this invariant after every scenario.
func TotalTrackedLiabilities() int64 {
	return totalTrackedLiabilities()
}

// Attendees returns a fresh slice of the wallets that checked in, in
// check-in order.
func Attendees(eventID uint64) []address {
	ev, ok := events[eventID]
	if !ok {
		return []address{}
	}
	out := make([]address, len(ev.Attendees))
	copy(out, ev.Attendees)
	return out
}

// CurrentHolders returns a fresh slice of the wallets currently holding
// reservations (any state), in first-acquisition order.
func CurrentHolders(eventID uint64) []address {
	ev, ok := events[eventID]
	if !ok {
		return []address{}
	}
	out := make([]address, len(ev.HolderOrder))
	copy(out, ev.HolderOrder)
	return out
}

// EventsByOrganizer returns a fresh slice of the event IDs created by the
// organizer, in creation order.
func EventsByOrganizer(organizer address) []uint64 {
	ids, ok := organizerIndex[organizer]
	if !ok {
		return []uint64{}
	}
	out := make([]uint64, len(ids))
	copy(out, ids)
	return out
}

// GetEventQR returns the event-specific QR payload for event check-in:
//
//	turnup://checkin/<eventID>/<secret>
//
// The QR is issued at event creation but only authorizes check-ins while
// the organizer has activated check-in and the event has not ended; the
// contract enforces this regardless of the QR being displayed. Returns an
// empty string for unknown events. Realm state is publicly readable, so
// treat this payload as a shared gate for valid reservation holders, not
// as a private credential (see docs/security.md).
func GetEventQR(eventID uint64) string {
	ev, ok := events[eventID]
	if !ok {
		return ""
	}
	return "turnup://checkin/" + strconv.FormatUint(eventID, 10) + "/" + ev.CheckInSecret
}

// CheckInWindowOpen reports whether the event is currently in its
// check-in window (organizer activation is still required separately).
func CheckInWindowOpen(eventID uint64) bool {
	ev, ok := events[eventID]
	if !ok {
		return false
	}
	now := nowSec()
	return now >= ev.CheckInOpen && now < ev.EndTime
}

// EventSummary returns a compact human-readable summary of the event for
// debugging and the gno.land web UI.
func EventSummary(eventID uint64) string {
	ev, ok := events[eventID]
	if !ok {
		return "event " + strconv.FormatUint(eventID, 10) + ": not found"
	}
	var b strings.Builder
	b.WriteString("event " + strconv.FormatUint(ev.ID, 10) + " " + ev.Name)
	b.WriteString(" | organizer " + ev.Organizer.String())
	b.WriteString(" | deposit " + strconv.FormatInt(ev.DepositAmount, 10) + "ugnot")
	b.WriteString(" | reserved " + strconv.Itoa(len(ev.Reservations)) + "/" + strconv.Itoa(ev.Capacity))
	b.WriteString(" | attendees " + strconv.Itoa(len(ev.Attendees)))
	b.WriteString(" | bond " + strconv.FormatInt(ev.BondAmount, 10) + "ugnot")
	b.WriteString(" | status " + statusName(ev.Status) + "/" + outcomeName(ev.Outcome))
	return b.String()
}

func statusName(s uint8) string {
	switch s {
	case StatusOpen:
		return "OPEN"
	case StatusCheckInActive:
		return "CHECK_IN_ACTIVE"
	case StatusCancelled:
		return "CANCELLED"
	case StatusSettled:
		return "SETTLED"
	default:
		return "UNKNOWN"
	}
}

func outcomeName(o uint8) string {
	switch o {
	case OutcomeCompleted:
		return "COMPLETED"
	case OutcomeOrganizerFailed:
		return "ORGANIZER_FAILED"
	case OutcomeCancelled:
		return "CANCELLED"
	default:
		return "NONE"
	}
}

// Render implements the gno.land web UI convention. It shows the event
// list and a compact per-event view at /<eventID>.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# TurnUp\n\n")
	b.WriteString("Decentralized event reservations with refundable GNOT deposits.\n\n")
	if path == "" || path == "/" {
		if len(events) == 0 {
			b.WriteString("No events yet.\n")
			return b.String()
		}
		b.WriteString("| Event | Status | Reserved | Attendees |\n|---|---|---|---|\n")
		for _, id := range eventsMapOrderedIDs() {
			ev := events[id]
			b.WriteString("| " + strconv.FormatUint(id, 10) + " " + ev.Name +
				" | " + statusName(ev.Status) + " | " +
				strconv.Itoa(len(ev.Reservations)) + "/" + strconv.Itoa(ev.Capacity) + " | " +
				strconv.Itoa(len(ev.Attendees)) + " |\n")
		}
		return b.String()
	}
	trimmed := strings.TrimPrefix(path, "/")
	id, err := strconv.ParseUint(trimmed, 10, 64)
	if err != nil {
		return "404"
	}
	return EventSummary(id)
}
