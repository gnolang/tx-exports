// PKGPATH: gno.land/r/test/taskpaths
package taskpaths

import "gno.land/p/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"

const owner address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

// Every non-trivial A2A path through INPUT_REQUIRED, AUTH_REQUIRED and
// REJECTED, ending with what the book reports.
func main() {
	paths := [][]shingle.State{
		{shingle.Working, shingle.InputRequired, shingle.Working, shingle.Completed},
		{shingle.Working, shingle.InputRequired, shingle.Failed},
		{shingle.Working, shingle.InputRequired, shingle.Rejected},
		{shingle.Working, shingle.InputRequired, shingle.Canceled},
		{shingle.Working, shingle.AuthRequired, shingle.Working, shingle.Completed},
		{shingle.Working, shingle.AuthRequired, shingle.Failed},
		{shingle.Working, shingle.AuthRequired, shingle.Rejected},
		{shingle.Working, shingle.AuthRequired, shingle.Canceled},
		{shingle.Rejected},
		{shingle.Working, shingle.Rejected},
	}
	tb := shingle.NewTaskBook(len(paths))
	for _, path := range paths {
		id := tb.Submit(owner, "draft_card", "in", 1)
		line := "SUBMITTED"
		for i, s := range path {
			tb.Transition(id, s, "", "", int64(2+i))
			line += " -> " + string(s)[len("TASK_STATE_"):]
		}
		t, _ := tb.Get(id)
		println(line, "| terminal:", tb.IsTerminal(t.State))
	}
	// all ten are terminal, so ten new slots are free
	for i := 0; i < len(paths); i++ {
		tb.Submit(owner, "draft_card", "in", 9)
	}
	println("slots freed: ok")

	// terminal states stay absorbing
	println(panicMsg(func() { tb.Transition(9, shingle.Working, "", "", 10) }))
	println(panicMsg(func() { tb.Transition(3, shingle.Failed, "", "", 10) }))
}

func panicMsg(f func()) (msg string) {
	defer func() {
		if r := recover(); r != nil {
			msg = r.(string)
		}
	}()
	f()
	return "no panic"
}

// Output:
// SUBMITTED -> WORKING -> INPUT_REQUIRED -> WORKING -> COMPLETED | terminal: true
// SUBMITTED -> WORKING -> INPUT_REQUIRED -> FAILED | terminal: true
// SUBMITTED -> WORKING -> INPUT_REQUIRED -> REJECTED | terminal: true
// SUBMITTED -> WORKING -> INPUT_REQUIRED -> CANCELED | terminal: true
// SUBMITTED -> WORKING -> AUTH_REQUIRED -> WORKING -> COMPLETED | terminal: true
// SUBMITTED -> WORKING -> AUTH_REQUIRED -> FAILED | terminal: true
// SUBMITTED -> WORKING -> AUTH_REQUIRED -> REJECTED | terminal: true
// SUBMITTED -> WORKING -> AUTH_REQUIRED -> CANCELED | terminal: true
// SUBMITTED -> REJECTED | terminal: true
// SUBMITTED -> WORKING -> REJECTED | terminal: true
// slots freed: ok
// illegal transition TASK_STATE_REJECTED -> TASK_STATE_WORKING
// illegal transition TASK_STATE_REJECTED -> TASK_STATE_FAILED
