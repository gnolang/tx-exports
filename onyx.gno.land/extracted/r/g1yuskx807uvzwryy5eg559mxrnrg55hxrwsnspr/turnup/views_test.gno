package turnup

// views_test.gno — read-only view tests: AllEventIDs and EventView.
//
// Same locked patterns as turnup_test.gno (verified against gno v1.8.1):
// testing.Set* calls, the simulated deposit landing and the crossed realm
// call are written INLINE in every test function, and realm state persists
// across test functions — so AllEventIDs assertions are written against a
// captured baseline (strictly ascending, prefix unchanged, new IDs appended)
// instead of absolute ID sets. The no-events (empty) case needs fresh realm
// state and is covered by filetests/views_filetest.gno.

import (
	"strings"
	"testing"

	"chain"
	"chain/banker"
)

// assertStrictlyAscending fails the test unless the IDs ascend without gaps
// in order (AllEventIDs contract: ascending, deterministic, no duplicates).
func assertStrictlyAscending(t *testing.T, ids []uint64) {
	for i := 1; i < len(ids); i++ {
		if ids[i-1] >= ids[i] {
			t.Fatalf("IDs must be strictly ascending: %d before %d", ids[i-1], ids[i])
		}
	}
}

// idsContain reports whether the ID list contains the given event ID.
func idsContain(ids []uint64, id uint64) bool {
	for _, v := range ids {
		if v == id {
			return true
		}
	}
	return false
}

// ---------------------------------------------------------------------------
// AllEventIDs
// ---------------------------------------------------------------------------

func TestAllEventIDsListsNewEventsAscending(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)

	before := AllEventIDs()
	assertStrictlyAscending(t, before)

	now := nowSec()
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	idA := CreateEvent(cross(cur), "IdsA", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	idB := CreateEvent(cross(cur), "IdsB", "desc", now+40, "", "https://meet/ids",
		deposit, 3, now+50, now+60, now+70, PolicyOrganizer, "", "s3cr3t-qrcode")

	after := AllEventIDs()
	assertStrictlyAscending(t, after)
	if len(after) != len(before)+2 {
		t.Fatalf("AllEventIDs grew by %d, want 2", len(after)-len(before))
	}
	for i := 0; i < len(before); i++ {
		if after[i] != before[i] {
			t.Fatal("existing IDs must keep their ascending positions")
		}
	}
	if after[len(after)-2] != idA || after[len(after)-1] != idB {
		t.Fatal("new event IDs must be appended in creation order")
	}
}

func TestAllEventIDsStableAcrossOperations(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	idKeep := CreateEvent(cross(cur), "IdsKeep", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	idCancel := CreateEvent(cross(cur), "IdsCancel", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	idSettle := CreateEvent(cross(cur), "IdsSettle", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	// a reservation on the event that stays open
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	aCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(aCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, aCoins)
	Reserve(cross(cur), idKeep)

	// a cancellation and a settlement remove neither event from the list
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	CancelEvent(cross(cur), idCancel)

	skipTo(80) // past the end time of all three events
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), idSettle)

	ids := AllEventIDs()
	assertStrictlyAscending(t, ids)
	for _, id := range []uint64{idKeep, idCancel, idSettle} {
		if !idsContain(ids, id) {
			t.Fatalf("event %d must remain listed after its lifecycle transitions", id)
		}
		if !EventExists(id) {
			t.Fatalf("event %d must still exist", id)
		}
	}
}

// ---------------------------------------------------------------------------
// ReservationView
// ---------------------------------------------------------------------------

func TestReservationViewLifecycleFields(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "ResView", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	// before any reservation: the zero value
	if v := ReservationView(id, wA); v != (ReservationViewData{}) {
		t.Fatalf("no-reservation view must be the zero value, got %+v", v)
	}

	// wA reserves
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	aCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(aCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, aCoins)
	Reserve(cross(cur), id)

	v := ReservationView(id, wA)
	if v.State != ResActive {
		t.Fatalf("state %d, want %d", v.State, ResActive)
	}
	if v.DepositAmount != deposit {
		t.Fatalf("deposit %d, want %d", v.DepositAmount, deposit)
	}
	if v.CreatedAt != now {
		t.Fatalf("createdAt %d, want %d", v.CreatedAt, now)
	}
	if v.OfferedTo != "" {
		t.Fatalf("no offer pending, got %q", v.OfferedTo.String())
	}
	if v.CheckedInAt != 0 {
		t.Fatalf("checkedInAt must be 0 before check-in, got %d", v.CheckedInAt)
	}

	// wA offers the reservation to wB; the view reports the target
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	OfferTransfer(cross(cur), id, wB)
	if v = ReservationView(id, wA); v.OfferedTo != wB {
		t.Fatalf("offeredTo %q, want %q", v.OfferedTo.String(), wB.String())
	}

	// wA checks in: state flips, the timestamp is recorded, the offer is void
	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)

	checkInAt := nowSec()
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")

	v = ReservationView(id, wA)
	if v.State != ResCheckedIn {
		t.Fatalf("post-check-in state %d, want %d", v.State, ResCheckedIn)
	}
	if v.CheckedInAt != checkInAt {
		t.Fatalf("checkedInAt %d, want %d", v.CheckedInAt, checkInAt)
	}
	if v.OfferedTo != "" {
		t.Fatal("a checked-in reservation must report no pending offer")
	}
	if v.DepositAmount != deposit {
		t.Fatal("the historical deposit must still be reported after check-in")
	}

	// the view remains read-only: identical data across repeated calls
	first := ReservationView(id, wA)
	for i := 0; i < 3; i++ {
		if again := ReservationView(id, wA); again != first {
			t.Fatal("repeated ReservationView calls must return identical data")
		}
	}
}

func TestReservationViewUnknownEventAndHolders(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "ResView Zero", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	// a wallet that never reserved on this event
	if v := ReservationView(id, wA); v.State != 0 || v.DepositAmount != 0 ||
		v.OfferedTo != "" || v.CreatedAt != 0 || v.CheckedInAt != 0 {
		t.Fatalf("wallet without reservation must get the zero view, got %+v", v)
	}

	// an unknown event ID
	if v := ReservationView(999_999_999, wA); v != (ReservationViewData{}) {
		t.Fatalf("unknown event must return the zero view, got %+v", v)
	}

	// consistency with the older per-field views
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	aCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(aCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, aCoins)
	Reserve(cross(cur), id)

	v := ReservationView(id, wA)
	if v.State != ReservationState(id, wA) {
		t.Fatal("ReservationView must agree with ReservationState")
	}
	if v.DepositAmount != HeldDeposit(id, wA) {
		t.Fatal("ReservationView must agree with HeldDeposit while active")
	}
}

// ---------------------------------------------------------------------------
// EventView
// ---------------------------------------------------------------------------

func TestEventViewDisplayFields(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	now := nowSec()

	bondCoins := chain.Coins{{"ugnot", bondAmt}}
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(bondCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wOrg, realmAddr, bondCoins)
	id := CreateEvent(cross(cur), "View Fields", "full description", now+40,
		"Lagos", "https://meet/view", deposit, 4, now+50, now+60, now+75,
		PolicyBeneficiary, wBen, "s3cr3t-qrcode")

	v := EventView(id)
	if v.ID != id {
		t.Fatalf("ID %d, want %d", v.ID, id)
	}
	if v.Name != "View Fields" || v.Description != "full description" {
		t.Fatal("name/description mismatch")
	}
	if v.EventTime != now+40 {
		t.Fatal("event time mismatch")
	}
	if v.Location != "Lagos" || v.OnlineDetails != "https://meet/view" {
		t.Fatal("location/online details mismatch")
	}
	if v.Organizer != wOrg {
		t.Fatal("organizer mismatch")
	}
	if v.DepositAmount != deposit || v.BondAmount != bondAmt {
		t.Fatal("deposit/bond mismatch")
	}
	if v.Capacity != 4 {
		t.Fatal("capacity mismatch")
	}
	if v.ReservationCutoff != now+50 || v.CheckInOpen != now+60 || v.EndTime != now+75 {
		t.Fatal("schedule mismatch")
	}
	if v.Policy != PolicyBeneficiary || v.Beneficiary != wBen {
		t.Fatal("policy/beneficiary mismatch")
	}
	if v.Status != StatusOpen || v.Outcome != OutcomeNone || v.Locked {
		t.Fatal("initial lifecycle mismatch")
	}
	if v.ReservedCount != 0 || v.AttendeesCount != 0 {
		t.Fatal("initial counts must be zero")
	}
}

func TestEventViewLifecycleCounts(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "View Journey", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	for _, w := range []address{wA, wB} {
		testing.SetOriginCaller(w)
		testing.SetRealm(testing.NewUserRealm(w))
		coins := chain.Coins{{"ugnot", deposit}}
		testing.SetOriginSend(coins)
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(w, realmAddr, coins)
		Reserve(cross(cur), id)
	}

	v := EventView(id)
	if v.Status != StatusOpen || v.Outcome != OutcomeNone {
		t.Fatal("post-reservation status mismatch")
	}
	if !v.Locked {
		t.Fatal("first reservation must lock the event")
	}
	if v.ReservedCount != 2 || v.AttendeesCount != 0 {
		t.Fatalf("post-reservation counts %d/%d, want 2/0", v.ReservedCount, v.AttendeesCount)
	}

	skipTo(60) // the check-in window opens
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")

	v = EventView(id)
	if v.Status != StatusCheckInActive {
		t.Fatal("post-activation status mismatch")
	}
	if v.ReservedCount != 2 || v.AttendeesCount != 1 {
		t.Fatalf("post-check-in counts %d/%d, want 2/1", v.ReservedCount, v.AttendeesCount)
	}

	skipTo(20)                  // past the end time
	testing.SetOriginCaller(wB) // settlement is permissionless
	testing.SetRealm(testing.NewUserRealm(wB))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), id)

	v = EventView(id)
	if v.Status != StatusSettled || v.Outcome != OutcomeCompleted {
		t.Fatalf("post-settlement lifecycle %d/%d, want %d/%d",
			v.Status, v.Outcome, StatusSettled, OutcomeCompleted)
	}
	if v.ReservedCount != 2 || v.AttendeesCount != 1 || !v.Locked {
		t.Fatal("post-settlement counts mismatch")
	}
}

func TestEventViewUnknownEventID(cur realm, t *testing.T) {
	missing := uint64(999_999_999)
	if EventExists(missing) {
		t.Fatal("precondition: the ID must not exist")
	}
	v := EventView(missing)
	if v.ID != 0 || v.Name != "" || v.Status != 0 ||
		v.ReservedCount != 0 || v.AttendeesCount != 0 || v.Organizer != "" {
		t.Fatal("unknown event ID must return the zero view value")
	}
}

func TestEventViewExposesNoCheckInSecret(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	now := nowSec()
	secret := "vZ8q-un1que-s3cr3t-token"

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "Secret Guard", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", secret)

	if !strings.Contains(GetEventQR(id), secret) {
		t.Fatal("precondition: the QR payload must contain the secret")
	}

	v := EventView(id)
	for _, field := range []string{
		v.Name, v.Description, v.Location, v.OnlineDetails,
		v.Organizer.String(), v.Beneficiary.String(),
	} {
		if strings.Contains(field, secret) {
			t.Fatal("EventView must not expose the check-in secret")
		}
	}
}

func TestEventViewsDoNotChangeState(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "View ReadOnly", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	aCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(aCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, aCoins)
	Reserve(cross(cur), id)

	before := acctNow()
	idsBefore := AllEventIDs()
	first := EventView(id)
	if first.ReservedCount != 1 || first.Status != StatusOpen || !first.Locked {
		t.Fatal("precondition: the view must reflect the reservation")
	}

	// repeated reads return identical data and move no funds
	for i := 0; i < 3; i++ {
		if again := EventView(id); again != first {
			t.Fatal("repeated EventView calls must return identical data")
		}
	}
	idsAfter := AllEventIDs()
	if len(idsAfter) != len(idsBefore) {
		t.Fatal("AllEventIDs must not change state")
	}
	for i := range idsBefore {
		if idsBefore[i] != idsAfter[i] {
			t.Fatal("AllEventIDs must not change state")
		}
	}
	expectAcctEq(t, before, "read-only views moved no funds")
}
