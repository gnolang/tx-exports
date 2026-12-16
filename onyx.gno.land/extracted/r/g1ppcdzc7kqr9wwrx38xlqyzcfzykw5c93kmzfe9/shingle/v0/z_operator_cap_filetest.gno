// PKGPATH: gno.land/r/test/opcap
package opcap

import (
	"testing"
	"time"

	shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
)

const op address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

// All operator writes together: max 60 per UTC day. Duplicate RequestDraft
// calls are operator writes too (they cost a service tx).
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(op))
	id := shingle.RequestDraft(cross(cur), "gno.land/r/demo/opcap")
	for i := 0; i < 58; i++ {
		shingle.RequestDraft(cross(cur), "gno.land/r/demo/opcap")
	}
	shingle.ClaimTask(cross(cur), id)
	println("60 writes ok, day", time.Now().Unix()/86400)
	println(shingle.Stats()[:70])
	for _, f := range []func(){
		func() { shingle.RequestDraft(cross(cur), "gno.land/r/demo/other") },
		func() { shingle.FailTask(cross(cur), id, "x") },
		func() { shingle.CancelTask(cross(cur), id) },
	} {
		println(revive(f))
	}

	// last second of the day: still capped
	testing.SkipHeights(341)
	testing.SetRealm(testing.NewUserRealm(op))
	println("day", time.Now().Unix()/86400, revive(func() { shingle.FailTask(cross(cur), id, "x") }))

	// next UTC day
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(op))
	println("day", time.Now().Unix()/86400)
	println(shingle.Stats()[:70])
	shingle.FailTask(cross(cur), id, "model down")
	println(shingle.Stats()[:70])
}

// Output:
// 60 writes ok, day 14288
// {"drafts":0,"approved":0,"requestsToday":1,"operatorWritesToday":60,"t
// shingle: daily operator write cap reached
// shingle: daily operator write cap reached
// shingle: daily operator write cap reached
// day 14288 shingle: daily operator write cap reached
// day 14289
// {"drafts":0,"approved":0,"requestsToday":0,"operatorWritesToday":0,"ta
// {"drafts":0,"approved":0,"requestsToday":0,"operatorWritesToday":1,"ta
