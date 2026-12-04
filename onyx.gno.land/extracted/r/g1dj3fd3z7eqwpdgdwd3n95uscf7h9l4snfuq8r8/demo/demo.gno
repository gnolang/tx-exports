// Package demo is the TavernLens demo target: a counter realm with a
// deliberate flaw, so the checker has something real to flag.
//
// DELIBERATE FLAW: Reset() mutates realm state with no caller check at
// all. Any caller can zero the counter. This is the audit target for
// planned rule TL-004 (public mutator without a caller check).
// Do NOT copy this pattern into a real realm.
package demo

import "strconv"

var counter int

func Increment(_ realm) int {
	counter++
	return counter
}

func Reset(_ realm) {
	counter = 0
}

func Value() int {
	return counter
}

func Render(_ string) string {
	return "Count: " + strconv.Itoa(counter)
}
