// PKGPATH: gno.land/r/test/maxopendays
package maxopendays

import (
	"strconv"
	"testing"
	"time"

	shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
)

const op address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

// Open tasks carry over between UTC days: with 5 requests a day, the
// 100-open-task limit is reached on day 20, and the daily reset does not
// free any slot. Only a terminal transition does.
func main(cur realm) {
	start := time.Now().Unix() / 86400
	n := 0
	for day := 0; day < 20; day++ {
		testing.SetRealm(testing.NewUserRealm(op))
		for i := 0; i < 5; i++ {
			shingle.RequestDraft(cross(cur), "gno.land/r/demo/open"+strconv.Itoa(n))
			n++
		}
		testing.SkipHeights(86400 / 5)
	}
	testing.SetRealm(testing.NewUserRealm(op))
	println("days passed:", time.Now().Unix()/86400-start, "open:", n)
	println(revive(func() { shingle.RequestDraft(cross(cur), "gno.land/r/demo/open100") }))

	// one more day: daily cap resets, open limit does not
	testing.SkipHeights(86400 / 5)
	testing.SetRealm(testing.NewUserRealm(op))
	println(revive(func() { shingle.RequestDraft(cross(cur), "gno.land/r/demo/open100") }))

	// ending one task frees exactly one slot
	shingle.RejectTask(cross(cur), 1, "stale")
	println("new id", shingle.RequestDraft(cross(cur), "gno.land/r/demo/open100"))
	println(revive(func() { shingle.RequestDraft(cross(cur), "gno.land/r/demo/open101") }))
}

// Output:
// days passed: 20 open: 100
// shingle: too many open tasks (max 100)
// shingle: too many open tasks (max 100)
// new id 101
// shingle: too many open tasks (max 100)
