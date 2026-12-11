// Package counter is a minimal realm that keeps a single shared counter.
//
// Anyone can increment or decrement it. The value can never go below zero.
package counter

import (
	"chain"
	"strconv"
)

var count int

// Increment adds one to the counter and returns the new value.
func Increment(cur realm) int {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	count++
	chain.Emit("CounterChanged", "value", strconv.Itoa(count))
	return count
}

// Decrement subtracts one from the counter and returns the new value.
// It panics if the counter is already zero.
func Decrement(cur realm) int {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if count == 0 {
		panic("counter cannot go below zero")
	}
	count--
	chain.Emit("CounterChanged", "value", strconv.Itoa(count))
	return count
}

// Value returns the current counter value. It is a read-only query.
func Value() int {
	return count
}

// Render returns a Markdown view of the realm for gnoweb and GnoLens.
func Render(_ string) string {
	return "# Counter\n\nCurrent value: **" + strconv.Itoa(count) + "**\n"
}
