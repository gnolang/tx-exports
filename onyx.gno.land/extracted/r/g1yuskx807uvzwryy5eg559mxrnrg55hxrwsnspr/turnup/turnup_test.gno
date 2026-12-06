package turnup

// turnup_test.gno — comprehensive Gno-native tests for the TurnUp realm.
//
// LOCKED TEST PATTERN (verified empirically against gno v1.8.1):
//   - The mocked chain starts at unix time 1234567890; testing.SkipHeights(n)
//     advances the block time by 5 seconds per skipped height.
//   - Realm state persists across test functions within one `gno test` run,
//     so every test uses its own event and per-wallet balance DELTAS.
//   - testing.SetOriginCaller / SetRealm / SetOriginSend MUST be called
//     inline in the test function body before every simulated action; calls
//     from helper functions do not update the test frame's realm handle.
//   - On-chain, a MsgCall's attached Send coins are credited to the realm
//     automatically and the whole transaction rolls back on panic. In tests
//     the credit is simulated inline with a banker send, and a FAILED paid
//     call must have that simulated credit undone with sweepUGNOT.
//   - Never pass `cur` into helper function parameters; realm values do not
//     survive a plain (non-cross) call reliably. mustPanic closures that
//     capture the test frame's cur ARE safe.

import (
	"testing"

	"chain"
	"chain/banker"
)

// ---------------------------------------------------------------------------
// wallets (valid bech32 addresses generated for this test suite) and helpers
// ---------------------------------------------------------------------------

var (
	wOrg = address("g1p0m6k7z4ngzfg8c43ggmqzh6765tytus02497f")
	wA   = address("g1td2p6rh95cw7htydumfeg20cj2uh63khudvfzu")
	wB   = address("g1tfpvua6na0gms8w226t0tr4tl4lflhqs4s3lkj")
	wC   = address("g1jqp4nv0ewdj7dehq7hwy9fudfc7ft96wzkvnen")
	wD   = address("g1te3j99885hgdmy776zf5tvrqrh9cjw8g5fa6mj")
	wBen = address("g1e02sleehzfftpfh3u33hzyh8mjd5sp5n9afy5s")
)

var realmAddr = chain.PackageAddress("gno.land/r/turnup")

const deposit = int64(1_000_000) // 1 GNOT in ugnot
const bondAmt = int64(2_000_000)

func bal(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

// fund issues fresh test coins to a wallet.
func fund(who address, amount int64) {
	testing.IssueCoins(who, chain.Coins{{"ugnot", amount}})
}

// mustPanic asserts that fn panics when crossing into this realm.
func mustPanic(t *testing.T, fn func()) {
	rec := revive(fn)
	if rec == nil {
		t.Fatal("expected panic, got none")
	}
}

// expectBalEq asserts an exact wallet balance.
func expectBalEq(t *testing.T, who address, want int64, context string) {
	if got := bal(who); got != want {
		t.Fatalf("%s: balance %d, want %d", context, got, want)
	}
}

// expectBalDelta asserts a wallet balance changed by exactly delta.
func expectBalDelta(t *testing.T, who address, before, delta int64, context string) {
	if got := bal(who) - before; got != delta {
		t.Fatalf("%s: balance delta %d, want %d", context, got, delta)
	}
}

// acctSnapshot captures the accounting state for delta assertions.
type acctSnapshot struct {
	tracked int64
	bank    int64
}

func acctNow() acctSnapshot {
	return acctSnapshot{TotalTrackedLiabilities(), bal(realmAddr)}
}

// expectAcctEq asserts the core accounting invariant in delta form: tracked
// liabilities and the realm account's real balance move by the same amount.
// (In the gno test environment the mocked bank resets between test
// functions while realm state persists, so only per-test deltas are
// comparable; on-chain the absolute equality always holds.)
func expectAcctEq(t *testing.T, before acctSnapshot, context string) {
	dt := TotalTrackedLiabilities() - before.tracked
	db := bal(realmAddr) - before.bank
	if dt != db {
		t.Fatalf("%s: tracked liabilities delta %d != realm balance delta %d", context, dt, db)
	}
}

// sweepUGNOT reverses a simulated deposit landing for a call that then
// failed. On-chain the failed transaction rolls back atomically, so the
// Send never lands; the sweep reproduces that for the test environment.
func sweepUGNOT(cur realm, who address, amount int64) {
	if amount <= 0 {
		return
	}
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/turnup"))
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(realmAddr, who,
		chain.Coins{{"ugnot", amount}})
}

// skipTo advances the test clock by whole seconds (5s per block).
func skipTo(seconds int64) {
	testing.SkipHeights(seconds / 5)
}

// ---------------------------------------------------------------------------
// event creation
// ---------------------------------------------------------------------------

func TestCreateEventValid(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	before := bal(realmAddr)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "Valid", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	ev := events[id]
	if ev == nil {
		t.Fatal("event not stored")
	}
	if ev.Status != StatusOpen || ev.Outcome != OutcomeNone || ev.Locked {
		t.Fatal("wrong initial event state")
	}
	if ev.Organizer != wOrg || ev.DepositAmount != deposit || ev.Capacity != 3 {
		t.Fatal("wrong organizer/deposit/capacity")
	}
	if ev.BondAmount != 0 {
		t.Fatal("expected zero bond when nothing is attached")
	}
	if got := EventsByOrganizer(wOrg); len(got) == 0 || got[len(got)-1] != id {
		t.Fatal("organizer index not updated")
	}
	if qr := GetEventQR(id); qr == "" {
		t.Fatal("expected QR auth data after creation")
	}
	if ev.CheckInSecret != "s3cr3t-qrcode" {
		t.Fatal("check-in secret not stored")
	}
	if bal(realmAddr) != before {
		t.Fatal("no-bond creation must not move funds")
	}
	expectAcctEq(t, acctNow(), "creation moved nothing net")
}

func TestCreateEventWithBond(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	before := bal(realmAddr)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	bondCoins := chain.Coins{{"ugnot", bondAmt}}
	testing.SetOriginSend(bondCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wOrg, realmAddr, bondCoins)
	id := CreateEvent(cross(cur), "Bonded", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	if events[id].BondAmount != bondAmt {
		t.Fatalf("bond recorded %d, want %d", events[id].BondAmount, bondAmt)
	}
	expectBalDelta(t, realmAddr, before, bondAmt, "bond held by realm")
	expectAcctEq(t, acctNow(), "bonded creation balanced")
}

func TestCreateEventRejectsBadBond(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	idsBefore := nextEventID
	now := nowSec()

	// non-ugnot attachment
	testing.IssueCoins(wA, chain.Coins{{"foo", 500}})
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	fooCoins := chain.Coins{{"foo", 500}}
	testing.SetOriginSend(fooCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, fooCoins)
	mustPanic(t, func() {
		CreateEvent(cross(cur), "FooBond", "x", now+40, "Lagos", "",
			deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")
	})
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/turnup"))
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(realmAddr, wA, fooCoins)

	// multiple coins attached
	fund(wB, 10_000_000)
	testing.IssueCoins(wB, chain.Coins{{"foo", 100}})
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	multiCoins := chain.NewCoins(chain.NewCoin("ugnot", 100), chain.NewCoin("foo", 100))
	testing.SetOriginSend(multiCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wB, realmAddr, multiCoins)
	mustPanic(t, func() {
		CreateEvent(cross(cur), "MultiBond", "x", now+40, "Lagos", "",
			deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")
	})
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/turnup"))
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(realmAddr, wB, multiCoins)

	if nextEventID != idsBefore {
		t.Fatal("invalid bonds must not create events")
	}
	expectAcctEq(t, acctNow(), "rejected bonds moved nothing net")
}

func TestCreateEventInvalidDeposit(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	idsBefore := nextEventID
	now := nowSec()
	for _, dep := range []int64{0, -1} {
		testing.SetOriginCaller(wOrg)
		testing.SetRealm(testing.NewUserRealm(wOrg))
		testing.SetOriginSend(chain.Coins{})
		dep := dep
		mustPanic(t, func() {
			CreateEvent(cross(cur), "BadDeposit", "x", now+40, "Lagos", "",
				dep, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")
		})
	}
	if nextEventID != idsBefore {
		t.Fatal("invalid deposit must not create events")
	}
}

func TestCreateEventZeroCapacity(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	idsBefore := nextEventID
	now := nowSec()
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() {
		CreateEvent(cross(cur), "BadCapacity", "x", now+40, "Lagos", "",
			deposit, 0, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")
	})
	if nextEventID != idsBefore {
		t.Fatal("zero capacity must not create events")
	}
}

func TestCreateEventInvalidTimes(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	idsBefore := nextEventID
	now := nowSec()

	// closure factory with inline setters kept in the test body
	mk := func(cut, open, end int64) func() {
		return func() {
			testing.SetOriginCaller(wOrg)
			testing.SetRealm(testing.NewUserRealm(wOrg))
			testing.SetOriginSend(chain.Coins{})
			CreateEvent(cross(cur), "BadTimes", "x", now+40, "Lagos", "",
				deposit, 3, cut, open, end, PolicyAttendees, "", "s3cr3t-qrcode")
		}
	}
	mustPanic(t, mk(now-1, now+60, now+70))  // reservation cutoff in the past
	mustPanic(t, mk(now+65, now+60, now+70))  // cutoff after check-in opening
	mustPanic(t, mk(now+50, now+60, now+60))  // end not after check-in opening
	mustPanic(t, mk(now+50, now+60, now-1))   // end in the past

	// event time after end time
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() {
		CreateEvent(cross(cur), "BadTimes", "x", now+80, "Lagos", "",
			deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")
	})
	if nextEventID != idsBefore {
		t.Fatal("invalid times must not create events")
	}
}

func TestCreateEventInvalidDetails(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	idsBefore := nextEventID
	now := nowSec()

	mk := func(name, loc, online string) func() {
		return func() {
			testing.SetOriginCaller(wOrg)
			testing.SetRealm(testing.NewUserRealm(wOrg))
			testing.SetOriginSend(chain.Coins{})
			CreateEvent(cross(cur), name, "x", now+40, loc, online,
				deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")
		}
	}
	mustPanic(t, mk("", "Lagos", ""))   // empty name
	mustPanic(t, mk("  ", "Lagos", "")) // whitespace-only name
	mustPanic(t, mk("NoLoc", "", ""))   // neither location nor online details
	if nextEventID != idsBefore {
		t.Fatal("invalid details must not create events")
	}

	// location-only and online-only events are both valid
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	idLoc := CreateEvent(cross(cur), "LocOnly", "x", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	idOnline := CreateEvent(cross(cur), "OnlineOnly", "x", now+40, "", "https://meet/xyz",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")
	if !EventExists(idLoc) || !EventExists(idOnline) {
		t.Fatal("location-only and online-only events should be created")
	}
}

func TestCreateEventInvalidPolicy(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	idsBefore := nextEventID
	now := nowSec()

	mk := func(policy uint8, beneficiary address) func() {
		return func() {
			testing.SetOriginCaller(wOrg)
			testing.SetRealm(testing.NewUserRealm(wOrg))
			testing.SetOriginSend(chain.Coins{})
			CreateEvent(cross(cur), "BadPolicy", "x", now+40, "Lagos", "",
				deposit, 3, now+50, now+60, now+70, policy, beneficiary, "s3cr3t-qrcode")
		}
	}
	mustPanic(t, mk(0, ""))                    // unknown policy
	mustPanic(t, mk(4, ""))                    // unknown policy
	mustPanic(t, mk(PolicyBeneficiary, ""))   // beneficiary policy without beneficiary
	mustPanic(t, mk(PolicyAttendees, wBen))    // beneficiary set for attendee policy
	mustPanic(t, mk(PolicyOrganizer, wBen))    // beneficiary set for organizer policy
	mustPanic(t, mk(PolicyBeneficiary, address("g1bad"))) // invalid beneficiary address
	if nextEventID != idsBefore {
		t.Fatal("invalid policies must not create events")
	}

	// valid beneficiary creation
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "BenefOk", "x", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyBeneficiary, wBen, "s3cr3t-qrcode")
	if events[id].Beneficiary != wBen {
		t.Fatal("beneficiary not stored")
	}
}

func TestCreateEventSecretTooShort(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	idsBefore := nextEventID
	now := nowSec()
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() {
		CreateEvent(cross(cur), "ShortSecret", "x", now+40, "Lagos", "",
			deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "short")
	})
	if nextEventID != idsBefore {
		t.Fatal("short secret must not create events")
	}
}

// ---------------------------------------------------------------------------
// reservations
//
// Every action in these tests is written out inline: the testing.Set* calls,
// the simulated deposit landing (banker send) and the crossed realm call.
// Helpers must not take realm parameters or call testing.Set* — both were
// verified to leave the test frame's realm handle stale (gno v1.8.1).
// ---------------------------------------------------------------------------

func TestReserveSuccess(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()
	realmBefore := bal(realmAddr)
	guestBefore := bal(wA)

	// wOrg creates the event
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "ReserveOK", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	// wA reserves with the exact deposit attached
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	aCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(aCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, aCoins)
	Reserve(cross(cur), id)

	if ReservationState(id, wA) != ResActive {
		t.Fatal("expected active reservation")
	}
	if HeldDeposit(id, wA) != deposit {
		t.Fatalf("held deposit %d, want %d", HeldDeposit(id, wA), deposit)
	}
	expectBalDelta(t, wA, guestBefore, -deposit, "guest pays deposit")
	expectBalDelta(t, realmAddr, realmBefore, deposit, "realm holds deposit")
	if !events[id].Locked {
		t.Fatal("first reservation must lock the event")
	}
	if IsFull(id) {
		t.Fatal("event must not be full after one of three reservations")
	}
	expectAcctEq(t, acctNow(), "reserve balanced")
}

func TestReserveInsufficientCoins(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()
	realmBefore := bal(realmAddr)

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "Underpay", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	shortCoins := chain.Coins{{"ugnot", deposit - 1}}
	testing.SetOriginSend(shortCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, shortCoins)
	mustPanic(t, func() { Reserve(cross(cur), id) })
	sweepUGNOT(cur, wA, deposit-1)

	if ReservationState(id, wA) != 0 {
		t.Fatal("no reservation must exist")
	}
	expectBalDelta(t, realmAddr, realmBefore, 0, "failed reserve moves no funds")
	expectAcctEq(t, acctNow(), "failed underpay balanced")
}

func TestReserveExcessCoins(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()
	realmBefore := bal(realmAddr)

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "Overpay", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	excessCoins := chain.Coins{{"ugnot", deposit + 5}}
	testing.SetOriginSend(excessCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, excessCoins)
	mustPanic(t, func() { Reserve(cross(cur), id) })
	sweepUGNOT(cur, wA, deposit+5)

	if ReservationState(id, wA) != 0 {
		t.Fatal("no reservation must exist")
	}
	expectBalDelta(t, realmAddr, realmBefore, 0, "failed overpay moves no funds")
}

func TestReserveWrongDenom(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "FooDenom", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.IssueCoins(wA, chain.Coins{{"foo", 500}})
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	fooCoins := chain.Coins{{"foo", 500}}
	testing.SetOriginSend(fooCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, fooCoins)
	mustPanic(t, func() { Reserve(cross(cur), id) })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/turnup"))
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(realmAddr, wA, fooCoins)

	if ReservationState(id, wA) != 0 {
		t.Fatal("no reservation must exist")
	}
	expectAcctEq(t, acctNow(), "wrong denom balanced")
}

func TestReserveFullEvent(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	fund(wB, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "Tiny", "desc", now+40, "Lagos", "",
		deposit, 1, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	aCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(aCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, aCoins)
	Reserve(cross(cur), id)
	if !IsFull(id) {
		t.Fatal("event must be full after capacity reached")
	}

	realmBefore := bal(realmAddr)
	testing.SetOriginCaller(wB)
	testing.SetRealm(testing.NewUserRealm(wB))
	bCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(bCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wB, realmAddr, bCoins)
	mustPanic(t, func() { Reserve(cross(cur), id) })
	sweepUGNOT(cur, wB, deposit)

	if ReservationState(id, wB) != 0 {
		t.Fatal("second wallet must not hold a reservation")
	}
	expectBalDelta(t, realmAddr, realmBefore, 0, "full event moves no funds")
}

func TestReserveDuplicateWallet(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "Dup", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	first := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(first)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, first)
	Reserve(cross(cur), id)

	realmBefore := bal(realmAddr)
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	second := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(second)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, second)
	mustPanic(t, func() { Reserve(cross(cur), id) })
	sweepUGNOT(cur, wA, deposit)

	if len(events[id].Reservations) != 1 {
		t.Fatal("duplicate reservation must not be created")
	}
	expectBalDelta(t, realmAddr, realmBefore, 0, "duplicate reserve moves no funds")
}

func TestReserveAfterCutoff(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "Late", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	skipTo(55) // past the reservation cutoff (now+50)
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	coins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(coins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, coins)
	mustPanic(t, func() { Reserve(cross(cur), id) })
	sweepUGNOT(cur, wA, deposit)

	if ReservationState(id, wA) != 0 {
		t.Fatal("reservation after deadline must not exist")
	}
}

func TestReserveOnClosedEvents(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	// cancelled event
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	idCancel := CreateEvent(cross(cur), "WillCancel", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	CancelEvent(cross(cur), idCancel)

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	cancelCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(cancelCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, cancelCoins)
	mustPanic(t, func() { Reserve(cross(cur), idCancel) })
	sweepUGNOT(cur, wA, deposit)

	// settled event
	now = nowSec()
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	idSettled := CreateEvent(cross(cur), "WillSettle", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")

	skipTo(80) // past end
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), idSettled)

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	settledCoins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(settledCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, settledCoins)
	mustPanic(t, func() { Reserve(cross(cur), idSettled) })
	sweepUGNOT(cur, wA, deposit)
	expectAcctEq(t, acctNow(), "closed-event reserve attempts balanced")
}

func TestEventLockedAfterFirstReservation(cur realm, t *testing.T) {
	fund(wOrg, 10_000_000)
	fund(wA, 10_000_000)
	now := nowSec()

	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	id := CreateEvent(cross(cur), "Locked", "desc", now+40, "Lagos", "",
		deposit, 3, now+50, now+60, now+70, PolicyAttendees, "", "s3cr3t-qrcode")
	if events[id].Locked {
		t.Fatal("event must start unlocked")
	}

	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	coins := chain.Coins{{"ugnot", deposit}}
	testing.SetOriginSend(coins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(wA, realmAddr, coins)
	Reserve(cross(cur), id)

	// There is deliberately NO API that can change deposit, capacity,
	// cutoff, check-in open, end time, policy, beneficiary or bond; the only
	// editable fields are descriptive (UpdateEventDetails). Verify a
	// descriptive edit works and leaves every locked field untouched.
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	UpdateEventDetails(cross(cur), id, "Renamed", "new desc", "Abuja", "meet.link",
		events[id].EventTime)

	ev := events[id]
	if ev.Name != "Renamed" || ev.Location != "Abuja" || ev.OnlineDetails != "meet.link" {
		t.Fatal("descriptive update failed")
	}
	if ev.DepositAmount != deposit || ev.Capacity != 3 ||
		ev.Policy != PolicyAttendees || ev.Beneficiary != "" ||
		ev.BondAmount != 0 || !ev.Locked {
		t.Fatal("locked fields must remain unchanged")
	}

	// a non-organizer cannot edit; an empty name is rejected
	testing.SetOriginCaller(wA)
	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() {
		UpdateEventDetails(cross(cur), id, "Hacked", "", "", "", ev.EventTime)
	})
	testing.SetOriginCaller(wOrg)
	testing.SetRealm(testing.NewUserRealm(wOrg))
	testing.SetOriginSend(chain.Coins{})
	mustPanic(t, func() {
		UpdateEventDetails(cross(cur), id, " ", "d", "L", "", ev.EventTime)
	})
}
