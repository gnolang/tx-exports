// PKGPATH: gno.land/r/test/evilconsumer2
package evilconsumer2

// A consumer that ignores everything: it never checks IsSealed, has no result
// to check, and even tries to recover from a failed Authorize. The panic of the
// cross-realm call aborts the whole transaction, so the payout line never runs
// and the deferred recover is never called.

import (
	"testing"

	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
)

const rootA = "1111111111111111111111111111111111111111111111111111111111111111"
const rootB = "2222222222222222222222222222222222222222222222222222222222222222"

func main(cur realm) {
	// this realm seals its own account (it is its own caller) and waits for finality
	coalseal.SealWithKey(cross(cur), rootA, rootB)
	testing.SkipHeights(40)
	if !coalseal.IsSealed(cur.Address()) {
		println("fail: not final")
	}
	defer func() {
		r := recover()
		println("fail: the consumer recovered from a cross-realm panic:", r)
	}()
	coalseal.Authorize(cross(cur), cur.Address(), 0, "pay:everything", make([]byte, 33152))
	println("fail: the consumer continued past Authorize and would pay")
}

// Error:
// lamport signature rejected: SHA-256 tree: root mismatch
