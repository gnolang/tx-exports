package shingle

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
)

// State is an A2A v1.0 task state.
type State string

const (
	Submitted     State = "TASK_STATE_SUBMITTED"
	Working       State = "TASK_STATE_WORKING"
	InputRequired State = "TASK_STATE_INPUT_REQUIRED"
	AuthRequired  State = "TASK_STATE_AUTH_REQUIRED"
	Completed     State = "TASK_STATE_COMPLETED"
	Failed        State = "TASK_STATE_FAILED"
	Canceled      State = "TASK_STATE_CANCELED"
	Rejected      State = "TASK_STATE_REJECTED"
)

const (
	MaxTaskInput  = 2048
	MaxTaskResult = 512
	MaxTaskReason = 512
	MaxListLimit  = 50
)

var allStates = []State{Submitted, Working, InputRequired, AuthRequired, Completed, Failed, Canceled, Rejected}

// Task is one A2A task. The package never reads the chain: heights and
// addresses are passed in by the realm.
type Task struct {
	ID            uint64
	Skill, Input  string
	Owner         address
	State         State
	Result        string
	Reason        string
	CreatedHeight int64
	UpdatedHeight int64
}

// TaskBook stores tasks in an AVL tree keyed by zero-padded id.
type TaskBook struct {
	tasks   *avl.Tree // key: zero-padded id -> *Task
	lastID  uint64
	maxOpen int
	open    int
	counts  map[State]int
}

// NewTaskBook returns an empty book that allows at most maxOpen
// non-terminal tasks at a time.
func NewTaskBook(maxOpen int) *TaskBook {
	return &TaskBook{
		tasks:   avl.NewTree(),
		maxOpen: maxOpen,
		counts:  map[State]int{},
	}
}

func isTerminal(s State) bool {
	switch s {
	case Completed, Failed, Canceled, Rejected:
		return true
	}
	return false
}

// IsTerminal reports whether no transition can leave s.
func (tb *TaskBook) IsTerminal(s State) bool {
	return isTerminal(s)
}

// canTransition is the A2A lifecycle. Terminal states (COMPLETED, FAILED,
// CANCELED, REJECTED) have no way out.
func canTransition(from, to State) bool {
	switch from {
	case Submitted:
		return to == Working || to == Canceled || to == Rejected
	case Working:
		return to == Completed || to == Failed || to == Canceled || to == Rejected ||
			to == InputRequired || to == AuthRequired
	case InputRequired, AuthRequired:
		return to == Working || to == Canceled || to == Failed || to == Rejected
	}
	return false
}

// Submit adds a SUBMITTED task and returns its id (ids start at 1). skill
// must be 1 to MaxSkillID bytes and owner a valid address.
func (tb *TaskBook) Submit(owner address, skill, input string, height int64) uint64 {
	required("task skill", skill)
	maxLen("task skill", skill, MaxSkillID)
	if !owner.IsValid() {
		panic("shingle: task owner is not a valid address")
	}
	if len(input) > MaxTaskInput {
		panic("shingle: task input longer than " + strconv.Itoa(MaxTaskInput) + " bytes")
	}
	if tb.open >= tb.maxOpen {
		panic("shingle: too many open tasks (max " + strconv.Itoa(tb.maxOpen) + ")")
	}
	tb.lastID++
	t := &Task{
		ID:            tb.lastID,
		Skill:         skill,
		Input:         input,
		Owner:         owner,
		State:         Submitted,
		CreatedHeight: height,
		UpdatedHeight: height,
	}
	tb.tasks.Set(taskKey(t.ID), t)
	tb.open++
	tb.counts[Submitted]++
	return t.ID
}

// Get returns a copy of task id.
func (tb *TaskBook) Get(id uint64) (Task, bool) {
	t := tb.get(id)
	if t == nil {
		return Task{}, false
	}
	return *t, true
}

// Transition moves task id to state to, recording result and reason (each
// at most 512 bytes).
func (tb *TaskBook) Transition(id uint64, to State, result, reason string, height int64) {
	maxLen("task result", result, MaxTaskResult)
	maxLen("task reason", reason, MaxTaskReason)
	t := tb.mustGet(id)
	tb.move(t, to, height)
	t.Result = result
	t.Reason = reason
}

// Cancel moves task id to CANCELED. Only the task's owner may cancel.
func (tb *TaskBook) Cancel(id uint64, by address, height int64) {
	t := tb.mustGet(id)
	if by != t.Owner {
		panic("shingle: only the task owner can cancel")
	}
	tb.move(t, Canceled, height)
	t.Reason = "canceled by owner"
}

// List returns up to limit tasks, newest first, skipping offset tasks.
// limit is capped at 50.
func (tb *TaskBook) List(offset, limit int) []Task {
	if limit > MaxListLimit {
		limit = MaxListLimit
	}
	if offset < 0 {
		offset = 0
	}
	out := []Task{}
	if limit <= 0 {
		return out
	}
	tb.tasks.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, *(v.(*Task)))
		return false
	})
	return out
}

// CountByState returns the number of tasks in each of the eight states.
func (tb *TaskBook) CountByState() map[State]int {
	out := map[State]int{}
	for _, s := range allStates {
		out[s] = tb.counts[s]
	}
	return out
}

func (tb *TaskBook) move(t *Task, to State, height int64) {
	if !canTransition(t.State, to) {
		panic("illegal transition " + string(t.State) + " -> " + string(to))
	}
	if isTerminal(to) {
		tb.open--
	}
	tb.counts[t.State]--
	tb.counts[to]++
	t.State = to
	t.UpdatedHeight = height
}

func (tb *TaskBook) get(id uint64) *Task {
	v := tb.tasks.Get(taskKey(id))
	if v == nil {
		return nil
	}
	return v.(*Task)
}

func (tb *TaskBook) mustGet(id uint64) *Task {
	t := tb.get(id)
	if t == nil {
		panic("shingle: task " + strconv.FormatUint(id, 10) + " not found")
	}
	return t
}

func taskKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}
