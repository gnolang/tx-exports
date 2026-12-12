// Package errand gives a realm an A2A-style task inbox.
//
// A realm declares what it can do in a Card: a list of skills, each with a
// typed input. Callers submit tasks against a skill; the input is checked
// against the skill's fields on chain, before anything is stored. The task
// then moves through the A2A task lifecycle (submitted, working,
// input-required, completed, failed, canceled, rejected), and the Inbox
// refuses every transition the lifecycle does not allow, or that the caller
// is not entitled to make.
//
// A /p/ package cannot declare crossing functions, so the realm keeps the
// Inbox in a package variable and exposes thin crossing wrappers that pass
// their realm value on: inbox.Submit(0, cur, ...). The Inbox reads the
// caller from cur.Previous() and moves the coins of priced skills with
// cur. See the README of the errand repository for the wrapper template
// and the realm interface the A2A bridge expects.
//
// Two kinds of skills:
//
//   - async skills are claimed and finished by allow-listed workers (for
//     example an AI agent that reads the chain through gnomcp);
//   - sync skills are finished by the realm itself, inside the same
//     transaction as the submission, with Settle or SettleFailed.
package errand

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// State is a task state. The values follow the A2A protocol; Wire returns
// the A2A v1.0 enum name.
type State string

const (
	StateSubmitted     State = "submitted"
	StateWorking       State = "working"
	StateInputRequired State = "input-required"
	StateCompleted     State = "completed"
	StateFailed        State = "failed"
	StateCanceled      State = "canceled"
	StateRejected      State = "rejected"
)

// Terminal reports whether no further transition is possible.
func (s State) Terminal() bool {
	switch s {
	case StateCompleted, StateFailed, StateCanceled, StateRejected:
		return true
	}
	return false
}

// Wire returns the A2A v1.0 name of the state, e.g. TASK_STATE_WORKING.
func (s State) Wire() string {
	switch s {
	case StateSubmitted:
		return "TASK_STATE_SUBMITTED"
	case StateWorking:
		return "TASK_STATE_WORKING"
	case StateInputRequired:
		return "TASK_STATE_INPUT_REQUIRED"
	case StateCompleted:
		return "TASK_STATE_COMPLETED"
	case StateFailed:
		return "TASK_STATE_FAILED"
	case StateCanceled:
		return "TASK_STATE_CANCELED"
	case StateRejected:
		return "TASK_STATE_REJECTED"
	}
	return "TASK_STATE_UNSPECIFIED"
}

// Size limits, in bytes.
const (
	MaxInputBytes  = 4096
	MaxResultBytes = 8192
	MaxNoteBytes   = 1024
	MaxRefBytes    = 128
)

// A ref is unique per requester: Submit refuses a ref the requester already
// used, so a client that retries a submission cannot create a second task,
// and it can find the first one with TaskByRef.

// MaxOpenPerRequester caps the async tasks one requester can have open
// (submitted, working or input-required) at once, so one caller cannot
// flood the queue.
const MaxOpenPerRequester = 10

// Change is one entry of a task's history.
type Change struct {
	State  State
	Height int64
	By     address
	Note   string
}

// Task is one unit of work submitted to a skill.
type Task struct {
	ID        string
	Skill     string
	Requester address
	Ref       string // caller's correlation id, unique per requester; the A2A bridge uses the A2A task id
	Input     string // JSON object, validated against the skill's fields
	State     State
	Worker    address // who claimed it; the realm itself for sync skills
	Note      string  // latest status message: a question, a reply, a failure reason
	Result    string  // set when the task completes
	Created   int64   // block height
	Updated   int64   // block height
	History   []Change
	Pay       Payment // coins held for a priced skill
	Move      Move    // set on a returned copy only: the transfer the realm makes now
}

func (t *Task) copy() Task {
	c := *t
	c.History = make([]Change, len(t.History))
	copy(c.History, t.History)
	return c
}

// Inbox holds the tasks of one realm.
type Inbox struct {
	card    Card
	ids     seqid.ID
	tasks   *avl.Tree // seqid binary -> *Task
	queue   *avl.Tree // seqid binary of submitted async tasks -> nil
	workers *avl.Tree // address -> nil
	open    *avl.Tree // requester address -> int, open async tasks
	refs    *avl.Tree // requester address + "/" + ref -> task id
	held    *avl.Tree // worker address + "/" + seqid binary -> nil, tasks a worker holds
}

// New validates the card and returns an empty Inbox. It panics if the card
// is malformed, so a realm with a bad card fails at deployment.
func New(card Card) *Inbox {
	card.validate()
	return &Inbox{
		card:    card.copy(),
		tasks:   avl.NewTree(),
		queue:   avl.NewTree(),
		workers: avl.NewTree(),
		open:    avl.NewTree(),
		refs:    avl.NewTree(),
		held:    avl.NewTree(),
	}
}

// Card returns a copy of the card.
func (in *Inbox) Card() Card { return in.card.copy() }

// AddWorker allows addr to claim and finish async tasks. The realm decides
// who may call it.
func (in *Inbox) AddWorker(addr address) {
	if !addr.IsValid() {
		panic("errand: invalid worker address")
	}
	in.workers.Set(addr.String(), nil)
}

// RemoveWorker withdraws a worker. Tasks it already claimed stay with it.
func (in *Inbox) RemoveWorker(addr address) { in.workers.Remove(addr.String()) }

// IsWorker reports whether addr may claim tasks.
func (in *Inbox) IsWorker(addr address) bool { return in.workers.Has(addr.String()) }

// Workers returns the allow-listed workers.
func (in *Inbox) Workers() []address {
	out := make([]address, 0, in.workers.Size())
	in.workers.Iterate("", "", func(k string, _ any) bool {
		out = append(out, address(k))
		return false
	})
	return out
}

// submit validates input against the skill and stores a new task in the
// submitted state. It returns a copy of the task.
func (in *Inbox) submit(requester address, skill, input, ref string) Task {
	sk := in.card.skill(skill)
	if sk == nil {
		panic("errand: unknown skill " + strconv.Quote(skill))
	}
	if len(ref) > MaxRefBytes {
		panic("errand: ref is longer than " + strconv.Itoa(MaxRefBytes) + " bytes")
	}
	refKey := requester.String() + "/" + ref
	if ref != "" {
		if prev := in.refs.Get(refKey); prev != nil {
			panic("errand: ref " + strconv.Quote(ref) + " is already used by task " + prev.(string))
		}
	}
	sk.check(input)
	if !sk.Sync {
		if in.openCount(requester) >= MaxOpenPerRequester {
			panic("errand: " + requester.String() + " already has " + strconv.Itoa(MaxOpenPerRequester) + " open tasks")
		}
		in.open.Set(requester.String(), in.openCount(requester)+1)
	}

	id := in.ids.Next()
	h := runtime.ChainHeight()
	t := &Task{
		ID:        strconv.FormatUint(uint64(id), 10),
		Skill:     sk.ID,
		Requester: requester,
		Ref:       ref,
		Input:     input,
		State:     StateSubmitted,
		Created:   h,
		Updated:   h,
		History:   []Change{{State: StateSubmitted, Height: h, By: requester}},
	}
	in.tasks.Set(id.Binary(), t)
	if !sk.Sync {
		in.queue.Set(id.Binary(), nil)
	}
	if ref != "" {
		in.refs.Set(refKey, t.ID)
	}
	emit(t, requester)
	return t.copy()
}

// claim moves a submitted async task to working and assigns it to worker.
func (in *Inbox) claim(worker address, id string) Task {
	t := in.mustTask(id)
	in.mustWorker(worker)
	in.mustSync(t, false)
	in.move(t, StateWorking, worker, "")
	t.Worker = worker
	in.held.Set(worker.String()+"/"+binaryID(t.ID), nil)
	return t.copy()
}

// reject refuses a submitted async task without working on it.
func (in *Inbox) reject(worker address, id, reason string) Task {
	t := in.mustTask(id)
	in.mustWorker(worker)
	in.mustSync(t, false)
	in.move(t, StateRejected, worker, reason)
	return t.copy()
}

// ask pauses a task the worker holds and asks the requester a question.
func (in *Inbox) ask(worker address, id, question string) Task {
	t := in.mustTask(id)
	in.mustSync(t, false)
	in.mustHolder(t, worker)
	if question == "" {
		panic("errand: question is empty")
	}
	in.move(t, StateInputRequired, worker, question)
	return t.copy()
}

// answer lets the requester reply to a question; the task goes back to the
// worker that holds it.
func (in *Inbox) answer(requester address, id, reply string) Task {
	t := in.mustTask(id)
	in.mustRequester(t, requester)
	if t.State != StateInputRequired {
		panic("errand: task " + id + " is not waiting for input")
	}
	if reply == "" {
		panic("errand: reply is empty")
	}
	in.move(t, StateWorking, requester, reply)
	return t.copy()
}

// complete finishes a task the worker holds, with a result.
func (in *Inbox) complete(worker address, id, result string) Task {
	t := in.mustTask(id)
	in.mustSync(t, false)
	in.mustHolder(t, worker)
	in.finish(t, worker, result)
	return t.copy()
}

// fail ends a task the worker holds without a result.
func (in *Inbox) fail(worker address, id, reason string) Task {
	t := in.mustTask(id)
	in.mustSync(t, false)
	in.mustHolder(t, worker)
	if reason == "" {
		panic("errand: failure reason is empty")
	}
	in.move(t, StateFailed, worker, reason)
	return t.copy()
}

// cancel lets the requester withdraw a task that has not ended.
func (in *Inbox) cancel(requester address, id string) Task {
	t := in.mustTask(id)
	in.mustRequester(t, requester)
	in.move(t, StateCanceled, requester, "")
	return t.copy()
}

// settle completes a sync task in the transaction that submitted it. self
// is the realm's own address (cur.Address() in the realm wrapper).
func (in *Inbox) settle(self address, id, result string) Task {
	t := in.mustTask(id)
	in.mustSync(t, true)
	in.mustFresh(t)
	t.Worker = self
	in.finish(t, self, result)
	return t.copy()
}

// settleFailed ends a sync task as failed in the transaction that submitted
// it, keeping the reason on chain.
func (in *Inbox) settleFailed(self address, id, reason string) Task {
	t := in.mustTask(id)
	in.mustSync(t, true)
	in.mustFresh(t)
	if reason == "" {
		panic("errand: failure reason is empty")
	}
	t.Worker = self
	in.move(t, StateFailed, self, reason)
	return t.copy()
}

// Task returns a copy of a task.
func (in *Inbox) Task(id string) (Task, bool) {
	t := in.task(id)
	if t == nil {
		return Task{}, false
	}
	return t.copy(), true
}

// Size returns the number of tasks ever submitted.
func (in *Inbox) Size() int { return in.tasks.Size() }

// Queue returns up to limit submitted async tasks, oldest first. When skill
// is not empty only tasks of that skill are returned.
func (in *Inbox) Queue(skill string, limit int) []Task {
	out := []Task{}
	in.queue.Iterate("", "", func(k string, _ any) bool {
		if len(out) >= limit {
			return true
		}
		t := in.tasks.Get(k).(*Task)
		if skill == "" || t.Skill == skill {
			out = append(out, t.copy())
		}
		return false
	})
	return out
}

// ByRef returns the id of the task requester submitted with ref.
func (in *Inbox) ByRef(requester address, ref string) (string, bool) {
	if ref == "" {
		return "", false
	}
	v := in.refs.Get(requester.String() + "/" + ref)
	if v == nil {
		return "", false
	}
	return v.(string), true
}

// Held returns up to limit tasks worker holds (working or input-required),
// oldest first. A worker that restarts uses it to pick up where it stopped.
func (in *Inbox) Held(worker address, limit int) []Task {
	out := []Task{}
	prefix := worker.String() + "/"
	in.held.Iterate(prefix, prefix+"\xff", func(k string, _ any) bool {
		if len(out) >= limit {
			return true
		}
		out = append(out, in.tasks.Get(k[len(prefix):]).(*Task).copy())
		return false
	})
	return out
}

// Exchange returns the worker's latest question on a task and, if the
// requester has answered it, the reply.
func (in *Inbox) Exchange(id string) (question, reply string) {
	t := in.task(id)
	if t == nil {
		return "", ""
	}
	for i := len(t.History) - 1; i >= 0; i-- {
		c := t.History[i]
		if c.State == StateInputRequired {
			question = c.Note
			if i+1 < len(t.History) && t.History[i+1].State == StateWorking {
				reply = t.History[i+1].Note
			}
			return question, reply
		}
	}
	return "", ""
}

// Recent returns up to limit tasks, newest first, skipping the first offset.
func (in *Inbox) Recent(offset, limit int) []Task {
	out := []Task{}
	in.tasks.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, v.(*Task).copy())
		return false
	})
	return out
}

// --- internals

// allowed lists the lifecycle. Who may make each move is checked by the
// caller of move.
func allowed(from, to State) bool {
	switch from {
	case StateSubmitted:
		return to == StateWorking || to == StateRejected || to == StateCanceled ||
			to == StateCompleted || to == StateFailed // the last two: sync skills only
	case StateWorking:
		return to == StateInputRequired || to == StateCompleted || to == StateFailed || to == StateCanceled
	case StateInputRequired:
		return to == StateWorking || to == StateFailed || to == StateCanceled
	}
	return false
}

func (in *Inbox) move(t *Task, to State, by address, note string) {
	if !allowed(t.State, to) {
		panic("errand: task " + t.ID + " cannot go from " + string(t.State) + " to " + string(to))
	}
	if len(note) > MaxNoteBytes {
		panic("errand: note is longer than " + strconv.Itoa(MaxNoteBytes) + " bytes")
	}
	if t.State == StateSubmitted {
		in.queue.Remove(binaryID(t.ID))
	}
	if to.Terminal() && !in.card.skill(t.Skill).Sync {
		in.open.Set(t.Requester.String(), in.openCount(t.Requester)-1)
		if t.Worker != "" {
			in.held.Remove(t.Worker.String() + "/" + binaryID(t.ID))
		}
	}
	h := runtime.ChainHeight()
	t.State = to
	t.Note = note
	t.Updated = h
	t.History = append(t.History, Change{State: to, Height: h, By: by, Note: note})
	emit(t, by)
}

func (in *Inbox) finish(t *Task, by address, result string) {
	if len(result) > MaxResultBytes {
		panic("errand: result is longer than " + strconv.Itoa(MaxResultBytes) + " bytes")
	}
	if result == "" {
		panic("errand: result is empty")
	}
	in.move(t, StateCompleted, by, "")
	t.Result = result
}

func (in *Inbox) openCount(requester address) int {
	v := in.open.Get(requester.String())
	if v == nil {
		return 0
	}
	return v.(int)
}

func (in *Inbox) task(id string) *Task {
	key := binaryID(id)
	if key == "" {
		return nil
	}
	v := in.tasks.Get(key)
	if v == nil {
		return nil
	}
	return v.(*Task)
}

func (in *Inbox) mustTask(id string) *Task {
	t := in.task(id)
	if t == nil {
		panic("errand: no task " + strconv.Quote(id))
	}
	return t
}

func (in *Inbox) mustWorker(addr address) {
	if !in.IsWorker(addr) {
		panic("errand: " + addr.String() + " is not a worker of this realm")
	}
}

func (in *Inbox) mustHolder(t *Task, worker address) {
	if t.Worker == "" || t.Worker != worker {
		panic("errand: task " + t.ID + " is not held by " + worker.String())
	}
	if !in.IsWorker(worker) {
		panic("errand: " + worker.String() + " is no longer a worker of this realm")
	}
}

func (in *Inbox) mustRequester(t *Task, addr address) {
	if t.Requester != addr {
		panic("errand: only the requester of task " + t.ID + " can do this")
	}
}

func (in *Inbox) mustSync(t *Task, sync bool) {
	if in.card.skill(t.Skill).Sync != sync {
		if sync {
			panic("errand: skill " + t.Skill + " is async; a worker must finish it")
		}
		panic("errand: skill " + t.Skill + " is sync; the realm finishes it")
	}
}

// mustFresh keeps Settle inside the transaction that submitted the task: a
// sync task left in submitted (the realm forgot to settle it) cannot be
// settled later by anyone.
func (in *Inbox) mustFresh(t *Task) {
	if t.Created != runtime.ChainHeight() || t.State != StateSubmitted {
		panic("errand: sync task " + t.ID + " can only be settled in the transaction that submitted it")
	}
}

// binaryID turns a public task id ("12") into its tree key. Anything that
// is not a canonical decimal id maps to "".
func binaryID(id string) string {
	n, err := strconv.ParseUint(id, 10, 64)
	if err != nil || n == 0 || strconv.FormatUint(n, 10) != id {
		return ""
	}
	return seqid.ID(n).Binary()
}

func emit(t *Task, by address) {
	chain.Emit("ErrandTask",
		"id", t.ID,
		"skill", t.Skill,
		"state", string(t.State),
		"by", by.String(),
	)
}
