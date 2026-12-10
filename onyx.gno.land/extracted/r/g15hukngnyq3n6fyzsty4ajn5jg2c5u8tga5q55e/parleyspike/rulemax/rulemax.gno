// Package rulemax is a spike rule: it says yes to amounts of 100 or less,
// and counts how many times it was asked (its own state).
package rulemax

import (
	"gno.land/r/g15hukngnyq3n6fyzsty4ajn5jg2c5u8tga5q55e/parleyspike/board"
)

var calls int

func Check(requestID uint64, filler address, amount int64) bool {
	calls++
	return amount <= 100
}

// Setup registers this realm's rule with the board.
func Setup(cur realm) {
	board.Register(cross(cur), Check)
}

func Calls() int { return calls }

func Render(_ string) string { return "asked " + itoa(calls) + " times" }

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	s := ""
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}
