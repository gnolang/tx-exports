package frost

// Frost — a timelock queue where an operation's earliest execution height is
// fixed by the block that enqueued it, and the queue runs in ETA order.
//
// Three choices decide whether a timelock means anything:
//
//   * the ETA is computed at enqueue time and never recomputed. A queue that
//     derives the ETA from the current height at execution lets a caller wait
//     out the delay on a cheap operation and then execute an expensive one.
//   * execution is serialized by ETA, not by arrival. If the newest enqueue may
//     jump the queue, a delay is a suggestion rather than a constraint.
//   * a cancelled operation leaves the queue. Counting it as pending would make
//     Head() point at something that can never execute, and the whole queue
//     stalls behind a tombstone.
//
// Each of those has a test that fails when the choice is reversed, and each was
// injected as a defect to prove the test fails.

import (
	"chain/runtime"
	"strconv"
)

// Op is one queued operation.
type Op struct {
	ID      int64
	Target  string
	Payload string
	ETA     int64
	Done    bool
	Killed  bool
}

// Queue is one named timelock queue.
type Queue struct {
	Name string
	Ops  []Op
	Next int64
}

var queues []Queue

func findQ(name string) int {
	for i := 0; i < len(queues); i++ {
		if queues[i].Name == name {
			return i
		}
	}
	return -1
}

func mustQ(name string) int {
	i := findQ(name)
	if i < 0 {
		panic("frost: no such queue: " + name)
	}
	return i
}

func findOp(q int, id int64) int {
	for i := 0; i < len(queues[q].Ops); i++ {
		if queues[q].Ops[i].ID == id {
			return i
		}
	}
	return -1
}

func mustOp(q int, id int64) int {
	i := findOp(q, id)
	if i < 0 {
		panic("frost: no such operation: " + strconv.FormatInt(id, 10))
	}
	return i
}

// Open creates a queue. One name, one queue: two queues with the same name would
// each believe they hold the order.
func Open(cur realm, name string) {
	if name == "" {
		panic("frost: empty queue name")
	}
	if findQ(name) >= 0 {
		panic("frost: that queue already exists")
	}
	queues = append(queues, Queue{Name: name, Next: 1})
}

// Enqueue appends an operation whose ETA is now+delay. The ETA is stored; it is
// not a function of the height at which the operation is later executed.
func Enqueue(cur realm, name string, target string, payload string, delay int64) int64 {
	q := mustQ(name)
	if target == "" {
		panic("frost: empty target")
	}
	if delay < 0 {
		panic("frost: negative delay")
	}
	if len(queues[q].Ops) >= 512 {
		panic("frost: queue is full")
	}
	id := queues[q].Next
	queues[q].Next++
	queues[q].Ops = append(queues[q].Ops, Op{
		ID: id, Target: target, Payload: payload, ETA: runtime.ChainHeight() + delay})
	return id
}

// Head is the id of the operation that may execute next: the smallest ETA among
// operations that are neither done nor cancelled, ties broken by insertion id.
// It returns -1 for an empty queue. It is computed from the rows on every call.
func Head(name string) int64 {
	q := findQ(name)
	if q < 0 {
		return -1
	}
	best := int64(-1)
	var bestETA int64
	var bestID int64
	for i := 0; i < len(queues[q].Ops); i++ {
		o := queues[q].Ops[i]
		if o.Done || o.Killed {
			continue
		}
		if best < 0 || o.ETA < bestETA || (o.ETA == bestETA && o.ID < bestID) {
			best, bestETA, bestID = o.ID, o.ETA, o.ID
		}
	}
	return best
}

// Exec runs the head of the queue once its ETA has been reached. An operation
// that is not the head cannot execute, even if its own ETA has passed: the queue
// is ordered, and an operation that jumps it was never delayed at all.
func Exec(cur realm, name string, id int64) {
	q := mustQ(name)
	i := mustOp(q, id)
	if queues[q].Ops[i].Done {
		panic("frost: operation already executed")
	}
	if queues[q].Ops[i].Killed {
		panic("frost: operation was cancelled")
	}
	if runtime.ChainHeight() < queues[q].Ops[i].ETA {
		panic("frost: not before its ETA")
	}
	if h := Head(name); h != id {
		panic("frost: operation " + strconv.FormatInt(id, 10) + " is not the head (" +
			strconv.FormatInt(h, 10) + " is)")
	}
	queues[q].Ops[i].Done = true
}

// Cancel removes an operation from the queue before it executes. Cancelling a
// done operation is refused: the cancellation would be a claim about the past.
func Cancel(cur realm, name string, id int64) {
	q := mustQ(name)
	i := mustOp(q, id)
	if queues[q].Ops[i].Done {
		panic("frost: operation already executed")
	}
	if queues[q].Ops[i].Killed {
		panic("frost: operation already cancelled")
	}
	queues[q].Ops[i].Killed = true
}

// ---- reads -----------------------------------------------------------------

func QueueCount() int { return len(queues) }

func OpCount(name string) int {
	q := findQ(name)
	if q < 0 {
		return 0
	}
	return len(queues[q].Ops)
}

func PendingCount(name string) int {
	q := findQ(name)
	if q < 0 {
		return 0
	}
	n := 0
	for i := 0; i < len(queues[q].Ops); i++ {
		if !queues[q].Ops[i].Done && !queues[q].Ops[i].Killed {
			n++
		}
	}
	return n
}

func EtaOf(name string, id int64) int64 {
	q := findQ(name)
	if q < 0 {
		return -1
	}
	i := findOp(q, id)
	if i < 0 {
		return -1
	}
	return queues[q].Ops[i].ETA
}

func IsDone(name string, id int64) bool {
	q := findQ(name)
	if q < 0 {
		return false
	}
	i := findOp(q, id)
	return i >= 0 && queues[q].Ops[i].Done
}

func IsKilled(name string, id int64) bool {
	q := findQ(name)
	if q < 0 {
		return false
	}
	i := findOp(q, id)
	return i >= 0 && queues[q].Ops[i].Killed
}

func TargetOf(name string, id int64) string {
	q := findQ(name)
	if q < 0 {
		return ""
	}
	i := findOp(q, id)
	if i < 0 {
		return ""
	}
	return queues[q].Ops[i].Target
}

// Render is the markdown view gnoweb shows.
func Render(path string) string {
	s := "# Frost\n\nA timelock queue whose ETA is fixed at enqueue and whose execution order is\nETA, not arrival.\n\n"
	if len(queues) == 0 {
		return s + "No queues yet.\n"
	}
	for i := 0; i < len(queues); i++ {
		q := queues[i]
		s += "## " + q.Name + "\n\n"
		s += "| id | target | eta | state |\n|---|---|---|---|\n"
		for j := 0; j < len(q.Ops); j++ {
			o := q.Ops[j]
			st := "pending"
			if o.Done {
				st = "done"
			}
			if o.Killed {
				st = "cancelled"
			}
			s += "| " + strconv.FormatInt(o.ID, 10) + " | " + o.Target + " | " +
				strconv.FormatInt(o.ETA, 10) + " | " + st + " |\n"
		}
		s += "\nHead: " + strconv.FormatInt(Head(q.Name), 10) +
			" · pending: " + strconv.Itoa(PendingCount(q.Name)) + "\n\n"
	}
	return s
}
