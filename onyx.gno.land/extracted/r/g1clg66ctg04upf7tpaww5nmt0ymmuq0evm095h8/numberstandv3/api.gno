package numberstandv3

import (
	"time"
)

// The crossing functions are the realm's public API. Each one checks that it
// was reached straight from a user account (a realm in between could act with
// its own identity), reads the caller, and hands the rule to rules.gno.

func assertUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("invalid non-user call")
	}
}

// OpenStand opens a queue and makes the caller its owner and first counter.
// No fee, no admin.
func OpenStand(cur realm, name string) int {
	assertUserCall(cur)
	return openStand(cur.Previous().Address(), name, time.Now())
}

// AddCounter puts another address behind the counter. Owner only.
func AddCounter(cur realm, standID int, staff string) {
	assertUserCall(cur)
	addCounter(getStand(standID), cur.Previous().Address(), address(staff))
}

// RemoveCounter takes an address off the counter list. Owner only.
func RemoveCounter(cur realm, standID int, staff string) {
	assertUserCall(cur)
	removeCounter(getStand(standID), cur.Previous().Address(), address(staff))
}

// Take hands the caller the next number at a stand and returns it.
func Take(cur realm, standID int, displayName string) int {
	assertUserCall(cur)
	return take(getStand(standID), cur.Previous().Address(), displayName, time.Now())
}

// CallNext marks the ticket at the head of the queue as called.
func CallNext(cur realm, standID int) int {
	assertUserCall(cur)
	return callNext(getStand(standID), cur.Previous().Address(), time.Now())
}

// Serve closes the called ticket, counts it as served and records how long the
// customer waited between the call and the serve.
func Serve(cur realm, standID int) {
	assertUserCall(cur)
	serve(getStand(standID), cur.Previous().Address(), time.Now())
}

// Skip voids the called ticket as a no-show, leaving the number unused.
func Skip(cur realm, standID int) {
	assertUserCall(cur)
	skip(getStand(standID), cur.Previous().Address(), time.Now())
}

// Cancel removes the caller's own ticket, unless it has already been called.
func Cancel(cur realm, standID int) {
	assertUserCall(cur)
	cancel(getStand(standID), cur.Previous().Address(), time.Now())
}

// Pass hands the caller's own ticket to another address, keeping its number.
func Pass(cur realm, standID int, to string) {
	assertUserCall(cur)
	pass(getStand(standID), cur.Previous().Address(), address(to), time.Now())
}

// MarkStalled records that a stand with people waiting has stopped calling.
// Anyone except the counter may call it, once per silence.
func MarkStalled(cur realm, standID int) {
	assertUserCall(cur)
	markStalled(getStand(standID), cur.Previous().Address(), time.Now())
}

// CloseStand closes a stand whose queue is empty.
func CloseStand(cur realm, standID int) {
	assertUserCall(cur)
	closeStand(getStand(standID), cur.Previous().Address())
}
