// Package nubiacheck1 is a throwaway realm for checking how a deployment
// prepared by Nubia is handled on the Onyx testnet. It holds one counter and
// no coins. See docs/onyx-deploy-test/PLAN.md.
package nubiacheck1

import "strconv"

var count int

// Incr adds one and returns the new count. Anyone may call it.
func Incr(cur realm) int {
	count++
	return count
}

// Count returns the current count.
func Count() int {
	return count
}

func Render(_ string) string {
	return "nubiacheck1 count: " + strconv.Itoa(count) + "\n"
}
