// PKGPATH: gno.land/r/test/tasks
package tasks

import (
	"testing"

	shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
)

const op address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

func main(cur realm) {
	println(shingle.Render("tasks"))
	println("----")

	testing.SetRealm(testing.NewUserRealm(op))
	a := shingle.RequestDraft(cross(cur), "gno.land/r/demo/a")
	b := shingle.RequestDraft(cross(cur), "gno.land/r/demo/b_c")
	c := shingle.RequestDraft(cross(cur), "gno.land/r/demo/c")
	shingle.ClaimTask(cross(cur), a)
	shingle.CompleteDraft(cross(cur), a, "A", "Realm A.", "x\tread\tX\t-\tRead x.")
	shingle.ClaimTask(cross(cur), b)
	shingle.FailTask(cross(cur), b, "model said \"no\"")
	shingle.CancelTask(cross(cur), c)
	shingle.RequestDraft(cross(cur), "gno.land/r/demo/d")

	println(shingle.Render("tasks"))
	println("----")
	println(shingle.TaskJSON(b))
	println(shingle.ListTasksJSON(1, 2))
}

// Output:
// # Task board
//
// No tasks yet.
//
// ----
// # Task board
//
// | ID | State | Realm | Updated height |
// | --- | --- | --- | --- |
// | 4 | SUBMITTED | gno\.land/r/demo/d | 123 |
// | 3 | CANCELED | gno\.land/r/demo/c | 123 |
// | 2 | FAILED | gno\.land/r/demo/b\_c | 123 |
// | 1 | COMPLETED | gno\.land/r/demo/a | 123 |
//
// ----
// {"id":2,"skill":"draft_card","input":"gno.land/r/demo/b_c","state":"TASK_STATE_FAILED","result":"","reason":"model said \"no\"","createdHeight":123,"updatedHeight":123}
// [{"id":3,"skill":"draft_card","input":"gno.land/r/demo/c","state":"TASK_STATE_CANCELED","result":"","reason":"canceled by operator","createdHeight":123,"updatedHeight":123},{"id":2,"skill":"draft_card","input":"gno.land/r/demo/b_c","state":"TASK_STATE_FAILED","result":"","reason":"model said \"no\"","createdHeight":123,"updatedHeight":123}]
