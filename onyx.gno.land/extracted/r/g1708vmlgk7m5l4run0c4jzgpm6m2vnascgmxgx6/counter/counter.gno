// Package counter is a minimal smoke-test realm (the canonical gno.land
// counter example), used to prove the deploy pipeline end-to-end before
// deploying the real questboard realm.
package counter

import "strconv"

var counter int

func Increment(_ realm) int {
	counter++
	return counter
}

func Render(_ string) string {
	return strconv.Itoa(counter)
}
