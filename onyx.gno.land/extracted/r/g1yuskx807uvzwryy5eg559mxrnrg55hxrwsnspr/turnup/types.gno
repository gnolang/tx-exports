// Package turnup implements TurnUp, a decentralized event reservation and
// attendance system native to gno.land.
//
// Organizers create events with refundable GNOT deposits. Guests reserve
// spots by depositing ugnot into this realm. Checked-in guests get their
// deposits refunded automatically; no-show deposits are forfeited and
// distributed according to the organizer's chosen policy. See
// docs/financial-rules.md and docs/lifecycle.md for the complete rule set.
package turnup

import "strings"

// No-show deposit distribution policies. Selected at event creation and
// immutable once the first reservation is made.
const (
	// PolicyAttendees distributes forfeited deposits equally among the
	// wallets that successfully checked in.
	PolicyAttendees uint8 = 1
	// PolicyOrganizer sends forfeited deposits to the organizer.
	PolicyOrganizer uint8 = 2
	// PolicyBeneficiary sends forfeited deposits to a designated wallet.
	PolicyBeneficiary uint8 = 3
)

// Event lifecycle statuses (persisted; see docs/lifecycle.md).
//
// The statuses FULL, COMPLETED and ORGANIZER_FAILED from the product
// specification are derived conditions: FULL is len(Reservations) ==
// Capacity; COMPLETED and ORGANIZER_FAILED are recorded in Outcome when the
// event settles. StatusCancelled and StatusSettled are terminal states under
// which no funds can move anymore.
const (
	// StatusOpen: created and accepting reservations (until capacity or the
	// reservation cutoff). This folds the specification's CREATED and
	// OPEN_FOR_RESERVATIONS states: every created event is immediately open.
	StatusOpen uint8 = 1
	// StatusCheckInActive: the organizer activated check-in; the shared
	// check-in QR is live until the event ends.
	StatusCheckInActive uint8 = 2
	// StatusCancelled: the organizer cancelled; all outstanding deposits
	// were refunded and the bond was distributed in the same transaction.
	StatusCancelled uint8 = 3
	// StatusSettled: the event ended and was settled; all payouts are done.
	StatusSettled uint8 = 4
)

// Settlement outcomes, recorded when the event reaches a terminal state.
// OutcomeCompleted with zero attendees is the zero-attendance protection;
// it is distinct from OutcomeOrganizerFailed.
const (
	OutcomeNone            uint8 = 0
	OutcomeCompleted       uint8 = 1 // check-in was activated before the end
	OutcomeOrganizerFailed uint8 = 2 // check-in was never activated before the end
	OutcomeCancelled       uint8 = 3 // the organizer cancelled the event
)

// Reservation states.
const (
	// ResActive: deposit held; holder may check in or transfer.
	ResActive uint8 = 1
	// ResCheckedIn: holder attended; deposit was refunded at check-in.
	ResCheckedIn uint8 = 2
	// ResRefunded: deposit returned (cancellation, organizer failure, or the
	// zero-attendance override).
	ResRefunded uint8 = 3
	// ResForfeited: holder did not attend; deposit was distributed
	// according to the event policy at settlement.
	ResForfeited uint8 = 4
)

// ugnotDenom is the denomination of the native GNOT token as used by the
// gno.land bank: 1 GNOT == 1000000 ugnot.
const ugnotDenom = "ugnot"

// checkInSecretMinLen is the minimum length of the organizer-chosen shared
// QR check-in secret.
const checkInSecretMinLen = 8

// Reservation is one wallet's spot in one event. Exactly one deposit
// liability of Reservation.DepositAmount ugnot is attached to it while
// Status is ResActive.
type Reservation struct {
	// Holder is the current owner of the reservation. Transfers move
	// ownership; a reservation never has two simultaneous holders.
	Holder address
	// DepositAmount is the locked deposit in ugnot. It never changes for
	// the lifetime of the reservation.
	DepositAmount int64
	// Status is one of ResActive, ResCheckedIn, ResRefunded, ResForfeited.
	Status uint8
	// OfferedTo is the wallet the holder offered the reservation to, or
	// the empty address when there is no pending offer.
	OfferedTo address
	// CreatedAt is the unix second at which the reservation was made.
	CreatedAt int64
	// CheckedInAt is the unix second at which the holder checked in.
	CheckedInAt int64
}

// Event is one TurnUp event and all of its accounting state.
type Event struct {
	ID        uint64
	Organizer address

	// Descriptive fields. Editable via UpdateEventDetails until the event
	// is settled or cancelled; they never affect financial commitments.
	Name          string
	Description   string
	EventTime     int64 // unix seconds; display/informational start time
	Location      string
	OnlineDetails string

	// Financial and schedule fields. Locked (become immutable) as soon as
	// the first reservation is made (Locked == true).
	DepositAmount     int64   // ugnot each guest must deposit
	Capacity          int     // maximum number of wallets holding reservations
	ReservationCutoff int64   // unix seconds; last moment to reserve or accept transfers
	CheckInOpen       int64   // unix seconds; earliest time check-in may be activated
	EndTime           int64   // unix seconds; also closes check-in and enables settlement
	Policy            uint8   // one of PolicyAttendees / PolicyOrganizer / PolicyBeneficiary
	Beneficiary       address // only set for PolicyBeneficiary
	BondAmount        int64   // optional organizer bond in ugnot; 0 means none

	// Lifecycle.
	Status  uint8
	Outcome uint8
	Locked  bool // true once the first reservation is made

	// CheckInSecret is the organizer-chosen shared QR secret. It is part
	// of the event QR from creation, but only authorizes check-ins while
	// Status == StatusCheckInActive. Rotating it revokes the old QR.
	CheckInSecret string

	// Accounting.
	Reservations map[address]*Reservation
	// HolderOrder lists the wallets currently holding reservations in
	// first-acquisition order. On transfer the receiver replaces the
	// original holder in place. Used as the deterministic order for bond
	// distribution and rounding remainders. Never iterated as a map.
	HolderOrder []address
	// Attendees lists wallets that checked in, in check-in order. Used as
	// the deterministic order for attendee distributions.
	Attendees []address
}

// EventViewData is the public, display-safe snapshot of one event returned
// by EventView (see views.gno). It carries exactly the existing Event fields
// a frontend needs to render an event page, as plain values: it never holds
// the check-in secret, transfer-offer state, holder/attendee lists or any
// map, slice or pointer into realm state, and monetary amounts stay in ugnot
// exactly as stored (1 GNOT = 1000000 ugnot; unit conversion is a frontend
// display concern, never a contract calculation).
//
// The field order is part of the read API: vm/qeval JSON encodes struct
// fields positionally (without names), and this order matches the frontend's
// positional read contract (web/src/lib/gno/views.ts) so EventView can
// replace its documented state-expression fallbacks without remapping.
type EventViewData struct {
	// ID identifies the event; the zero value (ID == 0) is returned for
	// unknown event IDs, since real IDs start at 1.
	ID uint64

	// Descriptive fields (editable by the organizer until settlement).
	Name          string
	Description   string
	EventTime     int64 // unix seconds; display/informational start time
	Location      string
	OnlineDetails string

	// Financial and schedule fields (locked after the first reservation).
	DepositAmount     int64   // ugnot each guest must deposit
	Capacity          int     // maximum number of reservation holders
	ReservationCutoff int64   // unix seconds; last moment to reserve or accept transfers
	CheckInOpen       int64   // unix seconds; earliest time check-in may be activated
	EndTime           int64   // unix seconds; also closes check-in and enables settlement
	Policy            uint8   // one of PolicyAttendees / PolicyOrganizer / PolicyBeneficiary
	Beneficiary       address // only set for PolicyBeneficiary
	BondAmount        int64   // optional organizer bond in ugnot; 0 means none

	// Lifecycle (see docs/lifecycle.md).
	Status  uint8
	Outcome uint8
	Locked  bool // true once the first reservation is made

	// Derived counts; no holder or attendee addresses are exposed.
	ReservedCount  int // reservations in any state (the availability basis, like IsFull)
	AttendeesCount int // wallets that checked in

	// Organizer is the event creator's gno.land address.
	Organizer address
}

// ReservationViewData is the display-safe snapshot of one wallet's
// reservation on one event, returned by ReservationView (see views.gno).
// It carries the reservation's state, its locked deposit (ugnot exactly as
// stored — the historical amount, still reported after check-in, refund or
// forfeiture), the pending transfer offer target and the audit timestamps,
// as plain values.
//
// The zero value (State == 0, the no-reservation sentinel) is returned for
// unknown events and for wallets that hold no reservation for the event;
// real reservation states start at ResActive == 1.
//
// The field order is part of the read API, mirroring the frontend's
// positional read contract (web/src/lib/gno/views.ts) like EventViewData.
type ReservationViewData struct {
	// State is one of ResActive, ResCheckedIn, ResRefunded, ResForfeited;
	// 0 when there is no reservation for this wallet on this event.
	State uint8
	// DepositAmount is the reservation's locked deposit in ugnot, exactly
	// as stored at reservation time. It never changes and is still
	// reported by historical states (checked in, refunded, forfeited) so
	// the frontend can display what the reservation had been worth; 0 when
	// there is no reservation.
	DepositAmount int64
	// OfferedTo is the wallet the current holder offered the reservation
	// to, or the empty address when there is no pending transfer offer.
	OfferedTo address
	// CreatedAt is the unix second at which the reservation was made.
	CreatedAt int64
	// CheckedInAt is the unix second at which the holder checked in;
	// 0 when the reservation has not been checked in.
	CheckedInAt int64
}

// validAddress performs an on-chain format check for gno.land account
// addresses: "g1" followed by 38 lowercase bech32 characters (40 chars
// total). Full bech32 checksum validation is not available to realms; this
// is documented as a limitation in docs/security.md.
func validAddress(a address) bool {
	s := string(a)
	if len(s) != 40 || !strings.HasPrefix(s, "g1") {
		return false
	}
	for i := 2; i < len(s); i++ {
		c := s[i]
		if (c < 'a' || c > 'z') && (c < '0' || c > '9') {
			return false
		}
	}
	return true
}

// activeHoldersInOrder returns the wallets holding ResActive reservations,
// in HolderOrder. This is the set of wallets with an outstanding deposit
// liability, and the compensation set for bond distribution.
func (ev *Event) activeHoldersInOrder() []address {
	out := []address{}
	for _, h := range ev.HolderOrder {
		res := ev.Reservations[h]
		if res != nil && res.Status == ResActive {
			out = append(out, h)
		}
	}
	return out
}
