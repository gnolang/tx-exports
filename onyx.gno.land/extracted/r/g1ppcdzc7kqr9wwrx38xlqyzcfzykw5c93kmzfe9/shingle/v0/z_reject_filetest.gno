// PKGPATH: gno.land/r/test/reject
package reject

import (
	"testing"

	shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
)

const op address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

// REJECTED from SUBMITTED and from WORKING; terminal tasks cannot be
// rejected; a rejected path can be requested again.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(op))
	a := shingle.RequestDraft(cross(cur), "gno.land/r/demo/reja")
	b := shingle.RequestDraft(cross(cur), "gno.land/r/demo/rejb")
	shingle.ClaimTask(cross(cur), b)
	shingle.RejectTask(cross(cur), a, "not a realm")
	shingle.RejectTask(cross(cur), b, "no exported functions")
	println(shingle.TaskJSON(a))
	println(shingle.TaskJSON(b))
	println(revive(func() { shingle.RejectTask(cross(cur), a, "again") }))
	println("new id", shingle.RequestDraft(cross(cur), "gno.land/r/demo/reja"))
	println(shingle.Render("tasks"))
}

// Output:
// {"id":1,"skill":"draft_card","input":"gno.land/r/demo/reja","state":"TASK_STATE_REJECTED","result":"","reason":"not a realm","createdHeight":123,"updatedHeight":123}
// {"id":2,"skill":"draft_card","input":"gno.land/r/demo/rejb","state":"TASK_STATE_REJECTED","result":"","reason":"no exported functions","createdHeight":123,"updatedHeight":123}
// shingle: only a SUBMITTED or WORKING task can be rejected
// new id 3
// # Task board
//
// | ID | State | Realm | Updated height |
// | --- | --- | --- | --- |
// | 3 | SUBMITTED | gno\.land/r/demo/reja | 123 |
// | 2 | REJECTED | gno\.land/r/demo/rejb | 123 |
// | 1 | REJECTED | gno\.land/r/demo/reja | 123 |
