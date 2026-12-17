// PKGPATH: gno.land/r/test/dailycap
package dailycap

import (
	"strconv"
	"testing"
	"time"

	shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
)

const op address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

// RequestDraft: max 5 new requests per UTC day.
// Test block time starts at 1234567890 (day 14288); the next UTC day
// starts 1710 s later, i.e. 342 heights at 5 s per height.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(op))
	for i := 0; i < 5; i++ {
		shingle.RequestDraft(cross(cur), "gno.land/r/demo/cap"+strconv.Itoa(i))
	}
	println("5 requests ok, day", time.Now().Unix()/86400)
	println(revive(func() { shingle.RequestDraft(cross(cur), "gno.land/r/demo/cap5") }))

	// A duplicate of an open request is not a new request: still allowed.
	println("dup id", shingle.RequestDraft(cross(cur), "gno.land/r/demo/cap3"))
	println(shingle.Stats()[:70])

	// A refused call does not move the counters (they move only after
	// every check passes), so operatorWritesToday stays 6 below.

	// last second of the day: still capped
	testing.SkipHeights(341)
	testing.SetRealm(testing.NewUserRealm(op))
	println("day", time.Now().Unix()/86400)
	println(revive(func() { shingle.RequestDraft(cross(cur), "gno.land/r/demo/cap5") }))
	println(shingle.Stats()[:70])

	// first block of the next UTC day: counters read 0, then count again
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(op))
	println("day", time.Now().Unix()/86400)
	println(shingle.Stats()[:70])
	println("new id", shingle.RequestDraft(cross(cur), "gno.land/r/demo/cap5"))
	println(shingle.Stats()[:70])
}

// Output:
// 5 requests ok, day 14288
// shingle: daily request cap reached
// dup id 4
// {"drafts":0,"approved":0,"requestsToday":5,"operatorWritesToday":6,"ta
// day 14288
// shingle: daily request cap reached
// {"drafts":0,"approved":0,"requestsToday":5,"operatorWritesToday":6,"ta
// day 14289
// {"drafts":0,"approved":0,"requestsToday":0,"operatorWritesToday":0,"ta
// new id 6
// {"drafts":0,"approved":0,"requestsToday":1,"operatorWritesToday":1,"ta
