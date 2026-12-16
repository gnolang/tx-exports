package shingle

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = address("g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9")
	bob   = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
)

// bookAt returns a book with one task moved along path; it returns the id.
func bookAt(path ...State) (*TaskBook, uint64) {
	tb := NewTaskBook(10)
	id := tb.Submit(alice, "draft_card", "in", 1)
	for i, s := range path {
		tb.Transition(id, s, "", "", int64(2+i))
	}
	return tb, id
}

func TestStateValues(t *testing.T) {
	uassert.Equal(t, "TASK_STATE_SUBMITTED", string(Submitted))
	uassert.Equal(t, "TASK_STATE_WORKING", string(Working))
	uassert.Equal(t, "TASK_STATE_INPUT_REQUIRED", string(InputRequired))
	uassert.Equal(t, "TASK_STATE_AUTH_REQUIRED", string(AuthRequired))
	uassert.Equal(t, "TASK_STATE_COMPLETED", string(Completed))
	uassert.Equal(t, "TASK_STATE_FAILED", string(Failed))
	uassert.Equal(t, "TASK_STATE_CANCELED", string(Canceled))
	uassert.Equal(t, "TASK_STATE_REJECTED", string(Rejected))
}

func TestSubmitAndGet(t *testing.T) {
	tb := NewTaskBook(5)
	id1 := tb.Submit(alice, "draft_card", "gno.land/r/gnoland/wugnot", 7)
	id2 := tb.Submit(bob, "draft_card", "x", 8)
	uassert.Equal(t, uint64(1), id1)
	uassert.Equal(t, uint64(2), id2)

	got, ok := tb.Get(id1)
	urequire.True(t, ok)
	uassert.Equal(t, uint64(1), got.ID)
	uassert.Equal(t, "draft_card", got.Skill)
	uassert.Equal(t, "gno.land/r/gnoland/wugnot", got.Input)
	uassert.Equal(t, alice, got.Owner)
	eqState(t, Submitted, got.State)
	uassert.Equal(t, int64(7), got.CreatedHeight)
	uassert.Equal(t, int64(7), got.UpdatedHeight)

	_, ok = tb.Get(99)
	uassert.False(t, ok)
}

func TestGetReturnsCopy(t *testing.T) {
	tb, id := bookAt()
	got, _ := tb.Get(id)
	got.State = Completed
	again, _ := tb.Get(id)
	eqState(t, Submitted, again.State)
}

func TestSubmitInputTooLong(t *testing.T) {
	tb := NewTaskBook(5)
	uassert.NotPanics(t, cur, func() { tb.Submit(alice, "s", strings.Repeat("a", 2048), 1) })
	uassert.PanicsWithMessage(t, cur, "shingle: task input longer than 2048 bytes", func() {
		tb.Submit(alice, "s", strings.Repeat("a", 2049), 1)
	})
}

func TestSubmitMaxOpen(t *testing.T) {
	tb := NewTaskBook(2)
	id := tb.Submit(alice, "s", "", 1)
	tb.Submit(alice, "s", "", 1)
	uassert.PanicsWithMessage(t, cur, "shingle: too many open tasks (max 2)", func() { tb.Submit(alice, "s", "", 1) })

	// a non-terminal move keeps the slot taken
	tb.Transition(id, Working, "", "", 2)
	uassert.PanicsWithMessage(t, cur, "shingle: too many open tasks (max 2)", func() { tb.Submit(alice, "s", "", 2) })

	// a terminal move frees it
	tb.Transition(id, Completed, "ok", "", 3)
	uassert.NotPanics(t, cur, func() { tb.Submit(alice, "s", "", 3) })
	uassert.PanicsWithMessage(t, cur, "shingle: too many open tasks (max 2)", func() { tb.Submit(alice, "s", "", 3) })
}

func TestSubmitMaxOpenZero(t *testing.T) {
	tb := NewTaskBook(0)
	uassert.PanicsWithMessage(t, cur, "shingle: too many open tasks (max 0)", func() { tb.Submit(alice, "s", "", 1) })
}

func TestAllowedTransitions(t *testing.T) {
	cases := []struct {
		path []State
	}{
		{[]State{Working}},
		{[]State{Canceled}},
		{[]State{Rejected}},
		{[]State{Working, Completed}},
		{[]State{Working, Failed}},
		{[]State{Working, Canceled}},
		{[]State{Working, InputRequired}},
		{[]State{Working, AuthRequired}},
		{[]State{Working, InputRequired, Working}},
		{[]State{Working, InputRequired, Canceled}},
		{[]State{Working, AuthRequired, Working}},
		{[]State{Working, AuthRequired, Canceled}},
		{[]State{Working, Rejected}},
		{[]State{Working, InputRequired, Failed}},
		{[]State{Working, InputRequired, Rejected}},
		{[]State{Working, AuthRequired, Failed}},
		{[]State{Working, AuthRequired, Rejected}},
	}
	for _, c := range cases {
		var tb *TaskBook
		var id uint64
		uassert.NotPanics(t, cur, func() { tb, id = bookAt(c.path...) })
		got, _ := tb.Get(id)
		last := c.path[len(c.path)-1]
		eqState(t, last, got.State)
		uassert.Equal(t, int64(1+len(c.path)), got.UpdatedHeight)
		uassert.Equal(t, int64(1), got.CreatedHeight)
	}
}

func TestTransitionRecordsResultAndReason(t *testing.T) {
	tb, id := bookAt(Working)
	tb.Transition(id, Failed, "partial", "model timeout", 9)
	got, _ := tb.Get(id)
	uassert.Equal(t, "partial", got.Result)
	uassert.Equal(t, "model timeout", got.Reason)
	uassert.Equal(t, int64(9), got.UpdatedHeight)
}

func TestIllegalTransitions(t *testing.T) {
	all := []State{Submitted, Working, InputRequired, AuthRequired, Completed, Failed, Canceled, Rejected}
	allowed := map[State][]State{
		Submitted:     {Working, Canceled, Rejected},
		Working:       {Completed, Failed, Canceled, Rejected, InputRequired, AuthRequired},
		InputRequired: {Working, Canceled, Failed, Rejected},
		AuthRequired:  {Working, Canceled, Failed, Rejected},
	}
	// how to reach each state from SUBMITTED
	reach := map[State][]State{
		Submitted:     {},
		Working:       {Working},
		InputRequired: {Working, InputRequired},
		AuthRequired:  {Working, AuthRequired},
		Completed:     {Working, Completed},
		Failed:        {Working, Failed},
		Canceled:      {Canceled},
		Rejected:      {Rejected},
	}
	checked := 0
	for _, from := range all {
		for _, to := range all {
			if contains(allowed[from], to) {
				continue
			}
			tb, id := bookAt(reach[from]...)
			msg := "illegal transition " + string(from) + " -> " + string(to)
			uassert.PanicsWithMessage(t, cur, msg, func() { tb.Transition(id, to, "", "", 50) })
			got, _ := tb.Get(id)
			eqState(t, from, got.State, "state must not change on "+msg)
			checked++
		}
	}
	// 64 pairs minus 17 allowed; terminal states allow nothing
	uassert.Equal(t, 47, checked)
}

func TestTransitionUnknownState(t *testing.T) {
	tb, id := bookAt()
	uassert.PanicsWithMessage(t, cur, "illegal transition TASK_STATE_SUBMITTED -> bogus", func() {
		tb.Transition(id, State("bogus"), "", "", 2)
	})
}

func TestTransitionUnknownTask(t *testing.T) {
	tb := NewTaskBook(5)
	uassert.PanicsWithMessage(t, cur, "shingle: task 42 not found", func() { tb.Transition(42, Working, "", "", 1) })
}

func TestCancelByOwner(t *testing.T) {
	for _, path := range [][]State{{}, {Working}, {Working, InputRequired}, {Working, AuthRequired}} {
		tb, id := bookAt(path...)
		tb.Cancel(id, alice, 20)
		got, _ := tb.Get(id)
		eqState(t, Canceled, got.State)
		uassert.Equal(t, "canceled by owner", got.Reason)
		uassert.Equal(t, int64(20), got.UpdatedHeight)
	}
}

func TestCancelNotOwner(t *testing.T) {
	tb, id := bookAt()
	uassert.PanicsWithMessage(t, cur, "shingle: only the task owner can cancel", func() { tb.Cancel(id, bob, 2) })
	got, _ := tb.Get(id)
	eqState(t, Submitted, got.State)
}

func TestCancelTerminal(t *testing.T) {
	tb, id := bookAt(Working, Completed)
	uassert.PanicsWithMessage(t, cur, "illegal transition TASK_STATE_COMPLETED -> TASK_STATE_CANCELED", func() {
		tb.Cancel(id, alice, 9)
	})
}

func TestCancelUnknownTask(t *testing.T) {
	tb := NewTaskBook(5)
	uassert.PanicsWithMessage(t, cur, "shingle: task 3 not found", func() { tb.Cancel(3, alice, 1) })
}

func TestCancelFreesOpenSlot(t *testing.T) {
	tb := NewTaskBook(1)
	id := tb.Submit(alice, "s", "", 1)
	tb.Cancel(id, alice, 2)
	uassert.NotPanics(t, cur, func() { tb.Submit(alice, "s", "", 3) })
}

func TestListNewestFirst(t *testing.T) {
	tb := NewTaskBook(100)
	for i := 0; i < 12; i++ { // 12 > 9 checks zero-padded key ordering
		tb.Submit(alice, "s", "", int64(i))
	}
	got := tb.List(0, 3)
	urequire.Equal(t, 3, len(got))
	uassert.Equal(t, uint64(12), got[0].ID)
	uassert.Equal(t, uint64(11), got[1].ID)
	uassert.Equal(t, uint64(10), got[2].ID)

	got = tb.List(10, 5)
	urequire.Equal(t, 2, len(got))
	uassert.Equal(t, uint64(2), got[0].ID)
	uassert.Equal(t, uint64(1), got[1].ID)

	uassert.Equal(t, 0, len(tb.List(12, 5)))
	uassert.Equal(t, 0, len(tb.List(0, 0)))
	uassert.Equal(t, 0, len(tb.List(0, -1)))
	uassert.Equal(t, 3, len(tb.List(-5, 3)))
}

func TestListLimitCapped(t *testing.T) {
	tb := NewTaskBook(100)
	for i := 0; i < 60; i++ {
		tb.Submit(alice, "s", "", 1)
	}
	got := tb.List(0, 1000)
	uassert.Equal(t, 50, len(got))
	uassert.Equal(t, uint64(60), got[0].ID)
	uassert.Equal(t, uint64(11), got[49].ID)
}

func TestCountByState(t *testing.T) {
	tb := NewTaskBook(10)
	a := tb.Submit(alice, "s", "", 1)
	b := tb.Submit(alice, "s", "", 1)
	c := tb.Submit(alice, "s", "", 1)
	tb.Submit(alice, "s", "", 1)
	tb.Transition(a, Working, "", "", 2)
	tb.Transition(a, Completed, "", "", 3)
	tb.Transition(b, Rejected, "", "", 2)
	tb.Cancel(c, alice, 2)

	counts := tb.CountByState()
	uassert.Equal(t, 8, len(counts))
	uassert.Equal(t, 1, counts[Submitted])
	uassert.Equal(t, 0, counts[Working])
	uassert.Equal(t, 1, counts[Completed])
	uassert.Equal(t, 1, counts[Rejected])
	uassert.Equal(t, 1, counts[Canceled])
	uassert.Equal(t, 0, counts[Failed])

	// returned map is a copy
	counts[Submitted] = 99
	uassert.Equal(t, 1, tb.CountByState()[Submitted])
}

func TestIsTerminal(t *testing.T) {
	tb := NewTaskBook(1)
	for _, s := range []State{Completed, Failed, Canceled, Rejected} {
		uassert.True(t, tb.IsTerminal(s), string(s))
	}
	for _, s := range []State{Submitted, Working, InputRequired, AuthRequired} {
		uassert.False(t, tb.IsTerminal(s), string(s))
	}
}

func contains(ss []State, s State) bool {
	for _, x := range ss {
		if x == s {
			return true
		}
	}
	return false
}

func eqState(t *testing.T, want, got State, msgs ...string) {
	t.Helper()
	uassert.Equal(t, string(want), string(got), msgs...)
}

// R1 #10: Submit validates skill and owner.
func TestSubmitValidates(t *testing.T) {
	tb := NewTaskBook(5)
	uassert.PanicsWithMessage(t, cur, "shingle: task skill is required", func() { tb.Submit(alice, "", "x", 1) })
	uassert.PanicsWithMessage(t, cur, "shingle: task skill longer than 64 bytes", func() {
		tb.Submit(alice, strings.Repeat("s", 65), "x", 1)
	})
	uassert.NotPanics(t, cur, func() { tb.Submit(alice, strings.Repeat("s", 64), "x", 1) })
	for _, owner := range []address{"", "g1nope", address("x" + alice.String()[1:])} {
		uassert.PanicsWithMessage(t, cur, "shingle: task owner is not a valid address", func() {
			tb.Submit(owner, "s", "x", 1)
		}, owner.String())
	}
	uassert.Equal(t, 1, tb.CountByState()[Submitted], "refused submits leave no task")
}

// R1 #10: result and reason are capped at 512 bytes; a refused transition
// changes nothing.
func TestTransitionCaps(t *testing.T) {
	tb, id := bookAt(Working)
	uassert.PanicsWithMessage(t, cur, "shingle: task result longer than 512 bytes", func() {
		tb.Transition(id, Completed, strings.Repeat("r", 513), "", 3)
	})
	uassert.PanicsWithMessage(t, cur, "shingle: task reason longer than 512 bytes", func() {
		tb.Transition(id, Failed, "", strings.Repeat("r", 513), 3)
	})
	got, _ := tb.Get(id)
	eqState(t, Working, got.State)
	tb.Transition(id, Completed, strings.Repeat("r", 512), strings.Repeat("r", 512), 3)
	got, _ = tb.Get(id)
	uassert.Equal(t, 512, len(got.Result))
}

// Terminal states free the open slot, whichever path led there.
func TestNewTerminalPathsFreeSlot(t *testing.T) {
	for _, path := range [][]State{
		{Working, Rejected}, {Working, InputRequired, Failed}, {Working, AuthRequired, Rejected},
	} {
		tb := NewTaskBook(1)
		id := tb.Submit(alice, "s", "", 1)
		for i, s := range path {
			tb.Transition(id, s, "", "", int64(2+i))
		}
		uassert.NotPanics(t, cur, func() { tb.Submit(alice, "s", "", 9) })
	}
}
