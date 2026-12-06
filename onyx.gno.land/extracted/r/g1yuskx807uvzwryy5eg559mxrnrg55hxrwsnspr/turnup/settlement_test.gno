package turnup

// settlement_test.gno — check-in, transfers, no-show distribution, bonds,
// cancellation and settlement tests.
//
// Same locked patterns as turnup_test.gno (verified against gno v1.8.1):
//   - testing.Set* calls, the simulated deposit landing and the crossed
//     realm call are written INLINE in every test function; helpers must
//     not call testing.Set* nor take realm parameters.
//   - Per-test balance deltas: the mocked bank resets between test
//     functions while realm state persists.
//   - mustPanic closures that capture the test frame's cur are safe.
//   - Event timeline used throughout: created at T0 with
//     reservationCutoff=T0+50, checkInOpen=T0+60, EndTime=T0+70;
//     skipTo(60) reaches the check-in window, skipTo(80) passes the end.

import (
	"testing"

	"chain"
	"chain/banker"
)

// ---------------------------------------------------------------------------
// check-in
// ---------------------------------------------------------------------------

func TestActivateCheckInGuards(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	// wOrg creates the event
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "ActGuards", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	// non-organizer cannot activate
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { ActivateCheckIn(cross(cur), id) })

	// too early: the check-in opening time has not been reached
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { ActivateCheckIn(cross(cur), id) })

	// after the event ended, activation is impossible
	skipTo(80)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { ActivateCheckIn(cross(cur), id) })

	// a cancelled event cannot activate check-in
	now = nowSec()
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id2 := CreateEvent(cross(cur), "ActCancelled", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	CancelEvent(cross(cur), id2)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { ActivateCheckIn(cross(cur), id2) })

	// double activation is rejected
	now = nowSec()
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id3 := CreateEvent(cross(cur), "ActDouble", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")
	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id3)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { ActivateCheckIn(cross(cur), id3) })
	if EventStatus(id3) != StatusCheckInActive {
		t.Fatal("event should remain in check-in active state")
	}
}

func TestCheckInSuccessAndRefund(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "CheckInOK", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)
	guestBefore := bal(wA) // captured after the deposit was paid

	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")

	// the deposit was already paid before guestBefore was captured, so the
	// check-in refund is a clean +deposit
	expectBalDelta(t, wA, guestBefore, deposit, "deposit refunded at check-in")
	if ReservationState(id, wA) != ResCheckedIn {
		t.Fatal("expected checked-in reservation")
	}
	if HeldDeposit(id, wA) != 0 {
		t.Fatal("checked-in reservation must hold no outstanding deposit")
	}
	if got := Attendees(id); len(got) != 1 || got[0] != wA {
		t.Fatal("attendee not recorded")
	}
	if qr := GetEventQR(id); qr == "" {
		t.Fatal("QR auth data should be available while check-in is active")
	}
	expectAcctEq(t, acctNow(), "check-in refund balanced")
}

func TestCheckInBeforeActivationRejected(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "NotActive", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)

	// the QR exists from creation but authorizes nothing yet
	if qr := GetEventQR(id); qr == "" {
		t.Fatal("QR data should exist from creation")
	}
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { CheckIn(cross(cur), id, "s3cr3t-qrcode") })
	if len(Attendees(id)) != 0 {
		t.Fatal("no attendance must be recorded before activation")
	}
}

func TestCheckInWrongSecretRejected(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "BadSecret", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)

	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { CheckIn(cross(cur), id, "wrong-secret") })
	mustPanic(t, func() { CheckIn(cross(cur), id, "") })
	if ReservationState(id, wA) != ResActive {
		t.Fatal("reservation must remain active")
	}
}

func TestCheckInNoReservationRejected(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "NoRes", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)

	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)

	// wB holds no reservation: the shared QR alone proves nothing
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { CheckIn(cross(cur), id, "s3cr3t-qrcode") })
	if len(Attendees(id)) != 0 {
		t.Fatal("no attendance must be recorded")
	}
}

func TestCheckInDuplicateRejected(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "DupCheckIn", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)

	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")
	before := bal(wA)
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { CheckIn(cross(cur), id, "s3cr3t-qrcode") })
	expectBalDelta(t, wA, before, 0, "duplicate check-in pays nothing")
	if len(Attendees(id)) != 1 {
		t.Fatal("attendance must be recorded exactly once")
	}
}

func TestCheckInAfterEndRejected(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "LateCheckIn", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)

	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)
	skipTo(25) // past the end time

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { CheckIn(cross(cur), id, "s3cr3t-qrcode") })
	if ReservationState(id, wA) != ResActive {
		t.Fatal("reservation must remain active (not checked in)")
	}
}

func TestRotateCheckInSecretRevokesOld(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "Rotate", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)

	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	RotateCheckInSecret(cross(cur), id, "n3w-s3cr3t")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { CheckIn(cross(cur), id, "s3cr3t-qrcode") }) // old secret dead
	CheckIn(cross(cur), id, "n3w-s3cr3t")                             // new secret live
	if ReservationState(id, wA) != ResCheckedIn {
		t.Fatal("expected check-in with the rotated secret")
	}
}

// ---------------------------------------------------------------------------
// reservation transfers
// ---------------------------------------------------------------------------

func TestTransferSuccess(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "TransferOK", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)

	realmAfterReserve := bal(realmAddr)
	receiverBefore := bal(wB)

	// holder offers the reservation to wB
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	OfferTransfer(cross(cur), id, wB)

	// wB accepts; no additional deposit is required
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	testing.SetOriginSend(chain.Coins{})
	AcceptTransfer(cross(cur), id)

	if ReservationState(id, wA) != 0 {
		t.Fatal("original holder must lose the reservation")
	}
	if HeldDeposit(id, wA) != 0 {
		t.Fatal("original holder must lose the deposit liability")
	}
	if ReservationState(id, wB) != ResActive {
		t.Fatal("receiver must hold an active reservation")
	}
	if HeldDeposit(id, wB) != deposit {
		t.Fatal("receiver must inherit the existing deposit liability")
	}
	expectBalDelta(t, wB, receiverBefore, 0, "receiver pays nothing")
	expectBalDelta(t, realmAddr, realmAfterReserve, 0, "deposit stays locked in the realm")
	expectAcctEq(t, acctNow(), "transfer balanced")

	// the receiver can check in with the shared QR
	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)

	bBefore := bal(wB)
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")
	expectBalDelta(t, wB, bBefore, deposit, "receiver refunded at check-in")

	// the original holder cannot check in anymore
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { CheckIn(cross(cur), id, "s3cr3t-qrcode") })
}

func TestTransferUnauthorized(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	fund(wC, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "TransferBad", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)

	// a wallet without a reservation cannot offer
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { OfferTransfer(cross(cur), id, wC) })

	// accepting without an offer is rejected
	mustPanic(t, func() { AcceptTransfer(cross(cur), id) })

	// an offer to wC cannot be accepted by wB
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	OfferTransfer(cross(cur), id, wC)
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { AcceptTransfer(cross(cur), id) })

	if ReservationState(id, wA) != ResActive {
		t.Fatal("holder must keep the reservation")
	}
	if ReservationState(id, wB) != 0 || ReservationState(id, wC) != 0 {
		t.Fatal("no transfer must have happened")
	}
}

func TestTransferAfterCutoffRejected(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "TransferLate", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)

	// offer before the cutoff
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	OfferTransfer(cross(cur), id, wB)

	skipTo(55) // past the reservation cutoff
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { AcceptTransfer(cross(cur), id) })

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { OfferTransfer(cross(cur), id, wB) })

	if ReservationState(id, wA) != ResActive {
		t.Fatal("holder must keep the reservation")
	}
}

func TestTransferCheckedInReservationRejected(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "TransferCheckedIn", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	OfferTransfer(cross(cur), id, wB)

	// the holder checks in while the offer is pending
	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")

	// the pending offer is void: a checked-in reservation cannot transfer
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { AcceptTransfer(cross(cur), id) })
	if ReservationState(id, wB) != 0 {
		t.Fatal("no transfer must have happened")
	}
}

func TestTransferEdgeCases(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	fund(wC, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "TransferEdge", "desc", now+40, "Lagos", "",
		deposit, 4, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cACoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cACoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cACoins)
	Reserve(cross(cur), id)
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	cBCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cBCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wB, realmAddr, cBCoins)
	Reserve(cross(cur), id)

	// self-transfer and transfer to an existing holder are rejected
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { OfferTransfer(cross(cur), id, wA) })
	mustPanic(t, func() { OfferTransfer(cross(cur), id, wB) })
	mustPanic(t, func() { OfferTransfer(cross(cur), id, address("g1bad")) })

	// a new offer replaces the previous one
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	OfferTransfer(cross(cur), id, wC)
	OfferTransfer(cross(cur), id, wD)

	// wC has nothing to accept; wD accepts the live offer
	testing.SetOriginCaller(wC)
	testing.SetRealm(testing.NewUserRealm(wC))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { AcceptTransfer(cross(cur), id) })
	testing.SetOriginCaller(wD)
	testing.SetRealm(testing.NewUserRealm(wD))
	testing.SetOriginSend(chain.Coins{})
	AcceptTransfer(cross(cur), id)
	if ReservationState(id, wD) != ResActive {
		t.Fatal("replaced offer must be accepted by its new receiver")
	}

	// the holder can revoke a pending offer
	testing.SetOriginCaller(wD)
	testing.SetRealm(testing.NewUserRealm(wD))
	testing.SetOriginSend(chain.Coins{})
	OfferTransfer(cross(cur), id, wC)
	RevokeTransferOffer(cross(cur), id)
	testing.SetOriginCaller(wC)
	testing.SetRealm(testing.NewUserRealm(wC))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { AcceptTransfer(cross(cur), id) })
	// revoking without an offer is rejected
	testing.SetOriginCaller(wD)
	testing.SetRealm(testing.NewUserRealm(wD))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { RevokeTransferOffer(cross(cur), id) })
}

// ---------------------------------------------------------------------------
// no-show distribution
// ---------------------------------------------------------------------------

func TestDistributionAttendeesRounding(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	fund(wC, 10_000_000)
	fund(wD, 10_000_000)
	fund(wBen, 10_000_000)

	// deposit chosen so the forfeited pool is not divisible by the 2
	// attendees: 3 no-shows x 1000001 = 3000003; per attendee 1500001 with
	// remainder 1 going to the earliest attendee in check-in order.
	dep := int64(1_000_001)
	now := nowSec()
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "DistAttendees", "desc", now+40, "Lagos", "",
		dep, 5, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	for _, w := range []address{wA, wB, wC, wD, wBen} {
		testing.SetOriginCaller(w)
		testing.SetRealm(testing.NewUserRealm(w))
		resCoins := chain.Coins{{"ugnot", dep}}
		testing.SetOriginSend(resCoins)
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(w, realmAddr, resCoins)
		Reserve(cross(cur), id)
	}

	aBefore, bBefore := bal(wA), bal(wB)
	cBefore, dBefore, eBefore := bal(wC), bal(wD), bal(wBen)

	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")

	skipTo(20) // past end
	// settlement is permissionless: a non-involved wallet settles
	testing.SetOriginCaller(wD)
	testing.SetRealm(testing.NewUserRealm(wD))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), id)

	// captures were taken after the deposits were paid, so each attendee
	// delta is the check-in refund plus the forfeit share
	expectBalDelta(t, wA, aBefore, dep+1_500_002, "attendee 1 (earliest, gets remainder ugnot)")
	expectBalDelta(t, wB, bBefore, dep+1_500_001, "attendee 2")
	// no-shows paid before their captures; at settlement they receive nothing
	expectBalDelta(t, wC, cBefore, 0, "no-show 1 receives nothing")
	expectBalDelta(t, wD, dBefore, 0, "no-show 2 receives nothing")
	expectBalDelta(t, wBen, eBefore, 0, "no-show 3 receives nothing")
	if EventStatus(id) != StatusSettled || EventOutcome(id) != OutcomeCompleted {
		t.Fatal("expected settled/completed")
	}
	expectAcctEq(t, acctNow(), "attendee distribution balanced")
}

func TestDistributionToOrganizer(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "DistOrg", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyOrganizer, "", "s3cr3t-qrcode")

	for _, w := range []address{wA, wB} {
		testing.SetOriginCaller(w)
		testing.SetRealm(testing.NewUserRealm(w))
		resCoins := chain.Coins{{"ugnot", deposit}}
		testing.SetOriginSend(resCoins)
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(w, realmAddr, resCoins)
		Reserve(cross(cur), id)
	}

	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)
	aBefore := bal(wA)
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")
	bBefore, orgBefore := bal(wB), bal(wOrg)

	skipTo(20)
	testing.SetOriginCaller(wBen)
	testing.SetRealm(testing.NewUserRealm(wBen))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), id)

	// wA paid the deposit before aBefore was captured, so the check-in
	// refund is a clean +deposit; wB paid before bBefore was captured and
	// receives nothing at settlement (the forfeit lands on the organizer)
	expectBalDelta(t, wA, aBefore, deposit, "attendee deposit back at check-in")
	expectBalDelta(t, wB, bBefore, 0, "no-show receives nothing (deposit already paid)")
	expectBalDelta(t, wOrg, orgBefore, deposit, "organizer receives forfeits")
	expectAcctEq(t, acctNow(), "organizer distribution balanced")
}

func TestDistributionToBeneficiary(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "DistBenef", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyBeneficiary, wBen, "s3cr3t-qrcode")

	for _, w := range []address{wA, wB} {
		testing.SetOriginCaller(w)
		testing.SetRealm(testing.NewUserRealm(w))
		resCoins := chain.Coins{{"ugnot", deposit}}
		testing.SetOriginSend(resCoins)
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(w, realmAddr, resCoins)
		Reserve(cross(cur), id)
	}

	aBefore, bBefore, benBefore := bal(wA), bal(wB), bal(wBen)
	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")

	skipTo(20)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), id)

	// wA paid the deposit before aBefore was captured, so the check-in
	// refund is a clean +deposit; wB paid before bBefore was captured and
	// receives nothing at settlement (the forfeit lands on the beneficiary)
	expectBalDelta(t, wA, aBefore, deposit, "attendee deposit back at check-in")
	expectBalDelta(t, wB, bBefore, 0, "no-show receives nothing (deposit already paid)")
	expectBalDelta(t, wBen, benBefore, deposit, "beneficiary receives forfeits")
	expectAcctEq(t, acctNow(), "beneficiary distribution balanced")
}

func TestZeroAttendanceOverride(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	now := nowSec()
	aBefore, bBefore, orgBefore := bal(wA), bal(wB), bal(wOrg)

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	bondCoins := chain.Coins{{"ugnot", bondAmt}}
	testing.SetOriginSend(bondCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wOrg, realmAddr, bondCoins)
	id := CreateEvent(cross(cur), "ZeroAttend", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyOrganizer, "", "s3cr3t-qrcode")

	for _, w := range []address{wA, wB} {
		testing.SetOriginCaller(w)
		testing.SetRealm(testing.NewUserRealm(w))
		resCoins := chain.Coins{{"ugnot", deposit}}
		testing.SetOriginSend(resCoins)
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(w, realmAddr, resCoins)
		Reserve(cross(cur), id)
	}

	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id) // activated, but nobody checks in
	skipTo(20)

	testing.SetOriginCaller(wBen)
	testing.SetRealm(testing.NewUserRealm(wBen))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), id)

	// all deposits refunded, the no-show policy is overridden
	expectBalDelta(t, wA, aBefore, 0, "guest 1 refunded")
	expectBalDelta(t, wB, bBefore, 0, "guest 2 refunded")
	expectBalDelta(t, wOrg, orgBefore, 0, "bond out and back; organizer nets zero")
	if EventOutcome(id) != OutcomeCompleted {
		t.Fatal("zero attendance is a completed outcome, not organizer failure")
	}
	if len(Attendees(id)) != 0 {
		t.Fatal("no attendance expected")
	}
	expectAcctEq(t, acctNow(), "zero-attendance refunds balanced")
}

// ---------------------------------------------------------------------------
// organizer bonds
// ---------------------------------------------------------------------------

func TestOrganizerFailureBondSplit(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	fund(wC, 10_000_000)
	now := nowSec()
	aBefore, bBefore, cBefore, orgBefore := bal(wA), bal(wB), bal(wC), bal(wOrg)

	// bond chosen so the split has remainder 2 for 3 holders:
	// per = 666667, remainder 2 to the two earliest holders in order.
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	bondCoins := chain.Coins{{"ugnot", 2_000_003}}
	testing.SetOriginSend(bondCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wOrg, realmAddr, bondCoins)
	id := CreateEvent(cross(cur), "OrgFail", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	for _, w := range []address{wA, wB, wC} {
		testing.SetOriginCaller(w)
		testing.SetRealm(testing.NewUserRealm(w))
		resCoins := chain.Coins{{"ugnot", deposit}}
		testing.SetOriginSend(resCoins)
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(w, realmAddr, resCoins)
		Reserve(cross(cur), id)
	}

	skipTo(80) // past end; check-in was never activated

	testing.SetOriginCaller(wBen)
	testing.SetRealm(testing.NewUserRealm(wBen))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), id)

	// deposits refunded; bond split equally, remainder to the two earliest
	expectBalDelta(t, wA, aBefore, 666_668, "holder 1 (earliest, +1 ugnot)")
	expectBalDelta(t, wB, bBefore, 666_668, "holder 2 (+1 ugnot)")
	expectBalDelta(t, wC, cBefore, 666_667, "holder 3")
	expectBalDelta(t, wOrg, orgBefore, -2_000_003, "organizer loses the bond")
	if EventOutcome(id) != OutcomeOrganizerFailed {
		t.Fatal("expected organizer-failed outcome")
	}
	if EventStatus(id) != StatusSettled {
		t.Fatal("expected settled status")
	}
	expectAcctEq(t, acctNow(), "organizer failure balanced")
}

func TestOrganizerFailureTransferCompensation(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	bondCoins := chain.Coins{{"ugnot", bondAmt}}
	testing.SetOriginSend(bondCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wOrg, realmAddr, bondCoins)
	id := CreateEvent(cross(cur), "OrgFailTransfer", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cACoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cACoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cACoins)
	Reserve(cross(cur), id)
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	cBCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cBCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wB, realmAddr, cBCoins)
	Reserve(cross(cur), id)

	// wA transfers to wD; compensation belongs to the receiver, not wA
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	OfferTransfer(cross(cur), id, wD)
	testing.SetOriginCaller(wD)
	testing.SetRealm(testing.NewUserRealm(wD))
	testing.SetOriginSend(chain.Coins{})
	AcceptTransfer(cross(cur), id)

	aBefore, dBefore, bBefore := bal(wA), bal(wD), bal(wB)
	skipTo(80)
	testing.SetOriginCaller(wBen)
	testing.SetRealm(testing.NewUserRealm(wBen))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), id)

	// receiver wD: deposit back + half the bond; wA gets nothing
	expectBalDelta(t, wD, dBefore, deposit+1_000_000, "receiver compensated")
	expectBalDelta(t, wA, aBefore, 0, "original holder not compensated")
	expectBalDelta(t, wB, bBefore, deposit+1_000_000, "holder compensated")
	expectAcctEq(t, acctNow(), "transfer compensation balanced")
}

func TestOrganizerFailureNoHolders(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	bondCoins := chain.Coins{{"ugnot", bondAmt}}
	testing.SetOriginSend(bondCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wOrg, realmAddr, bondCoins)
	id := CreateEvent(cross(cur), "OrgFailEmpty", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	orgBefore := bal(wOrg)
	skipTo(80)
	testing.SetOriginCaller(wBen)
	testing.SetRealm(testing.NewUserRealm(wBen))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), id)

	// no reservation holders: the bond returns to the organizer
	expectBalDelta(t, wOrg, orgBefore, bondAmt, "bond returned with no holders")
	if EventOutcome(id) != OutcomeOrganizerFailed {
		t.Fatal("expected organizer-failed outcome")
	}
}

func TestZeroBondOrganizerFailure(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()
	aBefore, orgBefore := bal(wA), bal(wOrg)

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "ZeroBond", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)

	skipTo(80)
	testing.SetOriginCaller(wBen)
	testing.SetRealm(testing.NewUserRealm(wBen))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), id)

	expectBalDelta(t, wA, aBefore, 0, "deposit paid and refunded")
	expectBalDelta(t, wOrg, orgBefore, 0, "no bond to distribute")
	expectAcctEq(t, acctNow(), "zero-bond failure balanced")
}

func TestBondReturnedOnCompletedEvent(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	bondCoins := chain.Coins{{"ugnot", bondAmt}}
	testing.SetOriginSend(bondCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wOrg, realmAddr, bondCoins)
	id := CreateEvent(cross(cur), "BondOK", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)

	orgBefore := bal(wOrg)
	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")
	skipTo(20)

	testing.SetOriginCaller(wBen)
	testing.SetRealm(testing.NewUserRealm(wBen))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), id)

	// the only attendee holds no forfeit; the bond returns to the organizer
	expectBalDelta(t, wOrg, orgBefore, bondAmt, "bond returned on success")
	expectAcctEq(t, acctNow(), "bond return balanced")
}

func TestCancelBondSplit(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	fund(wC, 10_000_000)
	now := nowSec()
	orgBefore := bal(wOrg)

	// bond 1000003 split between the two active holders: per 500001 with
	// remainder 1 to the earliest active holder in holder order.
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	bondCoins := chain.Coins{{"ugnot", 1_000_003}}
	testing.SetOriginSend(bondCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wOrg, realmAddr, bondCoins)
	id := CreateEvent(cross(cur), "CancelSplit", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	for _, w := range []address{wA, wB, wC} {
		testing.SetOriginCaller(w)
		testing.SetRealm(testing.NewUserRealm(w))
		resCoins := chain.Coins{{"ugnot", deposit}}
		testing.SetOriginSend(resCoins)
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(w, realmAddr, resCoins)
		Reserve(cross(cur), id)
	}

	// wB transfers to wD BEFORE check-in activation (transfers close when
	// check-in starts)
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	testing.SetOriginSend(chain.Coins{})
	OfferTransfer(cross(cur), id, wD)
	testing.SetOriginCaller(wD)
	testing.SetRealm(testing.NewUserRealm(wD))
	testing.SetOriginSend(chain.Coins{})
	AcceptTransfer(cross(cur), id)

	// wA checks in after activation (already refunded at that point)
	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")

	aBefore, dBefore, cBefore := bal(wA), bal(wD), bal(wC)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	CancelEvent(cross(cur), id)

	// checked-in wA keeps its check-in refund and gets NO bond share;
	// active holders wD (transferred reservation) and wC get their
	// deposits back plus an equal bond split, remainder to the earliest.
	expectBalDelta(t, wA, aBefore, 0, "checked-in holder gets no bond share")
	expectBalDelta(t, wD, dBefore, deposit+500_002, "receiver refund + bond share")
	expectBalDelta(t, wC, cBefore, deposit+500_001, "holder refund + bond share")
	expectBalDelta(t, wOrg, orgBefore, -1_000_003, "organizer loses bond")
	if EventStatus(id) != StatusCancelled || EventOutcome(id) != OutcomeCancelled {
		t.Fatal("expected cancelled status and outcome")
	}
	expectAcctEq(t, acctNow(), "cancellation balanced")
}

// ---------------------------------------------------------------------------
// settlement guards and full lifecycle
// ---------------------------------------------------------------------------

func TestSettleGuards(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "SettleGuard", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cCoins)
	Reserve(cross(cur), id)

	// settling before the end is rejected
	testing.SetOriginCaller(wBen)
	testing.SetRealm(testing.NewUserRealm(wBen))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { Settle(cross(cur), id) })

	// settling a cancelled event is rejected (already fully paid out)
	now = nowSec()
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	idCancelled := CreateEvent(cross(cur), "SettleCancelled", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	CancelEvent(cross(cur), idCancelled)

	skipTo(80)
	testing.SetOriginCaller(wBen)
	testing.SetRealm(testing.NewUserRealm(wBen))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { Settle(cross(cur), idCancelled) })

	// double settlement is rejected
	testing.SetOriginCaller(wBen)
	testing.SetRealm(testing.NewUserRealm(wBen))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), id)
	mustPanic(t, func() { Settle(cross(cur), id) })

	// cancelling a settled event is rejected
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { CancelEvent(cross(cur), id) })
}

func TestCancelAfterEndRejected(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "CancelLate", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")
	skipTo(80)

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() { CancelEvent(cross(cur), id) })
	if EventStatus(id) != StatusOpen {
		t.Fatal("event should still be open after rejected cancellation")
	}
}

func TestLifecycleFullJourney(cur realm, t *testing.T) {
	fund(wOrg, 20_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	fund(wC, 10_000_000)
	fund(wD, 10_000_000)

	acct := acctNow()
	orgBefore, aBefore, bBefore, cBefore, dBefore :=
		bal(wOrg), bal(wA), bal(wB), bal(wC), bal(wD)

	now := nowSec()
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	bondCoins := chain.Coins{{"ugnot", bondAmt}}
	testing.SetOriginSend(bondCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wOrg, realmAddr, bondCoins)
	id := CreateEvent(cross(cur), "Journey", "end to end", now+40, "Lagos", "https://meet/x",
		deposit, 4, now+50, now+60, now+70, PolicyOrganizer, "", "s3cr3t-qrcode")

	for _, w := range []address{wA, wB, wC} {
		testing.SetOriginCaller(w)
		testing.SetRealm(testing.NewUserRealm(w))
		resCoins := chain.Coins{{"ugnot", deposit}}
		testing.SetOriginSend(resCoins)
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(w, realmAddr, resCoins)
		Reserve(cross(cur), id)
	}

	// wB cannot attend and transfers to wD
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	testing.SetOriginSend(chain.Coins{})
	OfferTransfer(cross(cur), id, wD)
	testing.SetOriginCaller(wD)
	testing.SetRealm(testing.NewUserRealm(wD))
	testing.SetOriginSend(chain.Coins{})
	AcceptTransfer(cross(cur), id)

	skipTo(60)
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	ActivateCheckIn(cross(cur), id)

	// wA and wD check in; wC does not
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")
	testing.SetOriginCaller(wD)
	testing.SetRealm(testing.NewUserRealm(wD))
	testing.SetOriginSend(chain.Coins{})
	CheckIn(cross(cur), id, "s3cr3t-qrcode")

	skipTo(20) // event ended

	// anyone may settle
	testing.SetOriginCaller(wBen)
	testing.SetRealm(testing.NewUserRealm(wBen))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), id)

	// wA: deposit out, deposit back (net zero). wD received a transferred
	// reservation without ever paying a deposit, so the check-in refund is
	// a clean +deposit for wD and a loss for wB who originally paid it.
	expectBalDelta(t, wA, aBefore, 0, "wA net zero")
	expectBalDelta(t, wD, dBefore, deposit, "wD receives the transferred deposit refund")
	// wB: paid the deposit, transferred away, receives nothing
	expectBalDelta(t, wB, bBefore, -deposit, "wB lost the deposit")
	// wC: no-show, forfeits to the organizer per policy
	expectBalDelta(t, wC, cBefore, -deposit, "wC forfeited")
	// organizer: pays bond, gets bond back, receives the forfeited deposit
	expectBalDelta(t, wOrg, orgBefore, deposit, "organizer nets the forfeit")
	if EventStatus(id) != StatusSettled || EventOutcome(id) != OutcomeCompleted {
		t.Fatal("expected settled/completed")
	}
	// every tracked liability was paid out; the realm is back to its start
	expectAcctEq(t, acct, "full journey balanced")
}
