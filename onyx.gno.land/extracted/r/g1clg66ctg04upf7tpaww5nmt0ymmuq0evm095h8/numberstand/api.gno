package numberstand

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

// OpenStand opens a queue and makes the caller its counter. No fee, no admin.
func OpenStand(cur realm, name string) int {
	assertUserCall(cur)
	return openStand(cur.Previous().Address(), name, time.Now())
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

// Serve closes the called ticket and counts it as served.
func Serve(cur realm, standID int) {
	assertUserCall(cur)
	serve(getStand(standID), cur.Previous().Address())
}

// Skip voids the called ticket as a no-show, leaving the number unused.
func Skip(cur realm, standID int) {
	assertUserCall(cur)
	skip(getStand(standID), cur.Previous().Address())
}

// Cancel removes the caller's own ticket, unless it has already been called.
func Cancel(cur realm, standID int) {
	assertUserCall(cur)
	cancel(getStand(standID), cur.Previous().Address())
}

// CloseStand closes a stand whose queue is empty.
func CloseStand(cur realm, standID int) {
	assertUserCall(cur)
	closeStand(getStand(standID), cur.Previous().Address())
}
